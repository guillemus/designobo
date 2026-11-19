package platform

import ar "../arena"
import r "../render"
import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:strings"
import sdl "vendor:sdl3"

// The window and the real keyboard, mouse and trackpad, through SDL3. Input is gathered once a
// frame into a still picture plus an ordered queue of key and text events.

Mods :: bit_set[enum u8 {
	Shift,
	Ctrl,
	Alt,
	Cmd,
}]

Input_Kind :: enum u8 {
	Key,
	Text,
}

Input_Event :: struct {
	kind:   Input_Kind,
	key:    sdl.Keycode,
	mods:   Mods,
	repeat: bool,
	text:   string, // for Text, in the frame arena
	used:   bool,
}

Cursor :: enum u8 {
	Default,
	Text,
	Pointer,
	Grab,
	Grabbing,
	Move,
	Resize_EW,
	Resize_NS,
	Resize_NWSE,
	Resize_NESW,
	Crosshair,
}

Platform :: struct {
	window:      ^sdl.Window,
	shown:       bool,
	quit:        bool,
	w, h:        f32, // window size in points
	density:     f32, // pixels per point
	mouse:       [2]f32,
	down:        bool,
	pressed:     bool,
	released:    bool,
	clicks:      int,
	rpressed:    bool,
	mdown:       bool, // middle button
	mpressed:    bool,
	nav:         int, // the mouse's back (-1) or forward (1) button
	wheel:       [2]f32, // points
	wheel_px:    [2]f64,
	wheel_raw:   bool,
	wheel_mods:  Mods,
	wheel_step:  bool, // the wheel came in a mouse's notches, not a trackpad's smooth deltas
	pinch:       f32, // scale factor this frame, 1 for none
	display:     bool,
	mods:        Mods,
	space:       bool, // held
	events:      [dynamic]Input_Event,
	ime:         string,
	ime_mem:     Swap,
	cursors:     [Cursor]^NS_Cursor,
	sdl_cursors: [Cursor]^sdl.Cursor,
	cursor:      Cursor,
	cursor_want: Cursor,
	moved:       bool,
	input:       bool,
	notified:    bool,
	hidden:      bool,
	resized:     bool,
	window_size: [2]i32,
	maximize:    bool,
	drag:        [4]Rect, // empty title bar areas: they move the window
	no_drag:     [16]Rect, // controls inside them, which take clicks instead
	frame_arena: virtual.Arena,
	drops:       [dynamic]string,
	drop_at:     [2]f32,
}

plat: Platform

frame_alloc :: proc() -> runtime.Allocator {
	return virtual.arena_allocator(&plat.frame_arena)
}

die :: proc(what: string) -> ! {
	fmt.eprintfln("designobo: %s failed: %s", what, sdl.GetError())
	os.exit(1)
}

platform_init :: proc(w, h: i32, hidden: bool, maximize := false) {
	_ = sdl.SetHint(sdl.HINT_MAC_SCROLL_MOMENTUM, "1")
	_ = sdl.SetHint(sdl.HINT_MOUSE_FOCUS_CLICKTHROUGH, "1")
	if !sdl.Init({.VIDEO}) do die("SDL_Init")
	_ = virtual.arena_init_growing(&plat.frame_arena)

	plat.hidden = hidden
	w, h := w, h

	// Created at the screen's usable size, so the first frame is already drawn for it.
	screen: sdl.Rect
	if maximize && sdl.GetDisplayUsableBounds(sdl.GetPrimaryDisplay(), &screen) do w, h = screen.w, screen.h

	plat.window = sdl.CreateWindow("Designobo", w, h, {.RESIZABLE, .HIGH_PIXEL_DENSITY, .HIDDEN})
	if plat.window == nil do die("SDL_CreateWindow")

	_ = sdl.SetWindowMinimumSize(plat.window, 900, 560)
	plat.maximize = maximize
	window_chrome()
	wheel_monitor()
	_ = sdl.StartTextInput(plat.window)

	plat.cursors = {
		.Default     = intrinsics.objc_send(^NS_Cursor, NS_Cursor, "arrowCursor"),
		.Text        = intrinsics.objc_send(^NS_Cursor, NS_Cursor, "IBeamCursor"),
		.Pointer     = intrinsics.objc_send(^NS_Cursor, NS_Cursor, "pointingHandCursor"),
		.Grab        = intrinsics.objc_send(^NS_Cursor, NS_Cursor, "openHandCursor"),
		.Grabbing    = intrinsics.objc_send(^NS_Cursor, NS_Cursor, "closedHandCursor"),
		.Move        = intrinsics.objc_send(^NS_Cursor, NS_Cursor, "arrowCursor"),
		.Resize_EW   = intrinsics.objc_send(^NS_Cursor, NS_Cursor, "resizeLeftRightCursor"),
		.Resize_NS   = intrinsics.objc_send(^NS_Cursor, NS_Cursor, "resizeUpDownCursor"),
		.Resize_NWSE = ns_diagonal(true),
		.Resize_NESW = ns_diagonal(false),
		.Crosshair   = intrinsics.objc_send(^NS_Cursor, NS_Cursor, "crosshairCursor"),
	}
	sys := [Cursor]sdl.SystemCursor {
		.Default     = .DEFAULT,
		.Text        = .TEXT,
		.Pointer     = .POINTER,
		.Grab        = .DEFAULT,
		.Grabbing    = .DEFAULT,
		.Move        = .DEFAULT,
		.Resize_EW   = .EW_RESIZE,
		.Resize_NS   = .NS_RESIZE,
		.Resize_NWSE = .NWSE_RESIZE,
		.Resize_NESW = .NESW_RESIZE,
		.Crosshair   = .CROSSHAIR,
	}
	for c in Cursor do plat.sdl_cursors[c] = sdl.CreateSystemCursor(sys[c])

	plat.pinch = 1
	platform_sizes()
}

platform_show :: proc() {
	if plat.shown || plat.hidden do return
	plat.shown = true
	_ = sdl.ShowWindow(plat.window)
	if plat.maximize do fill_screen()
	_ = sdl.RaiseWindow(plat.window)
}

platform_sizes :: proc() {
	w, h: i32
	_ = sdl.GetWindowSize(plat.window, &w, &h)
	d := sdl.GetWindowPixelDensity(plat.window)
	if d <= 0 do d = 1

	fw, fh := f32(w), f32(h)
	if plat.window_size == {w, h} && r.host.swap_w > 0 {
		sw, sh := f32(r.host.swap_w) / d, f32(r.host.swap_h) / d
		if abs(sw - fw) >= 1 || abs(sh - fh) >= 1 do fw, fh = sw, sh
	}
	plat.window_size = {w, h}
	if fw != plat.w || fh != plat.h do plat.resized = true
	plat.w, plat.h = fw, fh

	if d != plat.density do plat.resized = true
	plat.density = d
}

now :: proc() -> f64 {
	return r.host_now() / 1000
}

// Takes in what happened since the last frame. With wait set it sleeps until something happens,
// or until timeout seconds pass.
platform_poll :: proc(wait: bool, timeout: f64) {
	plat.pressed, plat.released, plat.rpressed, plat.mpressed = false, false, false, false
	plat.nav = 0
	plat.wheel = {}
	plat.wheel_px = {}
	plat.wheel_step = false
	plat.pinch = 1
	plat.input = false
	plat.resized = false
	plat.moved = false
	plat.events = make([dynamic]Input_Event, ar.reset(&plat.frame_arena))

	e: sdl.Event
	if wait {
		if timeout < 0 {
			if sdl.WaitEvent(&e) do platform_event(&e)
		} else if sdl.WaitEventTimeout(&e, i32(clamp(timeout * 1000, 0, 1e6))) {
			platform_event(&e)
		}
	}

	for sdl.PollEvent(&e) do platform_event(&e)
	plat.mods = mods_of(sdl.GetModState())
	platform_sizes()
}

mods_of :: proc(m: sdl.Keymod) -> Mods {
	r: Mods
	if .LSHIFT in m || .RSHIFT in m do r += {.Shift}
	if .LCTRL in m || .RCTRL in m do r += {.Ctrl}
	if .LALT in m || .RALT in m do r += {.Alt}
	if .LGUI in m || .RGUI in m do r += {.Cmd}
	return r
}

platform_event :: proc(e: ^sdl.Event) {
	plat.input = true

	#partial switch e.type {
	case .QUIT, .WINDOW_CLOSE_REQUESTED:
		plat.quit = true

	case .USER:
		plat.notified = true

	case .KEY_DOWN:
		if e.key.key == sdl.K_SPACE do plat.space = true
		append(
			&plat.events,
			Input_Event{kind = .Key, key = e.key.key, mods = mods_of(e.key.mod), repeat = e.key.repeat},
		)

	case .KEY_UP:
		if e.key.key == sdl.K_SPACE do plat.space = false

	case .TEXT_INPUT:
		append(&plat.events, Input_Event{kind = .Text, text = strings.clone(string(e.text.text), frame_alloc())})
		plat.ime = ""
	case .TEXT_EDITING:
		plat.ime = swap_clone(&plat.ime_mem, string(e.edit.text))
	case .MOUSE_MOTION:
		plat.mouse = {e.motion.x, e.motion.y}
		plat.moved = true

	case .MOUSE_BUTTON_DOWN, .MOUSE_BUTTON_UP:
		plat.mouse = {e.button.x, e.button.y}
		switch e.button.button {
		case 1:
			plat.down = e.button.down
			if e.button.down {
				plat.pressed = true
				plat.clicks = int(e.button.clicks)
			} else {
				plat.released = true
			}

		case 2:
			plat.mdown = e.button.down
			if e.button.down do plat.mpressed = true
		case 3:
			if e.button.down do plat.rpressed = true
		case 4:
			if e.button.down do plat.nav = -1
		case 5:
			if e.button.down do plat.nav = 1
		}

	case .MOUSE_WHEEL:
		// SDL reports trackpad scrolls in tenths of a point; points move content under the fingers.
		plat.wheel += {e.wheel.x, e.wheel.y} * 10
		if !plat.wheel_raw do plat.wheel_px += {f64(e.wheel.x), f64(e.wheel.y)} * 10
		plat.wheel_mods = mods_of(sdl.GetModState())

		// Notches come as whole lines; trackpads send fractions.
		w := e.wheel.y != 0 ? e.wheel.y : e.wheel.x
		if w != 0 && w == f32(i64(w)) do plat.wheel_step = true
		plat.mouse = {e.wheel.mouse_x, e.wheel.mouse_y}

	case .PINCH_UPDATE:
		plat.pinch *= e.pinch.scale
	case .DROP_POSITION:
		plat.mouse = {e.drop.x, e.drop.y}
	case .DROP_FILE:
		if e.drop.data != nil do append(&plat.drops, strings.clone(string(e.drop.data)))
		plat.drop_at = {e.drop.x, e.drop.y}
	case .WINDOW_FOCUS_LOST:
		plat.down, plat.space, plat.mdown = false, false, false
	case .WINDOW_DISPLAY_CHANGED, .DISPLAY_CURRENT_MODE_CHANGED, .DISPLAY_ADDED, .DISPLAY_REMOVED:
		plat.display = true
	}
}

set_cursor :: proc(c: Cursor) {
	plat.cursor_want = c
}

// SDL's cursor goes through AppKit cursor rects, which this window doesn't honor, so the cursor is
// set on AppKit directly, and again whenever the mouse moves in case AppKit put back the arrow.
apply_cursor :: proc() {
	c := plat.cursor_want
	if c == plat.cursor && !plat.moved do return
	if c != plat.cursor && plat.sdl_cursors[c] != nil do _ = sdl.SetCursor(plat.sdl_cursors[c])
	plat.cursor = c
	if plat.cursors[c] != nil do intrinsics.objc_send(nil, plat.cursors[c], "set")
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

clipboard_set :: proc(s: string) {
	_ = sdl.SetClipboardText(strings.clone_to_cstring(s, context.temp_allocator))
}

clipboard_get :: proc(allocator := context.allocator) -> string {
	p := sdl.GetClipboardText()
	if p == nil do return ""

	s := strings.clone(string(cstring(p)), allocator)
	sdl.free(rawptr(p))
	return s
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

@(private = "file")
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

@(private = "file")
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

@(private = "file")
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

Rect :: struct {
	x, y, w, h: f32,
}

contains :: proc(a: Rect, p: [2]f32) -> bool {
	return p.x >= a.x && p.x < a.x + a.w && p.y >= a.y && p.y < a.y + a.h
}
