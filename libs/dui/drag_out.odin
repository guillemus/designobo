package dui

import "core:strings"

Drag_Operation :: enum u8 {
	None,
	Copy,
	Move,
}

// A drag of the app's content, such as selected text: inside the window, then handed to the OS
// as a drag to other apps once it leaves the window.
@(private)
Drag_Out :: struct {
	started:   int,
	active:    bool,
	ended:     bool,
	operation: Drag_Operation,
	// Left the window this frame, for the platform to start the OS drag with.
	text:      string,
	rect:      Rect,
	os:        bool,
}

@(private)
drag_out_start :: proc(ui: ^UI) {
	drag := &ui.shell.drag_out
	invariant(!drag.active, "dui: drag_out started while one is active")
	drag.started += 1
	drag.active = true
	drag.ended = false
	drag.os = false
	drag.operation = .None
}

// The drag left the window: from here the OS moves the text, to another app or back.
@(private)
drag_out_leave :: proc(ui: ^UI, text: string, rect: Rect) {
	drag := &ui.shell.drag_out
	invariant(drag.active, "dui: drag_out left without an active drag")
	invariant(!drag.os, "dui: drag_out left the window twice")
	delete(drag.text, ui.allocator)
	drag.text = strings.clone(text, ui.allocator)
	drag.rect = rect
	drag.os = true
}

@(private)
drag_out_end :: proc(ui: ^UI, operation: Drag_Operation) {
	drag := &ui.shell.drag_out
	invariant(drag.active, "dui: drag_out ended without an active drag")
	drag.active = false
	drag.ended = true
	drag.operation = operation
	ui.dirty = true
}

@(private)
drag_out_destroy :: proc(ui: ^UI) {
	delete(ui.shell.drag_out.text, ui.allocator)
}

// What an OS drag over the window carries, as the platform read it from the drag's pasteboard.
Drop_Kind :: enum u8 {
	Unknown,
	Text,
	Files,
}

// Where an OS drag over the window would drop: the field that takes it, and what the drop does,
// for the OS to show as its cursor.
@(private)
Drop_State :: struct {
	kind:       Drop_Kind,
	hover:      Id,
	next_hover: Id,
	refused:    bool,
	files_read: bool,
	operation:  Drag_Operation,
}

// A field takes text dragged over it and refuses files.
@(private)
drop_offer :: proc(ui: ^UI, id: Id, takes_text: bool) {
	drop := &ui.shell.drop
	if takes_text && drop.kind != .Files {
		drop.next_hover = id
	} else {
		drop.refused = true
	}
}

@(private)
drop_frame_end :: proc(ui: ^UI) {
	drop := &ui.shell.drop
	drop.hover = 0
	if ui.drag_over {
		drop.hover = drop.next_hover
	}
	switch {
	case !ui.drag_over:
		drop.operation = .None
	case drop.hover != 0:
		drop.operation = .Copy
	case drop.refused:
		drop.operation = .None
	case:
		drop.operation = .None
		if drop.kind == .Files && drop.files_read {
			drop.operation = .Copy
		}
	}
	drop.next_hover = 0
	drop.refused = false
	drop.files_read = false
}
