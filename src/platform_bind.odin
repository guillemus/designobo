package designobo

import "app:look"
import "app:platform"
import "core:mem"
import "libs:dui"

Mods :: platform.Mods
Cursor :: dui.Cursor
Platform :: platform.Platform
Swap :: platform.Swap
Rect :: platform.Rect

contains :: platform.contains
tick_alloc :: platform.tick_alloc
die :: platform.die
now :: platform.now
mods_of :: platform.mods_of
swap :: platform.swap
swap_alloc :: platform.swap_alloc
swap_clone :: platform.swap_clone

Color :: look.Color

// An app shortcut: a focused field keeps the keys it takes, and nothing behind a modal fires.
take_key :: proc(key: dui.Key, mods: dui.Mods = {}) -> bool {
	return dui.shortcut(dui_host.ctx, mods, key)
}

// The cursor over the canvas and Designobo's own drawing; dui's controls set their own over it.
set_cursor :: proc(cursor: Cursor) {
	dui_host.ctx.cursor = cursor
}

clipboard_set :: proc(text: string) {
	dui.window_clipboard_set(nil, text)
}

clipboard_get :: proc(allocator: mem.Allocator) -> string {
	return dui.window_clipboard_get(nil, allocator)
}
