#+build !darwin
#+build !js
#+private
package dui

import "core:math"
import sdl "libs/sdl3"

// The app steps only macOS has fail with a note here, so a script that uses them says why.
script_app_os :: proc(host: ^Sdl_Host, command, arg, step: string) -> bool {
	switch command {
	case "expect-menu-item",
	     "expect-menubar",
	     "dock",
	     "app",
	     "open-file",
	     "open-url",
	     "panel-pick",
	     "panel-cancel",
	     "expect-panel",
	     "expect-panel-option",
	     "expect-edited",
	     "permission",
	     "system",
	     "expect-open-with",
	     "expect-default-app":
		report(host, false, step, "macOS only")
		return true
	}
	return false
}

// Real focus changes come from ax steps, which are macOS only.
script_app_focused :: proc(host: ^Sdl_Host) -> bool {
	return true
}

os_focus_real :: proc(host: ^Sdl_Host, focus: bool) {}

// The size within the window's minimum and maximum, as the window manager keeps it.
os_resize_live :: proc(host: ^Sdl_Host, want_w, want_h: f64) -> (i32, i32) {
	min_w, min_h, max_w, max_h: i32
	_ = sdl.GetWindowMinimumSize(host.window, &min_w, &min_h)
	_ = sdl.GetWindowMaximumSize(host.window, &max_w, &max_h)
	units := window_units(host.window)
	w, h := i32(math.round(want_w * f64(units))), i32(math.round(want_h * f64(units)))
	w = max(w, min_w)
	h = max(h, min_h)
	if max_w > 0 do w = min(w, max_w)
	if max_h > 0 do h = min(h, max_h)
	return w, h
}

os_window_close :: proc(host: ^Sdl_Host) {
	event: sdl.Event
	event.type = .WINDOW_CLOSE_REQUESTED
	event.window.windowID = sdl.GetWindowID(host.window)
	_ = sdl.PushEvent(&event)
}

os_window_increments :: proc(host: ^Sdl_Host, w, h: f64) -> bool {
	return false
}

os_window_began :: proc(host: ^Sdl_Host, action: string) -> bool {
	flags := sdl.GetWindowFlags(host.window)
	switch action {
	case "fullscreen":
		return .FULLSCREEN in flags
	case "windowed":
		return .FULLSCREEN not_in flags
	case "minimize":
		return .MINIMIZED in flags
	}
	return true
}

os_app_hidden :: proc() -> bool {
	return false
}

os_menu_pick :: proc(host: ^Sdl_Host, title, label, step: string) -> bool {
	return false
}

os_menu_open :: proc(host: ^Sdl_Host, title: string) -> bool {
	return false
}

os_menubar_titles :: proc() -> []string {
	return nil
}

os_script_app_reset :: proc() {}

os_serve_reset :: proc() {}

os_serve_stuck :: proc() -> bool {
	return false
}

native_menu_key :: proc(host: ^Sdl_Host, arg: string) -> bool {
	return false
}

palette_watch :: proc() {}
