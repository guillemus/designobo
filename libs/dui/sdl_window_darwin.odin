#+build !js
package dui

import "base:intrinsics"
import "base:runtime"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import objc "core:sys/darwin/ObjectiveC"
import sdl "libs/sdl3"

@(private = "file")
send :: intrinsics.objc_send

@(private = "file")
cocoa_window :: proc(window: ^sdl.Window) -> ^NS.Object {
	props := sdl.GetWindowProperties(window)
	return (^NS.Object)(sdl.GetPointerProperty(props, sdl.PROP_WINDOW_COCOA_WINDOW_POINTER, nil))
}

@(private = "file")
cursor_class :: proc() -> ^NS.Object {
	return (^NS.Object)(objc.objc_lookUpClass("NSCursor"))
}

// AppKit's own cursors, which SDL lacks some of (the hands). The diagonal resize ones are private
// to AppKit, so the crosshair stands in if they go away.
@(private)
native_cursors :: proc() -> (cursors: [Cursor]rawptr) {
	@(static) cached: [Cursor]rawptr
	@(static) loaded: bool
	if loaded do return cached

	class := cursor_class()
	crosshair := send(rawptr, class, "crosshairCursor")
	arrow := send(rawptr, class, "arrowCursor")
	cached = {
		.Default     = arrow,
		.Pointer     = send(rawptr, class, "pointingHandCursor"),
		.Text        = send(rawptr, class, "IBeamCursor"),
		.Grab        = send(rawptr, class, "openHandCursor"),
		.Grabbing    = send(rawptr, class, "closedHandCursor"),
		.Move        = arrow,
		.Resize_EW   = send(rawptr, class, "resizeLeftRightCursor"),
		.Resize_NS   = send(rawptr, class, "resizeUpDownCursor"),
		.Not_Allowed = send(rawptr, class, "operationNotAllowedCursor"),
		.Crosshair   = crosshair,
		.Resize_NWSE = crosshair,
		.Resize_NESW = crosshair,
	}
	if move := hidden_cursor("move"); move != nil do cached[.Move] = move
	if send(
		bool,
		class,
		"respondsToSelector:",
		objc.sel_registerName("_windowResizeNorthWestSouthEastCursor"),
	) {
		cached[.Resize_NWSE] = send(rawptr, class, "_windowResizeNorthWestSouthEastCursor")
	} else if nwse := hidden_cursor("resizenorthwestsoutheast"); nwse != nil {
		cached[.Resize_NWSE] = nwse
	}
	if send(
		bool,
		class,
		"respondsToSelector:",
		objc.sel_registerName("_windowResizeNorthEastSouthWestCursor"),
	) {
		cached[.Resize_NESW] = send(rawptr, class, "_windowResizeNorthEastSouthWestCursor")
	} else if nesw := hidden_cursor("resizenortheastsouthwest"); nesw != nil {
		cached[.Resize_NESW] = nesw
	}
	for cursor in cached {
		if cursor != nil do send(nil, (^NS.Object)(cursor), "retain")
	}
	loaded = true
	return cached
}

// One of the system cursors HIServices keeps as files, which AppKit has no class method for, as
// SDL loads its move cursor.
@(private = "file")
hidden_cursor :: proc(name: string) -> rawptr {
	HISERVICES :: "/System/Library/Frameworks/ApplicationServices.framework/Versions/A/Frameworks/HIServices.framework/Versions/A/Resources/cursors/"
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()

	dir := strings.concatenate({HISERVICES, name, "/"}, context.temp_allocator)
	pdf := NS.String.alloc()->initWithOdinString(strings.concatenate({dir, "cursor.pdf"}, context.temp_allocator))->autorelease(
		
	)
	plist := NS.String.alloc()->initWithOdinString(strings.concatenate({dir, "info.plist"}, context.temp_allocator))->autorelease(
		
	)

	image := send(^NS.Object, (^NS.Object)(objc.objc_lookUpClass("NSImage")), "alloc")
	image = send(^NS.Object, image, "initWithContentsOfFile:", pdf)
	if image == nil do return nil
	defer send(nil, image, "release")

	info := send(
		^NS.Object,
		(^NS.Object)(objc.objc_lookUpClass("NSDictionary")),
		"dictionaryWithContentsOfFile:",
		plist,
	)
	if info == nil do return nil

	hot := NS.Point{}
	hot_x := NS.String.alloc()->initWithOdinString("hotx")->autorelease()
	hot_y := NS.String.alloc()->initWithOdinString("hoty")->autorelease()
	if x := send(^NS.Object, info, "objectForKey:", hot_x); x != nil do hot.x = send(f64, x, "doubleValue")
	if y := send(^NS.Object, info, "objectForKey:", hot_y); y != nil do hot.y = send(f64, y, "doubleValue")

	cursor := send(^NS.Object, cursor_class(), "alloc")
	cursor = send(^NS.Object, cursor, "initWithImage:hotSpot:", image, hot)
	return cursor
}

@(private)
native_cursor_set :: proc(cursor: rawptr) {
	send(nil, (^NS.Object)(cursor), "set")
}

// AppKit put another cursor up, as it does over the title bar, the window edges or after a menu.
@(private)
native_cursor_slipped :: proc(cursor: rawptr) -> bool {
	return send(rawptr, cursor_class(), "currentCursor") != cursor
}

// The view's cursor rect is dui's cursor, not the empty one SDL hides with, so hiding goes to
// NSCursor too.
@(private)
native_pointer_hide :: proc(hide: bool) {
	if hide {
		send(nil, cursor_class(), "hide")
	} else {
		send(nil, cursor_class(), "unhide")
	}
}

// Cmd+H hides the whole app, which a closed or minimized window check misses. Script runs show
// windows without activating, so parallel tests don't take focus.
@(private)
native_app_unhide :: proc() {
	if windowless do return

	app := send(
		^NS.Object,
		(^NS.Object)(objc.objc_lookUpClass("NSApplication")),
		"sharedApplication",
	)
	if !send(bool, app, "isHidden") do return

	if sdl.GetHintBoolean(sdl.HINT_WINDOW_ACTIVATE_WHEN_SHOWN, true) {
		send(nil, app, "unhide:", app)
	} else {
		send(nil, app, "unhideWithoutActivation")
	}
}

@(private = "file")
attached: [dynamic]^Window

@(private)
window_platform_attach :: proc(win: ^Window) {
	nswindow := cocoa_window(win.window)
	if nswindow == nil {
		window_titlebar_measure(win)
		return
	}

	append(&attached, win)
	win.native_cursors = native_cursors()
	cursor_rects_install()
	if win.custom_titlebar do titlebar_hide(nswindow)
	if win.maximize do fill_visible_frame(win.window, nswindow)
	event_monitor_install()
	window_titlebar_measure(win)
}

// SDL has AppKit put its own cursor back on every move that finds another one up, so the view's
// cursor rect is dui's cursor instead of SDL's arrow.
@(private = "file")
cursor_rects_install :: proc() {
	@(static) done: bool
	if done do return

	done = true
	view_class := objc.objc_getClass("SDL3View")
	if view_class == nil do return

	reset :: proc "c" (view: ^NS.Object, cmd: objc.SEL) {
		context = runtime.default_context()
		win := attached_of(send(^NS.Object, view, "window"))
		if win == nil do return

		native := win.native_cursors[win.cursor]
		if native == nil do return
		send(
			nil,
			view,
			"addCursorRect:cursor:",
			send(NS.Rect, view, "bounds"),
			(^NS.Object)(native),
		)
	}
	objc.class_replaceMethod(
		view_class,
		objc.sel_registerName("resetCursorRects"),
		objc.IMP(rawptr(reset)),
		"v16@0:8",
	)
}

@(private)
native_cursor_rects_changed :: proc(window: ^sdl.Window) {
	nswindow := cocoa_window(window)
	if nswindow == nil do return
	send(nil, nswindow, "invalidateCursorRectsForView:", send(^NS.Object, nswindow, "contentView"))
}

@(private)
window_platform_detach :: proc(win: ^Window) {
	for entry, entry_idx in attached {
		if entry == win {
			unordered_remove(&attached, entry_idx)
			break
		}
	}
	if len(attached) == 0 {
		delete(attached)
		attached = nil
		clear(&wheel_notes)
	}
}

// The content runs up under a transparent title bar; an empty unified toolbar without a separator
// makes it as tall as a toolbar window's, with the traffic lights centred in it.
@(private = "file")
titlebar_hide :: proc(nswindow: ^NS.Object) {
	FULL_SIZE_CONTENT_VIEW :: NS.UInteger(1 << 15)
	TITLE_HIDDEN :: NS.Integer(1)
	TOOLBAR_STYLE_UNIFIED :: NS.Integer(3)
	TITLEBAR_SEPARATOR_NONE :: NS.Integer(1)

	style_mask := send(NS.UInteger, nswindow, "styleMask")
	send(nil, nswindow, "setStyleMask:", style_mask | FULL_SIZE_CONTENT_VIEW)
	send(nil, nswindow, "setTitlebarAppearsTransparent:", NS.BOOL(true))
	send(nil, nswindow, "setTitleVisibility:", TITLE_HIDDEN)

	if send(^NS.Object, nswindow, "toolbar") == nil {
		toolbar := send(^NS.Object, (^NS.Object)(objc.objc_lookUpClass("NSToolbar")), "alloc")
		toolbar = send(^NS.Object, toolbar, "init")
		send(nil, nswindow, "setToolbar:", toolbar)
		send(nil, toolbar, "release")
	}
	send(nil, nswindow, "setToolbarStyle:", TOOLBAR_STYLE_UNIFIED)
	send(nil, nswindow, "setTitlebarSeparatorStyle:", TITLEBAR_SEPARATOR_NONE)
}

// SDL resets the style mask when full screen starts and ends, which drops titlebar_hide's full-size
// content view, so the title bar is set again once the transition has happened. In full screen the
// toolbar would still reserve its height above the content, so it is hidden until the window leaves.
@(private)
window_titlebar_restyle :: proc(win: ^Window) {
	FULL_SCREEN :: NS.UInteger(1 << 14)
	if nswindow := cocoa_window(win.window); nswindow != nil && win.custom_titlebar {
		toolbar := send(^NS.Object, nswindow, "toolbar")
		if send(NS.UInteger, nswindow, "styleMask") & FULL_SCREEN != 0 {
			if toolbar != nil && send(bool, toolbar, "isVisible") {
				send(nil, toolbar, "setVisible:", NS.BOOL(false))
				win.toolbar_hidden = true
			}
		} else {
			// Adding the toolbar back moves the frame, which the window must keep.
			frame := send(NS.Rect, nswindow, "frame")
			titlebar_hide(nswindow)
			send(nil, nswindow, "setFrame:display:", frame, NS.BOOL(true))
			toolbar = send(^NS.Object, nswindow, "toolbar")
			if win.toolbar_hidden && toolbar != nil {
				send(nil, toolbar, "setVisible:", NS.BOOL(true))
			}
			win.toolbar_hidden = false
		}
	}
	window_titlebar_measure(win)
}

// Where the app's own title bar content can start (after the zoom button) and how tall the title
// bar is; nothing in full screen, where AppKit hides both.
@(private)
window_titlebar_measure :: proc(win: ^Window) {
	shell := &win.ui.shell
	shell.titlebar = {}
	if !win.custom_titlebar do return

	if windowless {
		shell.titlebar = WINDOWLESS_TITLEBAR
		return
	}

	nswindow := cocoa_window(win.window)
	if nswindow == nil do return

	FULL_SCREEN :: NS.UInteger(1 << 14)
	if send(NS.UInteger, nswindow, "styleMask") & FULL_SCREEN != 0 do return

	ZOOM_BUTTON :: NS.UInteger(2)
	leading: f64 = 74
	if zoom := send(^NS.Object, nswindow, "standardWindowButton:", ZOOM_BUTTON); zoom != nil {
		bounds := send(NS.Rect, zoom, "bounds")
		frame := send(NS.Rect, zoom, "convertRect:toView:", bounds, rawptr(nil))
		leading = frame.origin.x + frame.size.width
	}

	content := send(^NS.Object, nswindow, "contentView")
	full := send(NS.Rect, content, "bounds")
	layout := send(NS.Rect, nswindow, "contentLayoutRect")
	shell.titlebar = {f32(leading), f32(max(full.size.height - layout.size.height, 0))}
}

// Fills the screen's usable area, without the menu bar and the Dock.
@(private = "file")
fill_visible_frame :: proc(window: ^sdl.Window, nswindow: ^NS.Object) {
	screen := send(^NS.Object, nswindow, "screen")
	if screen == nil {
		screen = send(^NS.Object, (^NS.Object)(objc.objc_lookUpClass("NSScreen")), "mainScreen")
	}
	if screen == nil do return

	visible := send(NS.Rect, screen, "visibleFrame")
	send(nil, nswindow, "setFrame:display:", visible, NS.BOOL(true))
	_ = sdl.SyncWindow(window)
}

// A press SDL's hit test marks as a window drag runs the drag through movableByWindowBackground.
// In the title bar AppKit asks the view for the rect that can't move the window, which is all of
// SDL's view; it is empty while a drag area is under the pointer.
@(private)
titlebar_moves_install :: proc() {
	@(static) done: bool
	if done do return

	done = true
	view_class := objc.objc_getClass("SDL3View")
	if view_class == nil do return

	opaque_rect :: proc "c" (view: ^NS.Object, cmd: objc.SEL) -> NS.Rect {
		window := send(^NS.Object, view, "window")
		if window != nil && send(bool, window, "isMovableByWindowBackground") {
			return {}
		}
		return send(NS.Rect, view, "bounds")
	}
	objc.class_replaceMethod(
		view_class,
		objc.sel_registerName("_opaqueRectForWindowMoveWhenInTitlebar"),
		objc.IMP(rawptr(opaque_rect)),
		"{CGRect={CGPoint=dd}{CGSize=dd}}16@0:8",
	)
}

@(private)
Wheel_Note :: struct {
	precise: bool,
	delta:   [2]f64,
}

// What AppKit said about each wheel event SDL turns into one: SDL drops whether the deltas are
// pixels from a trackpad or lines from a mouse.
@(private)
wheel_notes: [dynamic]Wheel_Note

@(private = "file")
WHEEL_NOTES_MAX :: 64

@(private)
wheel_note_take :: proc() -> (note: Wheel_Note, ok: bool) {
	if len(wheel_notes) == 0 do return {}, false

	note = wheel_notes[0]
	ordered_remove(&wheel_notes, 0)
	return note, true
}

@(private = "file")
Block_Descriptor :: struct {
	reserved, size: uint,
}

@(private = "file")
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
	@(private = "file")
	_NSConcreteGlobalBlock: intrinsics.objc_class
}

@(private = "file")
monitor_descriptor := Block_Descriptor{0, size_of(Block_Literal)}

@(private = "file")
monitor_block: Block_Literal

@(private = "file")
monitor_context: runtime.Context

@(private = "file")
attached_of :: proc(nswindow: ^NS.Object) -> ^Window {
	if nswindow == nil do return nil

	for win in attached {
		if cocoa_window(win.window) == nswindow do return win
	}
	return nil
}

@(private = "file")
on_event :: proc "c" (block: rawptr, event: ^NS.Object) -> ^NS.Object {
	context = monitor_context
	SCROLL_WHEEL :: NS.UInteger(22)
	LEFT_MOUSE_DOWN :: NS.UInteger(1)

	win := attached_of(send(^NS.Object, event, "window"))
	if win == nil do return event

	switch send(NS.UInteger, event, "type") {
	case SCROLL_WHEEL:
		delta := [2]f64{send(f64, event, "scrollingDeltaX"), send(f64, event, "scrollingDeltaY")}
		if delta == {} do return event

		if len(wheel_notes) >= WHEEL_NOTES_MAX do ordered_remove(&wheel_notes, 0)
		append(&wheel_notes, Wheel_Note{send(bool, event, "hasPreciseScrollingDeltas"), delta})

	case LEFT_MOUSE_DOWN:
		if send(NS.Integer, event, "clickCount") == 2 do drag_area_double_click(win, event)
	}
	return event
}

// A double click on a drag area does what one on the title bar would.
@(private = "file")
drag_area_double_click :: proc(win: ^Window, event: ^NS.Object) {
	if len(win.ui.shell.drag_areas) == 0 do return

	nswindow := cocoa_window(win.window)
	content := send(^NS.Object, nswindow, "contentView")
	height := send(NS.Rect, content, "bounds").size.height
	location := send(NS.Point, event, "locationInWindow")
	if !window_drag_at(win.ui, {f32(location.x), f32(height - location.y)}) do return

	defaults := send(
		^NS.Object,
		(^NS.Object)(objc.objc_lookUpClass("NSUserDefaults")),
		"standardUserDefaults",
	)
	key := NS.String.alloc()->initWithOdinString("AppleActionOnDoubleClick")
	defer key->release()
	action := ""
	if value := send(^NS.String, defaults, "stringForKey:", key); value != nil {
		action = value->odinString()
	}
	switch action {
	case "None":
	case "Minimize":
		send(nil, nswindow, "performMiniaturize:", rawptr(nil))
	case:
		send(nil, nswindow, "performZoom:", rawptr(nil))
	}
}

@(private = "file")
event_monitor_install :: proc() {
	@(static) installed: bool
	if installed do return

	installed = true
	monitor_context = context
	SCROLL_WHEEL_MASK :: u64(1) << 22
	LEFT_MOUSE_DOWN_MASK :: u64(1) << 1
	BLOCK_IS_GLOBAL :: 1 << 28

	monitor_block = {
		isa        = &_NSConcreteGlobalBlock,
		flags      = BLOCK_IS_GLOBAL,
		invoke     = rawptr(on_event),
		descriptor = &monitor_descriptor,
	}
	event_class := (^NS.Object)(objc.objc_lookUpClass("NSEvent"))
	_ = send(
		rawptr,
		event_class,
		"addLocalMonitorForEventsMatchingMask:handler:",
		SCROLL_WHEEL_MASK | LEFT_MOUSE_DOWN_MASK,
		&monitor_block,
	)
}

@(private)
windows_attached :: proc() -> int {
	return len(attached)
}
