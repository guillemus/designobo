#+build !js
package dui

import sdl "vendor/sdl3"

system_prefers_dark :: proc() -> bool {
	return sdl.GetSystemTheme() == .DARK
}
