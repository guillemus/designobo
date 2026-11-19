package designobo

import "platform"
import "ui"

Mods :: platform.Mods
Input_Event :: platform.Input_Event
Cursor :: platform.Cursor
Platform :: platform.Platform
Swap :: platform.Swap
Rect :: platform.Rect

plat: ^platform.Platform

@(init)
bind_platform :: proc "contextless" () {
	plat = &platform.plat
}

contains :: platform.contains
frame_alloc :: platform.frame_alloc
die :: platform.die
platform_init :: platform.platform_init
platform_show :: platform.platform_show
platform_sizes :: platform.platform_sizes
now :: platform.now
platform_poll :: platform.platform_poll
mods_of :: platform.mods_of
set_cursor :: platform.set_cursor
apply_cursor :: platform.apply_cursor
clipboard_set :: platform.clipboard_set
clipboard_get :: platform.clipboard_get
swap :: platform.swap
swap_alloc :: platform.swap_alloc
swap_clone :: platform.swap_clone

Color :: ui.Color
Target :: ui.Target
wake_in :: ui.wake_in
