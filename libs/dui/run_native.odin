#+build !js
package dui

import "core:mem"
import sdl "libs/sdl3"

App_Proc :: proc(ui: ^UI, data: rawptr)

Config :: struct {
	title:            cstring,
	size:             [2]i32,
	font:             cstring,
	font_medium:      cstring,
	font_bold:        cstring,
	font_mono:        cstring,
	font_italic:      cstring,
	font_bold_italic: cstring,
	fallbacks:        []cstring,
	// The app loads every font itself in gpu_setup and sets ui.fonts; dui loads none.
	own_fonts:        bool,
	styles:           Maybe(Styles),
	image_source:     proc(src: string, allocator: mem.Allocator) -> ([]u8, bool),
	draw_host:        Draw_Host,
	// Quit when the last window closes, as single-window utilities do; macOS apps otherwise keep
	// running and the Dock icon reopens the window.
	quit_on_close:    bool,
	// Remember the window frame, full screen, scroll positions and keep_text text across
	// launches, saved per window title.
	restore:          bool,
	// macOS: boxes with a material show the system material (vibrancy) behind the window,
	// turning solid while Reduce Transparency is on.
	vibrancy:         bool,
	// macOS: the app draws its own title bar; see Window.custom_titlebar.
	custom_titlebar:  bool,
	// macOS: draw menus like elsewhere instead of NSMenu, which reports a pick only after it
	// has blinked and faded out.
	drawn_menus:      bool,
	// Open filling the screen's usable area, unless restore has a saved frame.
	maximize:         bool,
	// Frames per second instead of the display's refresh rate (Window.hz); --dui-hz=N in test
	// builds.
	hz:               f64,
	// Open the window hidden, e.g. for a run another program drives.
	hidden:           bool,
	// Build the accessibility tree (Output.a11y) even while no assistive technology is on, for an
	// app that reads it. Otherwise it is left out then, and a11y_now builds it on demand.
	keep_a11y_tree:   bool,
	min_size:         [2]i32,
	// Asked before each frame: true while the app animates or follows the pointer, so background
	// work (rasters, uploads) gets less of the frame.
	busy:             proc(ui: ^UI, data: rawptr) -> bool,
	// Called on wake while any window is active. Return true for new app data.
	// A wake_from_thread alone runs no frame when poll returns false.
	// Hidden, minimized and occluded windows pause after their first paint, except
	// for offscreen and on_rendered runs. Input can still run a UI pass.
	poll:             proc(ui: ^UI, data: rawptr) -> bool,
	// With poll, wake at least this often in seconds while any window is active.
	poll_every:       f64,
	// Sees each event before dui does. A pointer move the UI cannot see runs no frame, so set
	// ui.repaint here when a move changes what the app shows.
	on_event:         proc(ui: ^UI, event: ^sdl.Event, data: rawptr),
	// Called before presentation for readback. Keeps rendering even when covered.
	on_rendered:      proc(ui: ^UI, renderer: ^Renderer, data: rawptr),
	// After each frame is painted and shown: the app's work between frames, e.g. taking in what
	// the paint asked for. next_frame and wake there count as the frame's.
	after_frame:      proc(ui: ^UI, data: rawptr),
	// After the GPU device opens and dui's fonts load, and again when a lost device is recreated:
	// load the app's own fonts (font_load_bytes) in the same order each time.
	gpu_setup:        proc(ui: ^UI, renderer: ^Renderer, data: rawptr),
}

Stats :: struct {
	build_ms:    f64,
	end_ms:      f64,
	render_ms:   f64,
	present_ms:  f64,
	builds:      int,
	paints:      int,
	nodes:       int,
	commands:    int,
	// Pointer moves that needed no frame, and the ones ui.check_skips ran anyway and found wrong.
	skipped:     int,
	wrong_skips: int,
}

// Opens another window running the same app, with its own focus, scroll and field state, as
// File > New Window does. It cascades from the key window; Cmd-W closes it.
open_window :: proc(ui: ^UI) {
	host := (^Sdl_Host)(ui.host.user)
	if host.main != nil do host = host.main
	invariant(host.main == nil, "dui: an extra window's main host is itself an extra")
	host.want_windows += 1
	wake_frame(host)
}

// Which window of the app this UI draws: 0 for the first, then in opening order.
window_index :: proc(ui: ^UI) -> int {
	host := (^Sdl_Host)(ui.host.user)
	if host.main == nil do return 0

	for extra, extra_idx in host.main.windows {
		if extra == host do return extra_idx + 1
	}
	invariant(false, "dui: extra window is missing from its main host's windows")
	return len(host.main.windows) + 1
}

stats :: proc(ui: ^UI) -> Stats {
	host := (^Sdl_Host)(ui.host.user)
	return host.stats
}

run :: proc {
	run_typed,
	run_plain,
}

run_typed :: proc(config: Config, app: proc(ui: ^UI, data: ^$T), data: ^T) -> int {
	return run_raw(config, transmute(App_Proc)app, data)
}

run_plain :: proc(config: Config, app: proc(ui: ^UI)) -> int {
	return run_raw(config, run_plain_tramp, rawptr(app))
}

@(private)
run_plain_tramp :: proc(ui: ^UI, data: rawptr) {
	(proc(ui: ^UI))(data)(ui)
}

run_raw :: proc(config: Config, app: App_Proc, data: rawptr = nil) -> int {
	when DUI_TEST {
		if serve.on {
			// The code goes to the batch, so an app that exits with it doesn't end the batch.
			serve.code = run_host(config, app, data)
			return 0
		}
		if batch := serve_batch(); batch != "" do return serve_run(batch)
	}
	return run_host(config, app, data)
}

@(private)
run_host :: proc(config: Config, app: App_Proc, data: rawptr) -> int {
	host := new(Sdl_Host)
	defer free(host)

	host.app = app
	host.data = data
	if !host_open(host, config) {
		return 1
	}
	defer host_close(host)

	when DUI_TRACE do trace_work_start(host)
	frame(host)
	when DUI_TRACE do trace_work_end(host)

	// Activating before the app has pumped events can leave it half active on recent macOS:
	// the window opens behind the terminal or ignores clicks until you switch away and back.
	if !host.script.active && !config.hidden {
		sdl.PumpEvents()
		_ = sdl.RaiseWindow(host.window)
	}
	saved_enter_fullscreen(host)

	event: sdl.Event
	for !host.quit {
		loop_start := sdl.GetTicksNS()
		waited: u64
		defer script_loop_end(host, loop_start, waited)
		frame_pool()
		timeout: i32 = -1
		main_paused := window_paused(&host.win)
		if main_paused {
			// A frame takes only a bounded number of queued input events.
			if len(host.ui.pending) > 0 do timeout = 0
		} else {
			if host.out.rerun {
				timeout = 0
			} else if host.more_frames || host.out.next_frame {
				timeout = window_frame_wait(&host.win)
				// The virtual clock has no frame rate to keep. A bit of rest, for the renderer's
				// threads to finish what the frame waits for.
				when DUI_TEST {
					if host.script.active && script_args.virtual do timeout = min(timeout, 1)
				}
			}

			if host.out.wake_at > 0 {
				wake_ms := i32((host.out.wake_at - now(host)) * 1000) + 1
				wake_timeout := max(wake_ms, 0)
				if timeout < 0 {
					timeout = wake_timeout
				} else {
					timeout = min(timeout, wake_timeout)
				}
			}
		}
		if host.config.poll != nil && host.config.poll_every > 0 && any_window_active(host) {
			poll_ms := i32(host.config.poll_every * 1000)
			timeout = poll_ms if timeout < 0 else min(timeout, poll_ms)
		}

		when DUI_TEST {
			if host.script.active {
				script_wait := script_timeout(host)
				if timeout < 0 {
					timeout = script_wait
				} else if script_wait >= 0 {
					timeout = min(timeout, script_wait)
				}
			}
		}

		timeout = extra_timeout(host, timeout)
		allow_trim_timeout := true
		when DUI_TEST {
			if host.script.active && script_args.virtual do allow_trim_timeout = false
		}
		if allow_trim_timeout {
			if trim_ms := window_trim_wait(&host.win); trim_ms >= 0 {
				timeout = trim_ms if timeout < 0 else min(timeout, trim_ms)
			}
			for extra in host.windows {
				if trim_ms := window_trim_wait(&extra.win); trim_ms >= 0 {
					timeout = trim_ms if timeout < 0 else min(timeout, trim_ms)
				}
			}
		}
		if windowless do system_run_loop(0)
		got_event: bool
		if host.holding_up {
			event = host.held_up
			host.holding_up = false
			got_event = true
		} else {
			when DUI_TEST {
				if skip := script_skip_ms(host, timeout); skip > 0 {
					got_event = sdl.PollEvent(&event)
					if !got_event do script_skip(host, skip)
				} else {
					wait_start := sdl.GetTicksNS()
					got_event = host_wait_event(host, &event, timeout)
					waited = sdl.GetTicksNS() - wait_start
					// Waking late is load too.
					if timeout >= 0 do waited = min(waited, u64(timeout) * NS_PER_MS)
				}
			} else {
				got_event = host_wait_event(host, &event, timeout)
			}
		}
		when DUI_TRACE do trace_work_start(host)
		only_moves := got_event
		only_app_wakes := got_event
		if got_event {
			only_moves = event.type == .MOUSE_MOTION
			only_app_wakes =
				u32(event.type) == host.win.wake_event && event.user.code == APP_WAKE_CODE
			dispatch(host, &event)
			for sdl.PollEvent(&event) {
				if splits_click(host, &event) {
					host.held_up = event
					host.holding_up = true
					break
				}
				only_moves &&= event.type == .MOUSE_MOTION
				only_app_wakes &&=
					u32(event.type) == host.win.wake_event && event.user.code == APP_WAKE_CODE
				dispatch(host, &event)
			}
		}

		if host.quit do break

		main_paused = window_paused(&host.win)
		active := any_window_active(host)
		polled := active && host.config.poll != nil && host.config.poll(&host.ui, host.data)
		due := !main_paused && host.out.wake_at > 0 && now(host) >= host.out.wake_at
		pending := host_pending_input(host)
		event_needs_frame := active && got_event && !(only_app_wakes && host.config.poll != nil)
		scheduled :=
			!main_paused &&
			(host.out.rerun || host.more_frames || host.out.next_frame || due || host.ui.repaint)
		quiet := !event_needs_frame && !pending && !scheduled
		when DUI_TEST {
			if host.script.active &&
			   !(host.script.ended && host.script.at >= len(host.script.steps)) {
				quiet = false
			}
		}
		if quiet && !polled && host.want_windows == 0 && extra_all_quiet(host) {
			_ = window_trim_if_idle(&host.win)
			for extra in host.windows {
				_ = window_trim_if_idle(&extra.win)
			}
			when DUI_TRACE do trace_work_end(host)
			free_all(context.temp_allocator)
			continue
		}

		one_window := len(host.windows) == 0 && host.want_windows == 0
		settled := !polled && !due && !host.more_frames && one_window
		if !main_paused && only_moves && settled && pointer_move_unseen(&host.ui) {
			host.stats.skipped += 1
			check := host.ui.check_skips
			when DUI_TEST do check ||= host.script.active
			if !check {
				window_sync_cursor(&host.win, host.out.cursor)
				when DUI_TRACE do trace_work_end(host)
				free_all(context.temp_allocator)
				continue
			}
			host.check_skip = true
		}

		run_main := !main_paused || pending
		when DUI_TEST {
			if host.script.active do run_main = true
		}
		if run_main {
			frame(host)
		} else {
			_ = window_trim_if_idle(&host.win)
		}
		extra_frames(host)
		when DUI_TRACE do trace_work_end(host)
		when DUI_TEST {
			if host.script.active do script_step(host)
		}
		free_all(context.temp_allocator)
	}

	if host.script.fails > 0 do return 1

	return 0
}

// SDL_WaitEvent, letting live_resize_watch draw frames while it waits.
@(private)
host_wait_event :: proc(host: ^Sdl_Host, event: ^sdl.Event, timeout: i32) -> bool {
	host.wait_context = context
	host.waiting = true
	got_event: bool
	if windowless {
		got_event = windowless_wait_event(event, timeout)
	} else {
		got_event = sdl.WaitEventTimeout(event, timeout)
	}
	host.waiting = false
	host.live_resize = false
	return got_event
}

// How often a windowless wait looks for events, as SDL does on a driver that can't wait for them.
@(private)
WINDOWLESS_POLL_NS :: 1 * NS_PER_MS

// sdl.WaitEventTimeout, running the OS's run loop meanwhile. SDL's dummy driver doesn't, and
// video playback and other system frameworks deliver their results there.
@(private)
windowless_wait_event :: proc(event: ^sdl.Event, timeout: i32) -> bool {
	start := sdl.GetTicksNS()
	for {
		if sdl.PollEvent(event) do return true

		wait_ns := u64(WINDOWLESS_POLL_NS)
		if timeout >= 0 {
			timeout_ns := u64(timeout) * NS_PER_MS
			elapsed := sdl.GetTicksNS() - start
			if elapsed >= timeout_ns do return false

			wait_ns = min(wait_ns, timeout_ns - elapsed)
		}
		system_run_loop(wait_ns)
	}
}
