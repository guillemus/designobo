package designobo

import "app:db"
import "base:runtime"
import "core:strings"
import "core:time"
import "libs:dui"
import sdl "libs:dui/libs/sdl3"

// `designobo open` asks through the database: it stores a reference in the "open" pref, and the app
// open on that database, or the one it then starts, takes it and goes there.

@(private = "file")
OPEN_PREF :: "open"

@(private = "file")
OPEN_WAIT :: 1500 * time.Millisecond

@(private = "file")
OPEN_CHECK_EVERY :: 25 * time.Millisecond

// Taken, and waiting for the user to finish what they're doing.
@(private = "file")
open_waiting: string

// open_ask asks the open app to show reference, and says whether one did.
open_ask :: proc(reference: Reference) -> (bool, db.Error) {
	if err := db.pref_set(OPEN_PREF, reference_text(reference)); err != nil do return false, err

	notify_post()
	start := time.tick_now()
	for time.tick_since(start) < OPEN_WAIT {
		time.sleep(OPEN_CHECK_EVERY)
		asked, err := db.pref_get(OPEN_PREF, context.temp_allocator)
		if err != nil do return false, err
		if asked == "" do return true, nil
	}

	return false, nil
}

// open_take takes what was asked for, if anything.
open_take :: proc() {
	asked, err := db.pref_get(OPEN_PREF, tick_alloc())
	if err != nil || asked == "" do return
	if db.pref_set(OPEN_PREF, "") != nil do return

	delete(open_waiting, runtime.heap_allocator())
	open_waiting = strings.clone(asked, runtime.heap_allocator())
}

// open_asked goes to what was asked for, once nothing is under way that it would interrupt.
open_asked :: proc() -> bool {
	if open_waiting == "" || user_busy() do return false

	asked := strings.clone(open_waiting, tick_alloc())
	delete(open_waiting, runtime.heap_allocator())
	open_waiting = ""

	reference := reference_parse(asked, tick_alloc()) or_return
	open_reference(reference)
	window_raise()
	return true
}

@(private = "file")
window_raise :: proc() {
	if dui.scripted(dui_host.ui) || control.enabled do return

	count: i32
	windows := sdl.GetWindows(&count)
	if windows == nil do return

	if count > 0 do _ = sdl.RaiseWindow(windows[0])
	sdl.free(rawptr(windows))
}
