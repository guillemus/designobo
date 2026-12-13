#+build !js
#+private
package dui

import "core:fmt"
import "core:os"
import "core:strings"
import sdl "libs/sdl3"

// Where the window's saved state lives: the app's folder in Application Support (in test
// builds --dui-state=DIR), one file per window title.
saved_path :: proc(config: Config) -> string {
	dir := state_dir()
	if dir == "" do return ""

	title := "window"
	if config.title != nil {
		title = string(config.title)
	}
	clean := strings.builder_make(context.temp_allocator)
	for char in title {
		switch char {
		case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '-', '_', '.':
			strings.write_rune(&clean, char)
		case:
			strings.write_byte(&clean, '_')
		}
	}
	return fmt.tprintf("%s/%s.state", dir, strings.to_string(clean))
}

state_dir :: proc() -> string {
	when DUI_TEST {
		if script_args.state != "" do return script_args.state
	}

	base, err := os.user_data_dir(context.temp_allocator)
	if err != nil do return ""

	exe, _ := os.get_executable_path(context.temp_allocator)
	_, name := os.split_path(exe)
	return fmt.tprintf("%s/%s", base, name)
}

// Reads the saved state before the window opens; returns the size to open it at.
saved_open :: proc(host: ^Sdl_Host, config: Config, size: [2]i32) -> [2]i32 {
	if !config.restore do return size

	host.saved_path = strings.clone(saved_path(config))
	data, _ := os.read_entire_file(host.saved_path, context.temp_allocator)
	saved_parse(&host.ui, string(data))
	saved := &host.ui.saved
	if !saved.has_frame do return size

	// The same size in points when the display scale changed since (Windows).
	if units := display_units(); units != saved.units {
		for part_idx in 2 ..< 4 {
			saved.frame[part_idx] = i32(f32(saved.frame[part_idx]) * units / saved.units + 0.5)
		}
		saved.units = units
	}
	return {saved.frame[2], saved.frame[3]}
}

// Puts the new window where it was, on a display that still shows it.
saved_place :: proc(host: ^Sdl_Host) {
	saved := &host.ui.saved
	if !saved.on || !saved.has_frame do return

	x := saved.frame[0]
	y := saved.frame[1]
	if on_some_display(x, y, saved.frame[2], saved.frame[3]) {
		_ = sdl.SetWindowPosition(host.window, x, y)
	}
	if saved.maximized {
		_ = sdl.MaximizeWindow(host.window)
	}
	host.normal_frame = saved.frame
}

// Full screen waits until the shown window has drawn once, and is asked again for a while
// since AppKit drops the request while another Space transition runs.
saved_enter_fullscreen :: proc(host: ^Sdl_Host) {
	saved := &host.ui.saved
	if !saved.on || !saved.fullscreen do return

	flags := sdl.GetWindowFlags(host.window)
	current_time := f64(sdl.GetTicksNS() - host.start) / NS_PER_SECOND
	gave_up := host.fullscreen_until > 0 && current_time > host.fullscreen_until
	if .FULLSCREEN in flags || gave_up {
		saved.fullscreen = false
		return
	}
	if .HIDDEN in flags do return

	// Timed from the first request: a slow machine can take longer than that just to start.
	if host.fullscreen_until == 0 {
		host.fullscreen_until = current_time + FULLSCREEN_RETRY_FOR
	}

	if current_time >= host.fullscreen_at {
		_ = sdl.SetWindowFullscreen(host.window, true)
		host.fullscreen_at = current_time + FULLSCREEN_RETRY_EVERY
	}
	retry_at := now(host) + host.fullscreen_at - current_time
	if host.out != nil && (host.out.wake_at == 0 || host.out.wake_at > retry_at) {
		host.out.wake_at = retry_at
	}
}

@(private = "file")
FULLSCREEN_RETRY_EVERY :: 0.7
@(private = "file")
FULLSCREEN_RETRY_FOR :: 4.0

@(private = "file")
on_some_display :: proc(x, y, w, h: i32) -> bool {
	count: i32
	displays := sdl.GetDisplays(&count)
	defer sdl.free(displays)
	for display in displays[:count] {
		area: sdl.Rect
		if !sdl.GetDisplayUsableBounds(display, &area) do continue

		horizontal_ok := x + w > area.x + 40 && x < area.x + area.w - 40
		vertical_ok := y >= area.y && y < area.y + area.h - 40
		if horizontal_ok && vertical_ok do return true
	}
	return false
}

// After each frame: tracks the windowed frame and saves kept text as it changes.
saved_frame :: proc(host: ^Sdl_Host) {
	saved := &host.ui.saved
	if !saved.on do return

	flags := sdl.GetWindowFlags(host.window)
	if flags & {.FULLSCREEN, .MAXIMIZED, .MINIMIZED} == {} {
		x, y, w, h: i32
		_ = sdl.GetWindowPosition(host.window, &x, &y)
		_ = sdl.GetWindowSize(host.window, &w, &h)
		host.normal_frame = {x, y, w, h}
	}
	if saved.fullscreen {
		saved_enter_fullscreen(host)
	}
	if saved.dirty {
		saved_write(host)
	}
}

saved_write :: proc(host: ^Sdl_Host) {
	saved := &host.ui.saved
	if !saved.on || host.saved_path == "" do return

	saved.dirty = false
	if saved.forgotten {
		_ = os.remove(host.saved_path)
		return
	}
	flags := sdl.GetWindowFlags(host.window)
	text := saved_format(
		&host.ui,
		host.normal_frame,
		.FULLSCREEN in flags,
		.MAXIMIZED in flags,
		window_units(host.window),
	)

	dir, _ := os.split_path(host.saved_path)
	_ = os.make_directory_all(dir)
	tmp := fmt.tprintf("%s.tmp", host.saved_path)
	if os.write_entire_file(tmp, text) == nil {
		_ = os.rename(tmp, host.saved_path)
	}
}

saved_close :: proc(host: ^Sdl_Host) {
	if host.ui.saved.on {
		saved_write(host)
	}
	delete(host.saved_path)
}
