#+build !js
package dui

import "core:mem"
import sdl "libs/sdl3"

App_Proc :: proc(ui: ^Context, data: rawptr)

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
	styles:           Maybe(Styles),
	image_source:     proc(src: string, allocator: mem.Allocator) -> ([]u8, bool),
	draw_host:        Draw_Host,
}

Stats :: struct {
	build_ms:   f64,
	end_ms:     f64,
	render_ms:  f64,
	present_ms: f64,
	builds:     int,
	paints:     int,
	nodes:      int,
	commands:   int,
}

stats :: proc(ui: ^Context) -> Stats {
	host := (^Sdl_Host)(ui.host.user)
	return host.stats
}

run :: proc {
	run_typed,
	run_plain,
}

run_typed :: proc(config: Config, app: proc(ui: ^Context, data: ^$T), data: ^T) -> int {
	return run_raw(config, transmute(App_Proc)app, data)
}

run_plain :: proc(config: Config, app: proc(ui: ^Context)) -> int {
	return run_raw(config, run_plain_tramp, rawptr(app))
}

@(private)
run_plain_tramp :: proc(ui: ^Context, data: rawptr) {
	(proc(ui: ^Context))(data)(ui)
}

run_raw :: proc(config: Config, app: App_Proc, data: rawptr = nil) -> int {
	host := new(Sdl_Host)
	defer free(host)

	host.app = app
	host.data = data
	if !host_open(host, config) {
		return 1
	}
	defer host_close(host)

	trace_work_start(host)
	frame(host)
	trace_work_end(host)

	// Activating before the app has pumped events can leave it half active on recent macOS:
	// the window opens behind the terminal or ignores clicks until you switch away and back.
	if !host.script.active {
		sdl.PumpEvents()
		_ = sdl.RaiseWindow(host.window)
	}

	event: sdl.Event
	for !host.quit {
		timeout: i32 = -1
		if host.out.rerun || host.more_frames {
			timeout = 0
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

		if host.script.active {
			script_wait := script_timeout(host)
			if timeout < 0 {
				timeout = script_wait
			} else {
				timeout = min(timeout, script_wait)
			}
		}

		got_event := sdl.WaitEventTimeout(&event, timeout)
		trace_work_start(host)
		if got_event {
			handle(host, &event)
			for sdl.PollEvent(&event) {
				handle(host, &event)
			}
		}

		if host.quit do break

		frame(host)
		trace_work_end(host)
		if host.script.active {
			script_step(host)
		}
		free_all(context.temp_allocator)
	}

	if host.script.fails > 0 {
		return 1
	}
	return 0
}
