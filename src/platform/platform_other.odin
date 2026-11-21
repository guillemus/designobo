#+build !darwin
package platform

import sdl "vendor:sdl3"


native_cursors :: proc() -> [Cursor]rawptr {
	return {}
}

native_cursor_set :: proc(c: rawptr) {}

fill_screen :: proc() {
	_ = sdl.MaximizeWindow(plat.window)
}

window_chrome :: proc() {}

wheel_monitor :: proc() {}
