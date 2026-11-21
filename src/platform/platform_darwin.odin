package platform

import "base:intrinsics"
import "base:runtime"
import sdl "vendor:sdl3"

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
		.Crosshair = intrinsics.objc_send(^NS_Cursor, NS_Cursor, "crosshairCursor"),
	}
}

native_cursor_set :: proc(c: rawptr) {
	intrinsics.objc_send(nil, (^NS_Cursor)(c), "set")
}

@(objc_class = "NSCursor")
NS_Cursor :: struct {
	using _: intrinsics.objc_object,
}

// The diagonal resize cursors are private to AppKit; the crosshair stands in if they go away.
ns_diagonal :: proc(nwse: bool) -> ^NS_Cursor {
	if nwse {
		sel := intrinsics.objc_find_selector("_windowResizeNorthWestSouthEastCursor")
		if intrinsics.objc_send(bool, NS_Cursor, "respondsToSelector:", sel) {
			return intrinsics.objc_send(^NS_Cursor, NS_Cursor, "_windowResizeNorthWestSouthEastCursor")
		}
	} else {
		sel := intrinsics.objc_find_selector("_windowResizeNorthEastSouthWestCursor")
		if intrinsics.objc_send(bool, NS_Cursor, "respondsToSelector:", sel) {
			return intrinsics.objc_send(^NS_Cursor, NS_Cursor, "_windowResizeNorthEastSouthWestCursor")
		}
	}
	return intrinsics.objc_send(^NS_Cursor, NS_Cursor, "crosshairCursor")
}

// The app draws its own title bar: the content runs up under a transparent one, an empty
// toolbar makes it 52pt tall so the traffic lights line up with the 56pt headers, and the areas the chrome
// marks as plat.drag move the window.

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
	win := (^NS_Window)(
		sdl.GetPointerProperty(sdl.GetWindowProperties(plat.window), sdl.PROP_WINDOW_COCOA_WINDOW_POINTER, nil),
	)
	if win == nil do return

	screen := intrinsics.objc_send(rawptr, win, "screen")
	if screen == nil do return
	frame := intrinsics.objc_send(NS_Rect, (^NS_Window)(screen), "visibleFrame")
	intrinsics.objc_send(nil, win, "setFrame:display:", frame, bool(true))
	_ = sdl.SyncWindow(plat.window)
}

window_chrome :: proc() {
	win := (^NS_Window)(
		sdl.GetPointerProperty(sdl.GetWindowProperties(plat.window), sdl.PROP_WINDOW_COCOA_WINDOW_POINTER, nil),
	)
	if win == nil do return

	FULL_SIZE_CONTENT_VIEW :: 1 << 15
	mask := intrinsics.objc_send(uint, win, "styleMask")
	intrinsics.objc_send(nil, win, "setStyleMask:", mask | FULL_SIZE_CONTENT_VIEW)
	intrinsics.objc_send(nil, win, "setTitlebarAppearsTransparent:", bool(true))
	intrinsics.objc_send(nil, win, "setTitleVisibility:", int(1))

	toolbar := intrinsics.objc_send(^NS_Toolbar, intrinsics.objc_send(^NS_Toolbar, NS_Toolbar, "alloc"), "init")
	intrinsics.objc_send(nil, win, "setToolbar:", toolbar)
	intrinsics.objc_send(nil, win, "setToolbarStyle:", int(3)) // unified
	intrinsics.objc_send(nil, win, "setTitlebarSeparatorStyle:", int(1))

	hit :: proc "c" (w: ^sdl.Window, p: ^sdl.Point, data: rawptr) -> sdl.HitTestResult {
		context = runtime.default_context()
		pt := [2]f32{f32(p.x), f32(p.y)}

		for r in plat.no_drag {
			if r.w > 0 && contains(r, pt) do return .NORMAL
		}

		for r in plat.drag {
			if r.w > 0 && contains(r, pt) do return .DRAGGABLE
		}

		return .NORMAL
	}
	_ = sdl.SetWindowHitTest(plat.window, hit, nil)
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

	on_wheel :: proc "c" (b: rawptr, e: ^NS_Event) -> ^NS_Event {
		if intrinsics.objc_send(bool, e, "hasPreciseScrollingDeltas") {
			plat.wheel_px += {
				intrinsics.objc_send(f64, e, "scrollingDeltaX"),
				intrinsics.objc_send(f64, e, "scrollingDeltaY"),
			}
		} else {
			SHIFT :: uint(1) << 17
			dx := intrinsics.objc_send(f64, e, "deltaX")
			if intrinsics.objc_send(uint, e, "modifierFlags") & SHIFT == 0 do dx = -dx
			plat.wheel_px += {dx, intrinsics.objc_send(f64, e, "deltaY")} * 40
		}

		return e
	}

	wheel_block = {
		isa        = &_NSConcreteGlobalBlock,
		flags      = BLOCK_IS_GLOBAL,
		invoke     = rawptr(on_wheel),
		descriptor = &wheel_block_descriptor,
	}

	m := intrinsics.objc_send(
		rawptr,
		NS_Event,
		"addLocalMonitorForEventsMatchingMask:handler:",
		SCROLL_WHEEL_MASK,
		&wheel_block,
	)
	plat.wheel_raw = m != nil
}
