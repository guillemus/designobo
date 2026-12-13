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
	// Quit when the window closes, as single-window utilities do; macOS apps otherwise keep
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
	min_size:         [2]i32,
	// Asked before each frame: true while the app animates or follows the pointer, so background
	// work (rasters, uploads) gets less of the frame.
	busy:             proc(ui: ^UI, data: rawptr) -> bool,
	// Asked each time the loop wakes: true when the app has something new to show, e.g. from a
	// thread or a file it watches. A wake with no event, rerun, animation or wake_at due skips
	// the frame when it says no.
	poll:             proc(ui: ^UI, data: rawptr) -> bool,
	// With poll, the loop wakes at least this often, in seconds.
	poll_every:       f64,
	// Sees each event before dui does. A pointer move the UI cannot see runs no frame, so set
	// ui.repaint here when a move changes what the app shows.
	on_event:         proc(ui: ^UI, event: ^sdl.Event, data: rawptr),
	// After a frame is drawn, before it is shown: e.g. to read it back (texture_read_later).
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
		defer script_discount(host, loop_start, waited)
		frame_pool()
		timeout: i32 = -1
		if host.out.rerun {
			timeout = 0
		} else if host.more_frames || host.out.next_frame {
			timeout = window_frame_wait(&host.win)
		}
		if host.config.poll != nil && host.config.poll_every > 0 {
			poll_ms := i32(host.config.poll_every * 1000)
			timeout = poll_ms if timeout < 0 else min(timeout, poll_ms)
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
					got_event = sdl.WaitEventTimeout(&event, timeout)
					waited = sdl.GetTicksNS() - wait_start
					// Waking late is load too.
					if timeout >= 0 do waited = min(waited, u64(timeout) * NS_PER_MS)
				}
			} else {
				got_event = sdl.WaitEventTimeout(&event, timeout)
			}
		}
		when DUI_TRACE do trace_work_start(host)
		only_moves := got_event
		if got_event {
			only_moves = event.type == .MOUSE_MOTION
			dispatch(host, &event)
			for sdl.PollEvent(&event) {
				if splits_click(host, &event) {
					host.held_up = event
					host.holding_up = true
					break
				}
				only_moves &&= event.type == .MOUSE_MOTION
				dispatch(host, &event)
			}
		}

		if host.quit do break

		polled := host.config.poll != nil && host.config.poll(&host.ui, host.data)
		due := host.out.wake_at > 0 && now(host) >= host.out.wake_at
		quiet := !got_event && !host.out.rerun && !host.more_frames && !host.out.next_frame && !due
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
		if only_moves && settled && pointer_move_unseen(&host.ui) {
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

		frame(host)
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
