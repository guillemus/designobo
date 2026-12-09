#+build darwin
#+private
package dui

import "base:intrinsics"
import "base:runtime"
import NS "core:sys/darwin/Foundation"
import objc "core:sys/darwin/ObjectiveC"
import sdl "libs/sdl3"

@(private = "file")
send :: intrinsics.objc_send

// NSDragOperation bits and NSDraggingContext values.
@(private = "file")
DRAG_COPY :: 1
@(private = "file")
DRAG_MOVE :: 16
@(private = "file")
OUTSIDE_APP :: 0
@(private = "file")
LEFT_MOUSE_DRAGGED :: 6

Os_Drag :: struct {
	// Scripted runs don't start the OS drag, which would take the user's real pointer; the
	// harness reads the items dui built for it instead.
	scripted: bool,
	source:   ^NS.Object,
	items:    ^NS.Object,
	win:      ^Window,
}

os_drag: Os_Drag

@(private = "file")
on_source_mask :: proc "c" (
	self: NS.id,
	cmd: NS.SEL,
	session: ^NS.Object,
	drag_context: NS.Integer,
) -> NS.UInteger {
	if drag_context == OUTSIDE_APP do return DRAG_COPY

	return DRAG_COPY | DRAG_MOVE
}

// The OS kept the mouse-up for itself, so the window gets one to end its press.
@(private = "file")
on_session_ended :: proc "c" (
	self: NS.id,
	cmd: NS.SEL,
	session: ^NS.Object,
	point: NS.Point,
	operation: NS.UInteger,
) {
	context = runtime.default_context()
	win := os_drag.win
	if win == nil do return

	ended_operation := Drag_Operation.None
	if operation != 0 {
		ended_operation = .Copy
	}
	if operation & DRAG_MOVE != 0 {
		ended_operation = .Move
	}
	drag_out_end(win.ui, ended_operation)
	x, y: f32
	_ = sdl.GetMouseState(&x, &y)
	event: sdl.Event
	event.type = .MOUSE_BUTTON_UP
	event.button.windowID = sdl.GetWindowID(win.window)
	event.button.button = sdl.BUTTON_LEFT
	event.button.x = x
	event.button.y = y
	_ = sdl.PushEvent(&event)
}

@(private = "file")
class_of :: proc(name: cstring) -> ^NS.Object {
	return (^NS.Object)(objc.objc_lookUpClass(name))
}

@(private = "file")
nsstr :: proc(text: string) -> ^NS.String {
	return NS.String.alloc()->initWithOdinString(text)->autorelease()
}

// The text as the drag image shows it, as AppKit draws a text drag.
@(private = "file")
text_image :: proc(text: string) -> (^NS.Object, NS.Size) {
	font := send(^NS.Object, class_of("NSFont"), "systemFontOfSize:", NS.Float(13))
	color := send(^NS.Object, class_of("NSColor"), "labelColor")
	keys := [2]NS.id{nsstr("NSFont"), nsstr("NSColor")}
	values := [2]NS.id{font, color}
	attributes := send(
		^NS.Object,
		class_of("NSDictionary"),
		"dictionaryWithObjects:forKeys:count:",
		&values,
		&keys,
		NS.UInteger(2),
	)
	allocated_string := send(^NS.Object, class_of("NSAttributedString"), "alloc")
	shown := send(
		^NS.Object,
		allocated_string,
		"initWithString:attributes:",
		nsstr(text),
		attributes,
	)
	defer send(nil, shown, "release")
	size := send(NS.Size, shown, "size")
	size = {min(max(size.width, 1), 480), max(size.height, 1)}
	allocated_image := send(^NS.Object, class_of("NSImage"), "alloc")
	image := send(^NS.Object, allocated_image, "initWithSize:", size)
	send(nil, image, "lockFocus")
	send(nil, shown, "drawAtPoint:", NS.Point{0, 0})
	send(nil, image, "unlockFocus")
	return send(^NS.Object, image, "autorelease"), size
}

@(private = "file")
source_object :: proc() -> ^NS.Object {
	if os_drag.source != nil do return os_drag.source

	class := objc.objc_allocateClassPair(objc.objc_lookUpClass("NSObject"), "DuiDragSource", 0)
	objc.class_addMethod(
		class,
		objc.sel_registerName("draggingSession:sourceOperationMaskForDraggingContext:"),
		objc.IMP(rawptr(on_source_mask)),
		"Q@:@q",
	)
	objc.class_addMethod(
		class,
		objc.sel_registerName("draggingSession:endedAtPoint:operation:"),
		objc.IMP(rawptr(on_session_ended)),
		"v@:@{CGPoint=dd}Q",
	)
	objc.class_addProtocol(class, objc.objc_getProtocol("NSDraggingSource"))
	objc.objc_registerClassPair(class)
	os_drag.source = (^NS.Object)(objc.class_createInstance(class, 0))
	return os_drag.source
}

// Starts the OS drag of text that left the window: plain text on the pasteboard, and the text
// as its image.
drag_out_sync :: proc(win: ^Window) {
	drag := &win.ui.shell.drag_out
	if drag.text == "" do return

	os_drag.win = win
	text := drag.text
	defer {
		delete(drag.text, win.ui.allocator)
		drag.text = ""
	}
	window_props := sdl.GetWindowProperties(win.window)
	nswindow := (^NS.Object)(
		sdl.GetPointerProperty(window_props, sdl.PROP_WINDOW_COCOA_WINDOW_POINTER, nil),
	)
	if nswindow == nil do return

	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	allocated_item := send(^NS.Object, class_of("NSPasteboardItem"), "alloc")
	item := send(^NS.Object, allocated_item, "init")
	defer send(nil, item, "release")
	text_string := nsstr(text)
	type_string := nsstr("public.utf8-plain-text")
	send(bool, item, "setString:forType:", text_string, type_string)
	allocated_dragging := send(^NS.Object, class_of("NSDraggingItem"), "alloc")
	dragging := send(^NS.Object, allocated_dragging, "initWithPasteboardWriter:", item)
	defer send(nil, dragging, "release")
	view := send(^NS.Object, nswindow, "contentView")
	bounds := send(NS.Rect, view, "bounds")
	image, size := text_image(text)
	rect := drag.rect
	y := bounds.size.height - NS.Float(rect.y) - size.height
	if send(bool, view, "isFlipped") {
		y = NS.Float(rect.y)
	}
	send(nil, dragging, "setDraggingFrame:contents:", NS.Rect{{NS.Float(rect.x), y}, size}, image)
	items := send(^NS.Object, class_of("NSArray"), "arrayWithObject:", dragging)

	if os_drag.items != nil {
		send(nil, os_drag.items, "release")
	}
	os_drag.items = send(^NS.Object, items, "retain")
	when DUI_TEST {
		if os_drag.scripted do return
	}

	event := send(^NS.Object, class_of("NSApplication"), "sharedApplication")
	event = send(^NS.Object, event, "currentEvent")
	if event == nil || send(NS.UInteger, event, "type") != LEFT_MOUSE_DRAGGED {
		location := send(NS.Point, nswindow, "mouseLocationOutsideOfEventStream")
		process_info := send(^NS.Object, class_of("NSProcessInfo"), "processInfo")
		uptime := send(NS.TimeInterval, process_info, "systemUptime")
		window_number := send(NS.Integer, nswindow, "windowNumber")
		event = send(
			^NS.Object,
			class_of("NSEvent"),
			"mouseEventWithType:location:modifierFlags:timestamp:windowNumber:context:eventNumber:clickCount:pressure:",
			NS.UInteger(LEFT_MOUSE_DRAGGED),
			location,
			NS.UInteger(0),
			uptime,
			window_number,
			rawptr(nil),
			NS.Integer(0),
			NS.Integer(1),
			f32(1),
		)
	}
	dragging_source := source_object()
	session := send(
		^NS.Object,
		view,
		"beginDraggingSessionWithItems:event:source:",
		items,
		event,
		dragging_source,
	)
	if session != nil {
		send(nil, session, "setAnimatesToStartingPositionsOnCancelOrFail:", NS.BOOL(true))
	}
}
