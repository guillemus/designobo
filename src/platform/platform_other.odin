#+build !darwin
package platform

import sdl "../../vendor/doui/vendor/sdl3"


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

window_chrome :: proc() {
	state.traffic_lights_x = 64
}

wheel_monitor :: proc() {}
