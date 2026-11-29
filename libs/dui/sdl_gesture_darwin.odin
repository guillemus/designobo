#+build !js
#+private
package dui

import "base:intrinsics"
import "base:runtime"
import NS "core:sys/darwin/Foundation"
import objc "core:sys/darwin/ObjectiveC"
import sdl "libs/sdl3"

// SDL ends a cancelled magnify gesture with a plain PINCH_END. Its listener's magnifyWithEvent:
// still sees the NSEvent phase, so a wrapper notes, for each end in order, whether it was a cancel.

@(private = "file")
NS_EVENT_PHASE_ENDED :: 8

@(private = "file")
NS_EVENT_PHASE_CANCELLED :: 16

@(private = "file")
Pinch_Watch :: struct {
	ctx:      runtime.Context,
	original: proc "c" (self: ^NS.Object, cmd: objc.SEL, event: ^NS.Object),
	ends:     [dynamic]bool,
}

@(private = "file")
pinch_watch: Pinch_Watch

system_watch_pinch :: proc(window: ^sdl.Window) {
	if pinch_watch.original != nil do return

	props := sdl.GetWindowProperties(window)
	window_pointer := sdl.GetPointerProperty(props, sdl.PROP_WINDOW_COCOA_WINDOW_POINTER, nil)
	nswindow := (^NS.Object)(window_pointer)
	if nswindow == nil do return

	listener := intrinsics.objc_send(^NS.Object, nswindow, "delegate")
	if listener == nil do return

	class := objc.object_getClass(listener)
	sel := objc.sel_registerName("magnifyWithEvent:")
	method := objc.class_getInstanceMethod(class, sel)
	if method == nil do return

	pinch_watch.ctx = runtime.default_context()
	pinch_watch.ends = make([dynamic]bool, runtime.default_allocator())
	pinch_watch.original = auto_cast objc.method_getImplementation(method)
	objc.class_replaceMethod(class, sel, objc.IMP(rawptr(on_magnify)), "v@:@")
}

@(private = "file")
on_magnify :: proc "c" (self: ^NS.Object, cmd: objc.SEL, event: ^NS.Object) {
	context = pinch_watch.ctx
	phase := intrinsics.objc_send(NS.UInteger, event, "phase")
	if phase == NS_EVENT_PHASE_ENDED || phase == NS_EVENT_PHASE_CANCELLED {
		append(&pinch_watch.ends, phase == NS_EVENT_PHASE_CANCELLED)
	}
	pinch_watch.original(self, cmd, event)
}

// Whether the next PINCH_END came from a cancelled gesture.
pinch_end_cancelled :: proc() -> bool {
	if len(pinch_watch.ends) == 0 do return false

	cancelled := pinch_watch.ends[0]
	ordered_remove(&pinch_watch.ends, 0)
	return cancelled
}

foreign import core_graphics "system:CoreGraphics.framework"

@(private = "file", default_calling_convention = "c")
foreign core_graphics {
	CGEventCreate :: proc(source: rawptr) -> rawptr ---
	CGEventSetType :: proc(event: rawptr, type: u32) ---
	CGEventSetIntegerValueField :: proc(event: rawptr, field: u32, value: i64) ---
	CGEventSetDoubleValueField :: proc(event: rawptr, field: u32, value: f64) ---
	CFRelease :: proc(value: rawptr) ---
}

// A trackpad magnify event in the given gesture phase (1 began, 2 changed, 4 ended, 8 cancelled),
// sent through the window's listener as AppKit would.
script_magnify :: proc(host: ^Sdl_Host, phase: i64, magnification: f64 = 0) -> bool {
	GESTURE_EVENT :: 29
	GESTURE_HID_TYPE :: 110
	GESTURE_ZOOM_VALUE :: 113
	GESTURE_PHASE :: 132
	HID_ZOOM :: 8

	props := sdl.GetWindowProperties(host.window)
	window_pointer := sdl.GetPointerProperty(props, sdl.PROP_WINDOW_COCOA_WINDOW_POINTER, nil)
	nswindow := (^NS.Object)(window_pointer)
	if nswindow == nil do return false

	listener := intrinsics.objc_send(^NS.Object, nswindow, "delegate")
	if listener == nil do return false

	cg_event := CGEventCreate(nil)
	if cg_event == nil do return false

	defer CFRelease(cg_event)

	CGEventSetType(cg_event, GESTURE_EVENT)
	CGEventSetIntegerValueField(cg_event, GESTURE_HID_TYPE, HID_ZOOM)
	CGEventSetDoubleValueField(cg_event, GESTURE_ZOOM_VALUE, magnification)
	CGEventSetIntegerValueField(cg_event, GESTURE_PHASE, phase)

	event_class := (^NS.Object)(objc.objc_lookUpClass("NSEvent"))
	event := intrinsics.objc_send(^NS.Object, event_class, "eventWithCGEvent:", cg_event)
	if event == nil do return false

	intrinsics.objc_send(nil, listener, "magnifyWithEvent:", event)
	return true
}

pinch_reset :: proc() {
	clear(&pinch_watch.ends)
}
