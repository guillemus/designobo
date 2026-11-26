package platform

import sdl "../../vendor/doui/vendor/sdl3"
import "base:intrinsics"
import "base:runtime"
import objc "core:sys/darwin/ObjectiveC"

native_cursors :: proc() -> [Cursor]rawptr {
	return {
		.Default = intrinsics.objc_send(^NS_Cursor, NS_Cursor, "arrowCursor"),
		.Text = intrinsics.objc_send(^NS_Cursor, NS_Cursor, "IBeamCursor"),
		.Pointer = intrinsics.objc_send(^NS_Cursor, NS_Cursor, "pointingHandCursor"),
		.Grab = intrinsics.objc_send(^NS_Cursor, NS_Cursor, "openHandCursor"),
		.Grabbing = intrinsics.objc_send(^NS_Cursor, NS_Cursor, "closedHandCursor"),
		.Move = intrinsics.objc_send(^NS_Cursor, NS_Cursor, "arrowCursor"),
		.Resize_EW = intrinsics.objc_send(^NS_Cursor, NS_Cursor, "resizeLeftRightCursor"),
		.Resize_NS = intrinsics.objc_send(^NS_Cursor, NS_Cursor, "resizeUpDownCursor"),
		.Resize_NWSE = ns_diagonal(true),
		.Resize_NESW = ns_diagonal(false),
	}
}

native_cursor_set :: proc(cursor: rawptr) {
	intrinsics.objc_send(nil, (^NS_Cursor)(cursor), "set")
}

cursor_slipped :: proc(cursor: rawptr) -> bool {
	return intrinsics.objc_send(rawptr, NS_Cursor, "currentCursor") != cursor
}

@(objc_class = "NSCursor")
NS_Cursor :: struct {
	using _: intrinsics.objc_object,
}

// The diagonal resize cursors are private to AppKit; the crosshair stands in if they go away.
ns_diagonal :: proc(nwse: bool) -> ^NS_Cursor {
	if nwse {
		selector := intrinsics.objc_find_selector("_windowResizeNorthWestSouthEastCursor")
		if intrinsics.objc_send(bool, NS_Cursor, "respondsToSelector:", selector) {
			return intrinsics.objc_send(^NS_Cursor, NS_Cursor, "_windowResizeNorthWestSouthEastCursor")
		}
	} else {
		selector := intrinsics.objc_find_selector("_windowResizeNorthEastSouthWestCursor")
		if intrinsics.objc_send(bool, NS_Cursor, "respondsToSelector:", selector) {
			return intrinsics.objc_send(^NS_Cursor, NS_Cursor, "_windowResizeNorthEastSouthWestCursor")
		}
	}

	return intrinsics.objc_send(^NS_Cursor, NS_Cursor, "crosshairCursor")
}

// The app draws its own title bar: the content runs up under a transparent one, an empty
// toolbar makes it 52pt tall so the traffic lights centre in the 52pt headers, and the areas the chrome
// marks as state.drag move the window.

@(objc_class = "NSWindow")
NS_Window :: struct {
	using _: intrinsics.objc_object,
}

@(objc_class = "NSToolbar")
NS_Toolbar :: struct {
	using _: intrinsics.objc_object,
}


NS_Rect :: struct {
	x, y, w, h: f64,
}

fill_screen :: proc() {
	window_props := sdl.GetWindowProperties(state.window)
	window_pointer := sdl.GetPointerProperty(window_props, sdl.PROP_WINDOW_COCOA_WINDOW_POINTER, nil)
	ns_window := (^NS_Window)(window_pointer)
	if ns_window == nil {
		return
	}

	screen := intrinsics.objc_send(rawptr, ns_window, "screen")
	if screen == nil {
		return
	}

	visible_frame := intrinsics.objc_send(NS_Rect, (^NS_Window)(screen), "visibleFrame")
	intrinsics.objc_send(nil, ns_window, "setFrame:display:", visible_frame, bool(true))
	_ = sdl.SyncWindow(state.window)
}

window_chrome :: proc() {
	window_props := sdl.GetWindowProperties(state.window)
	window_pointer := sdl.GetPointerProperty(window_props, sdl.PROP_WINDOW_COCOA_WINDOW_POINTER, nil)
	ns_window := (^NS_Window)(window_pointer)
	if ns_window == nil {
		return
	}

	FULL_SIZE_CONTENT_VIEW :: 1 << 15
	TITLE_HIDDEN :: 1
	TOOLBAR_STYLE_UNIFIED :: 3
	TITLEBAR_SEPARATOR_NONE :: 1

	style_mask := intrinsics.objc_send(uint, ns_window, "styleMask")
	intrinsics.objc_send(nil, ns_window, "setStyleMask:", style_mask | FULL_SIZE_CONTENT_VIEW)
	intrinsics.objc_send(nil, ns_window, "setTitlebarAppearsTransparent:", bool(true))
	intrinsics.objc_send(nil, ns_window, "setTitleVisibility:", int(TITLE_HIDDEN))
	intrinsics.objc_send(nil, ns_window, "disableCursorRects")

	new_toolbar := intrinsics.objc_send(^NS_Toolbar, NS_Toolbar, "alloc")
	toolbar := intrinsics.objc_send(^NS_Toolbar, new_toolbar, "init")
	intrinsics.objc_send(nil, ns_window, "setToolbar:", toolbar)
	intrinsics.objc_send(nil, ns_window, "setToolbarStyle:", int(TOOLBAR_STYLE_UNIFIED)) // unified
	intrinsics.objc_send(nil, ns_window, "setTitlebarSeparatorStyle:", int(TITLEBAR_SEPARATOR_NONE))

	ZOOM_BUTTON :: 2
	state.traffic_lights_x = 74
	zoom := intrinsics.objc_send(^NS_View, ns_window, "standardWindowButton:", int(ZOOM_BUTTON))
	if zoom != nil {
		bounds := intrinsics.objc_send(NS_Rect, zoom, "bounds")
		frame := intrinsics.objc_send(NS_Rect, zoom, "convertRect:toView:", bounds, rawptr(nil))
		state.traffic_lights_x = f32(frame.x + frame.w)
	}

	hit_test :: proc "c" (window: ^sdl.Window, point: ^sdl.Point, data: rawptr) -> sdl.HitTestResult {
		context = runtime.default_context()
		mouse_point := [2]f32{f32(point.x), f32(point.y)}

		for rect in state.no_drag {
			if rect.w > 0 && contains(rect, mouse_point) {
				return .NORMAL
			}
		}

		for rect in state.drag {
			if rect.w > 0 && contains(rect, mouse_point) {
				return .DRAGGABLE
			}
		}

		return .NORMAL
	}
	_ = sdl.SetWindowHitTest(state.window, hit_test, nil)

	no_titlebar_move :: proc "c" (view: ^NS_View, cmd: objc.SEL) -> NS_Rect {
		window := intrinsics.objc_send(^NS_Window, view, "window")
		if window != nil && intrinsics.objc_send(bool, window, "isMovableByWindowBackground") {
			return {}
		}
		return intrinsics.objc_send(NS_Rect, view, "bounds")
	}
	sdl_view := objc.objc_getClass("SDL3View")
	if sdl_view != nil {
		objc.class_replaceMethod(
			sdl_view,
			objc.sel_registerName("_opaqueRectForWindowMoveWhenInTitlebar"),
			transmute(objc.IMP)rawptr(no_titlebar_move),
			"{CGRect={CGPoint=dd}{CGSize=dd}}16@0:8",
		)
	}
}

@(objc_class = "NSView")
NS_View :: struct {
	using _: intrinsics.objc_object,
}

@(objc_class = "NSEvent")
NS_Event :: struct {
	using _: intrinsics.objc_object,
}

Block_Descriptor :: struct {
	reserved, size: uint,
}

Block_Literal :: struct {
	isa:        rawptr,
	flags:      i32,
	reserved:   i32,
	invoke:     rawptr,
	descriptor: ^Block_Descriptor,
}

foreign import libSystem "system:System"
@(default_calling_convention = "c")
foreign libSystem {
	_NSConcreteGlobalBlock: intrinsics.objc_class
}

wheel_block_descriptor := Block_Descriptor{0, size_of(Block_Literal)}
wheel_block: Block_Literal

wheel_monitor :: proc() {
	SCROLL_WHEEL_MASK :: u64(1) << 22
	BLOCK_IS_GLOBAL :: 1 << 28

	POINTS_PER_LINE :: 40

	on_wheel :: proc "c" (block: rawptr, ns_event: ^NS_Event) -> ^NS_Event {
		if intrinsics.objc_send(bool, ns_event, "hasPreciseScrollingDeltas") {
			state.wheel_px += {
				intrinsics.objc_send(f64, ns_event, "scrollingDeltaX"),
				intrinsics.objc_send(f64, ns_event, "scrollingDeltaY"),
			}
		} else {
			SHIFT :: uint(1) << 17
			delta_x := intrinsics.objc_send(f64, ns_event, "deltaX")
			modifier_flags := intrinsics.objc_send(uint, ns_event, "modifierFlags")
			if modifier_flags & SHIFT == 0 {
				delta_x = -delta_x
			}

			delta_y := intrinsics.objc_send(f64, ns_event, "deltaY")
			state.wheel_px += {delta_x, delta_y} * POINTS_PER_LINE
		}

		return ns_event
	}

	wheel_block = {
		isa        = &_NSConcreteGlobalBlock,
		flags      = BLOCK_IS_GLOBAL,
		invoke     = rawptr(on_wheel),
		descriptor = &wheel_block_descriptor,
	}

	monitor := intrinsics.objc_send(
		rawptr,
		NS_Event,
		"addLocalMonitorForEventsMatchingMask:handler:",
		SCROLL_WHEEL_MASK,
		&wheel_block,
	)
	state.wheel_raw = monitor != nil
}
