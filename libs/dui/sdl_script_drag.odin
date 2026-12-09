#+build darwin
#+private
package dui

import "base:intrinsics"
import "core:fmt"
import "core:path/filepath"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import objc "core:sys/darwin/ObjectiveC"
import sdl "libs/sdl3"
import AK "vendor:darwin/AppKit"

@(private = "file")
send :: intrinsics.objc_send

// The app's text drags: whether one started and how it ended, and for one that left the window
// the pasteboard types and image of the items dui gave the OS.
script_drag_expect :: proc(host: ^Sdl_Host, command, arg: string) {
	step := fmt.tprintf("%s:%s", command, arg)
	drag := &host.ui.shell.drag_out

	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	got: string
	switch command {
	case "expect-drag":
		got = "in-window"
		if drag.os do got = "os"
		if drag.started == 0 do got = "none"
	case "expect-drag-end":
		if drag.ended {
			got = strings.to_lower(fmt.tprint(drag.operation), context.temp_allocator)
		} else {
			got = "not ended"
		}
	case "expect-drag-types", "expect-drag-image":
		items := os_drag.items
		if !drag.os || items == nil || send(NS.UInteger, items, "count") == 0 {
			report(host, false, step, "no drag left the window")
			return
		}

		item := send(^NS.Object, items, "objectAtIndex:", NS.UInteger(0))
		if command == "expect-drag-image" {
			components := send(^NS.Object, item, "imageComponents")
			shown := components != nil && send(NS.UInteger, components, "count") > 0
			got = "none"
			if shown do got = "shown"
			break
		}

		pasteboard_item := send(^NS.Object, item, "item")
		types := send(^NS.Object, pasteboard_item, "types")
		names := make([dynamic]string, context.temp_allocator)
		for type_idx in 0 ..< int(send(NS.UInteger, types, "count")) {
			type_name := send(^NS.String, types, "objectAtIndex:", NS.UInteger(type_idx))->odinString(
				
			)
			append(&names, type_name)
		}

		got = strings.join(names[:], " ", context.temp_allocator)
		for name in names {
			if name == arg do got = arg
		}
	}

	report(host, got == arg, step, got)
}

// A drag from another app over the window: an NSDraggingInfo as AppKit hands the window, with
// its own pasteboard and the source's operations narrowed by the held keys.
@(private = "file")
fake: struct {
	info:     ^NS.Object,
	board:    ^AK.Pasteboard,
	location: NS.Point,
	window:   ^NS.Object,
}

@(private = "file")
fake_board :: proc "c" (self: NS.id, cmd: NS.SEL) -> ^AK.Pasteboard {
	return fake.board
}

@(private = "file")
fake_location :: proc "c" (self: NS.id, cmd: NS.SEL) -> NS.Point {
	return fake.location
}

// Option narrows a drag to copy, Command to move, as AppKit does.
@(private = "file")
fake_mask :: proc "c" (self: NS.id, cmd: NS.SEL) -> NS.UInteger {
	switch {
	case pointer_held & {.LALT, .RALT} != {}:
		return DROP_COPY
	case pointer_held & {.LGUI, .RGUI} != {}:
		return DROP_GENERIC | DROP_MOVE
	case pointer_held & {.LCTRL, .RCTRL} != {}:
		return DROP_LINK
	}
	return DROP_COPY | DROP_LINK | DROP_GENERIC | DROP_MOVE
}

@(private = "file")
fake_nil :: proc "c" (self: NS.id, cmd: NS.SEL) -> NS.id {
	return nil
}

@(private = "file")
fake_window :: proc "c" (self: NS.id, cmd: NS.SEL) -> ^NS.Object {
	return fake.window
}

@(private = "file")
fake_one :: proc "c" (self: NS.id, cmd: NS.SEL) -> NS.Integer {
	return 1
}

@(private = "file")
fake_zero :: proc "c" (self: NS.id, cmd: NS.SEL) -> NS.Integer {
	return 0
}

@(private = "file")
fake_info :: proc() -> ^NS.Object {
	if fake.info != nil do return fake.info

	class := objc.objc_allocateClassPair(
		objc.objc_lookUpClass("NSObject"),
		"DuiScriptDraggingInfo",
		0,
	)
	add :: proc(class: objc.Class, name: cstring, imp: rawptr, types: cstring) {
		objc.class_addMethod(class, objc.sel_registerName(name), objc.IMP(imp), types)
	}

	add(class, "draggingPasteboard", rawptr(fake_board), "@@:")
	add(class, "draggingLocation", rawptr(fake_location), "{CGPoint=dd}@:")
	add(class, "draggingSourceOperationMask", rawptr(fake_mask), "Q@:")
	add(class, "draggingSource", rawptr(fake_nil), "@@:")
	add(class, "draggingDestinationWindow", rawptr(fake_window), "@@:")
	add(class, "draggingSequenceNumber", rawptr(fake_one), "q@:")
	add(class, "numberOfValidItemsForDrop", rawptr(fake_one), "q@:")
	add(class, "draggingFormation", rawptr(fake_zero), "q@:")
	add(class, "animatesToDestination", rawptr(fake_zero), "c@:")
	add(class, "springLoadingHighlight", rawptr(fake_zero), "q@:")
	objc.class_addProtocol(class, objc.objc_getProtocol("NSDraggingInfo"))
	objc.objc_registerClassPair(class)

	fake.info = (^NS.Object)(objc.class_createInstance(class, 0))
	fake.board = AK.Pasteboard.pasteboardWithUniqueName()
	fake.board->retain()

	return fake.info
}

@(private = "file")
fake_window_of :: proc(host: ^Sdl_Host) -> ^NS.Object {
	window_props := sdl.GetWindowProperties(host.window)
	return (^NS.Object)(
		sdl.GetPointerProperty(window_props, sdl.PROP_WINDOW_COCOA_WINDOW_POINTER, nil),
	)
}

// Text or a file dragged from another app enters the window at pos.
script_drag_over :: proc(host: ^Sdl_Host, kind: string, pos: [2]f32) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	info := fake_info()
	fake.window = fake_window_of(host)
	fake.board->clearContents()

	if kind == "text" {
		text_string := NS.String.alloc()->initWithOdinString("dragged text")->autorelease()
		fake.board->setString(text_string, AK.PasteboardTypeString)
	} else {
		path, _ := filepath.abs("LICENSE", context.temp_allocator)
		path_string := NS.String.alloc()->initWithOdinString(path)->autorelease()
		url := NS.URL.fileURLWithPath(path_string)
		urls := [1]NS.id{url}
		objects := NS.Array.arrayWithObjects(raw_data(urls[:]), 1)
		_ = fake.board->writeObjects(objects)
	}

	view := send(^NS.Object, fake.window, "contentView")
	height := send(NS.Rect, view, "bounds").size.height
	fake.location = {NS.Float(pos.x), height - NS.Float(pos.y)}

	_ = send(NS.UInteger, fake.window, "draggingEntered:", info)
	_ = send(NS.UInteger, fake.window, "draggingUpdated:", info)
}

script_drag_leave :: proc(host: ^Sdl_Host) {
	if fake.info == nil do return

	send(nil, fake_window_of(host), "draggingExited:", fake.info)
}

// The cursor AppKit shows over the window: the window's answer to the drag's next update.
script_drop_cursor :: proc(host: ^Sdl_Host, want: string) {
	step := fmt.tprintf("expect-drop-cursor:%s", want)
	if fake.info == nil {
		report(host, false, step, "no drag is over the window")
		return
	}

	operation := send(NS.UInteger, fake_window_of(host), "draggingUpdated:", fake.info)

	got: string
	switch {
	case operation == 0:
		got = "none"
	case operation & DROP_COPY != 0:
		got = "copy"
	case operation & DROP_MOVE != 0:
		got = "move"
	case operation & DROP_LINK != 0:
		got = "link"
	case:
		got = "generic"
	}

	report(host, got == want, step, got)
}

drag_reset :: proc() {
	fake = {}
}
