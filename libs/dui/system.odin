#+build !js
package dui

import sdl "libs/sdl3"

system_prefers_dark :: proc() -> bool {
	return sdl.GetSystemTheme() == .DARK
}
