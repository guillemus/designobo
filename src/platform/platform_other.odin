#+build !darwin
package platform

import sdl "vendor:sdl3"


native_cursors :: proc() -> [Cursor]rawptr {
	return {}
}

native_cursor_set :: proc(cursor: rawptr) {}

cursor_slipped :: proc(cursor: rawptr) -> bool {
	return false
}

fill_screen :: proc() {
	_ = sdl.MaximizeWindow(state.window)
}

window_chrome :: proc() {}

wheel_monitor :: proc() {}
