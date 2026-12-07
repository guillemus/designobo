#+build !darwin
#+build !js
package dui

import sdl "libs/sdl3"

system_prefers_reduced_motion :: proc() -> bool {
	return false
}

system_secure_input :: proc(on: bool) {}

@(private)
system_substitutions_panel :: proc() {}

system_settings_read :: proc() -> System_Settings {
	return default_system_settings()
}

system_settings_watch :: proc(event_type: u32) {}

system_hide_app :: proc(others: bool) {}

system_watch_reopen :: proc(window: ^sdl.Window) {}

system_watch_pinch :: proc(window: ^sdl.Window) {}

pinch_end_cancelled :: proc() -> bool {
	return false
}

system_watch_zoom :: proc(window: ^sdl.Window) {}

system_vibrancy :: proc(window: ^sdl.Window) -> bool {
	return false
}

window_backdrop :: proc(window: ^sdl.Window) -> ([3]u8, bool) {
	return {}, .TRANSPARENT in sdl.GetWindowFlags(window)
}

vibrancy_sync :: proc(win: ^Window) {}

@(private)
NATIVE_TOOLBAR :: false

@(private)
menubar_install :: proc(win: ^Window) {}

@(private)
menubar_sync :: proc(win: ^Window) {}

@(private)
menubar_focus :: proc(win: ^Window) {}

@(private)
window_cascade :: proc(window, from: ^sdl.Window) {}

@(private)
menubar_forget :: proc(win: ^Window) {}

@(private)
shell_sync :: proc(win: ^Window) {}

@(private)
drop_forget :: proc(win: ^Window) {}

// Drags out to other apps go through AppKit; elsewhere they stay in the app.
@(private)
Os_Drag :: struct {
	scripted: bool,
}

@(private)
os_drag: Os_Drag

@(private)
native_cursors :: proc() -> (cursors: [Cursor]rawptr) {
	return
}

@(private)
native_cursor_set :: proc(cursor: rawptr) {}

@(private)
native_cursor_slipped :: proc(cursor: rawptr) -> bool {
	return false
}

@(private)
native_pointer_hide :: proc(hide: bool) {}

@(private)
native_app_unhide :: proc() {}

@(private)
native_cursor_rects_changed :: proc(window: ^sdl.Window) {}

// Native context menus are AppKit's; elsewhere dui draws its own, so none is ever asked for.
@(private)
menu_popup :: proc(win: ^Window, menu: ^Native_Menu) -> Id {
	return 0
}

@(private)
window_platform_attach :: proc(win: ^Window) {}

@(private)
window_platform_detach :: proc(win: ^Window) {}

@(private)
window_titlebar_measure :: proc(win: ^Window) {}

@(private)
window_titlebar_restyle :: proc(win: ^Window) {}

@(private)
titlebar_moves_install :: proc() {}

@(private)
Wheel_Note :: struct {
	precise: bool,
	delta:   [2]f64,
}

@(private)
wheel_note_take :: proc() -> (note: Wheel_Note, ok: bool) {
	return
}

@(private, deferred_out = frame_pool_drain)
frame_pool :: proc() -> rawptr {
	return nil
}

@(private)
frame_pool_drain :: proc(pool: rawptr) {}
