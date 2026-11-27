package designobo

import "app:look"
import "app:platform"
import sdl "libs:dui/libs/sdl3"

Mods :: platform.Mods
Input_Event :: platform.Input_Event
Cursor :: platform.Cursor
Platform :: platform.Platform
Swap :: platform.Swap
Rect :: platform.Rect

contains :: platform.contains
tick_alloc :: platform.tick_alloc
die :: platform.die
platform_init :: platform.platform_init
platform_show :: platform.platform_show
platform_sizes :: platform.platform_sizes
now :: platform.now
platform_poll :: platform.platform_poll
mods_of :: platform.mods_of
apply_cursor :: platform.apply_cursor
clipboard_set :: platform.clipboard_set
clipboard_get :: platform.clipboard_get
swap :: platform.swap
swap_alloc :: platform.swap_alloc
swap_clone :: platform.swap_clone

Color :: look.Color

take_key :: proc(keycode: sdl.Keycode, mods: Mods = {}) -> bool {
	for &event in platform.state.events {
		if event.kind == .Key && !event.used && event.key == keycode && event.mods == mods {
			event.used = true
			return true
		}
	}
	return false
}
