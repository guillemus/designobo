package dui

import sdl "libs/sdl3"

system_prefers_reduced_motion :: proc() -> bool {
	return false
}

system_settings_read :: proc() -> System_Settings {
	return default_system_settings()
}

system_settings_watch :: proc(event_type: u32) {}

// The window manager places new windows.
@(private)
window_cascade :: proc(window, from: ^sdl.Window) {}
