package platform

import sdl "../../vendor/doui/vendor/sdl3"
import "../arena"
import "../render"
import "base:runtime"
import "core:log"
import "core:mem/virtual"
import "core:os"
import "core:strings"

// The window and the real keyboard, mouse and trackpad, through SDL3. Input is gathered once a
// tick into a still picture plus an ordered queue of key and text events.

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
	text:   string, // for Text, in the tick arena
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
}

Platform :: struct {
	window:           ^sdl.Window,
	shown:            bool,
	quit:             bool,
	w, h:             f32, // window size in points
	density:          f32, // pixels per point
	mouse:            [2]f32,
	down:             bool,
	pressed:          bool,
	released:         bool,
	clicks:           int,
	right_pressed:    bool,
	middle_down:      bool, // middle button
	middle_pressed:   bool,
	nav_button:       int, // the mouse's back (-1) or forward (1) button
	wheel:            [2]f32, // points
	wheel_px:         [2]f64,
	wheel_raw:        bool,
	wheel_mods:       Mods,
	wheel_step:       bool, // the wheel came in a mouse's notches, not a trackpad's smooth deltas
	pinch:            f32, // scale factor this tick, 1 for none
	display_changed:  bool,
	prefs_changed:    bool,
	mods:             Mods,
	space:            bool, // held
	events:           [dynamic]Input_Event,
	ime:              string,
	ime_mem:          Swap,
	cursors:          [Cursor]rawptr,
	sdl_cursors:      [Cursor]^sdl.Cursor,
	cursor:           Cursor,
	cursor_want:      Cursor,
	moved:            bool,
	got_input:        bool,
	notified:         bool,
	hidden:           bool,
	resized:          bool,
	window_size:      [2]i32,
	maximize:         bool,
	traffic_lights_x: f32, // where the window's traffic lights end, from its left edge
	drag:             [4]Rect, // empty title bar areas: they move the window
	no_drag:          [16]Rect, // controls inside them, which take clicks instead
	tick_arena:       virtual.Arena,
	drops:            [dynamic]string,
	drop_at:          [2]f32,
}

state: Platform

MIN_WINDOW_W :: 900
MIN_WINDOW_H :: 560
MAX_WAIT_MS :: 1e6
WHEEL_UNITS_PER_POINT :: 10

tick_alloc :: proc() -> runtime.Allocator {
	return virtual.arena_allocator(&state.tick_arena)
}

die :: proc(what: string) -> ! {
	log.errorf("%s failed: %s", what, sdl.GetError())
	os.exit(1)
}

platform_init :: proc(w, h: i32, hidden: bool, maximize := false) {
	_ = sdl.SetHint(sdl.HINT_MAC_SCROLL_MOMENTUM, "1")
	_ = sdl.SetHint(sdl.HINT_MOUSE_FOCUS_CLICKTHROUGH, "1")
	if !sdl.Init({.VIDEO}) {
		die("SDL_Init")
	}
	_ = virtual.arena_init_growing(&state.tick_arena)

	state.hidden = hidden
	w, h := w, h

	// Created at the screen's usable size, so the first frame is already drawn for it.
	screen: sdl.Rect
	if maximize {
		primary_display := sdl.GetPrimaryDisplay()
		if sdl.GetDisplayUsableBounds(primary_display, &screen) {
			w = screen.w
			h = screen.h
		}
	}

	state.window = sdl.CreateWindow("Designobo", w, h, {.RESIZABLE, .HIGH_PIXEL_DENSITY, .HIDDEN})
	if state.window == nil {
		die("SDL_CreateWindow")
	}

	_ = sdl.SetWindowMinimumSize(state.window, MIN_WINDOW_W, MIN_WINDOW_H)
	state.maximize = maximize
	window_chrome()
	wheel_monitor()
	_ = sdl.StartTextInput(state.window)

	state.cursors = native_cursors()
	system_cursors := [Cursor]sdl.SystemCursor {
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
	}
	for cursor in Cursor {
		state.sdl_cursors[cursor] = sdl.CreateSystemCursor(system_cursors[cursor])
	}

	state.pinch = 1
	platform_sizes()
}

platform_show :: proc() {
	if state.shown || state.hidden {
		return
	}

	state.shown = true
	_ = sdl.ShowWindow(state.window)
	if state.maximize {
		fill_screen()
	}
	_ = sdl.RaiseWindow(state.window)
}

platform_sizes :: proc() {
	window_w, window_h: i32
	_ = sdl.GetWindowSize(state.window, &window_w, &window_h)
	density := sdl.GetWindowPixelDensity(state.window)
	if density <= 0 {
		density = 1
	}

	width := f32(window_w)
	height := f32(window_h)
	if state.window_size == {window_w, window_h} && render.host.swap_w > 0 {
		swap_width := f32(render.host.swap_w) / density
		swap_height := f32(render.host.swap_h) / density
		if abs(swap_width - width) >= 1 || abs(swap_height - height) >= 1 {
			width = swap_width
			height = swap_height
		}
	}

	state.window_size = {window_w, window_h}
	if width != state.w || height != state.h {
		state.resized = true
	}
	state.w = width
	state.h = height

	if density != state.density {
		state.resized = true
	}
	state.density = density
}

now :: proc() -> f64 {
	return render.host_now() / 1000
}

// Takes in what happened since the last tick. With wait set it sleeps until something happens,
// or until timeout seconds pass.
platform_poll :: proc(wait: bool, timeout: f64) {
	state.pressed = false
	state.released = false
	state.right_pressed = false
	state.middle_pressed = false
	state.nav_button = 0
	state.wheel = {}
	state.wheel_px = {}
	state.wheel_step = false
	state.pinch = 1
	state.got_input = false
	state.resized = false
	state.moved = false
	state.events = make([dynamic]Input_Event, arena.reset(&state.tick_arena))

	event: sdl.Event
	if wait {
		if timeout < 0 {
			if sdl.WaitEvent(&event) {
				platform_event(&event)
			}
		} else {
			timeout_ms := i32(clamp(timeout * 1000, 0, MAX_WAIT_MS))
			if sdl.WaitEventTimeout(&event, timeout_ms) {
				platform_event(&event)
			}
		}
	}

	for sdl.PollEvent(&event) {
		platform_event(&event)
	}
	native_cursor := state.cursors[state.cursor]
	if native_cursor != nil && sdl.GetMouseFocus() == state.window && cursor_slipped(native_cursor) {
		native_cursor_set(native_cursor)
	}

	state.mods = mods_of(sdl.GetModState())
	platform_sizes()
}

mods_of :: proc(keymod: sdl.Keymod) -> Mods {
	mods: Mods
	if .LSHIFT in keymod || .RSHIFT in keymod {
		mods += {.Shift}
	}
	if .LALT in keymod || .RALT in keymod {
		mods += {.Alt}
	}

	ctrl := .LCTRL in keymod || .RCTRL in keymod
	gui := .LGUI in keymod || .RGUI in keymod
	when ODIN_OS != .Darwin {
		ctrl, gui = gui, ctrl
	}

	if ctrl {
		mods += {.Ctrl}
	}
	if gui {
		mods += {.Cmd}
	}

	return mods
}

platform_event :: proc(event: ^sdl.Event) {
	state.got_input = true

	#partial switch event.type {
	case .QUIT, .WINDOW_CLOSE_REQUESTED:
		state.quit = true

	case .USER:
		state.notified = true

	case .KEY_DOWN:
		if event.key.key == sdl.K_SPACE {
			state.space = true
		}

		key_event := Input_Event {
			kind   = .Key,
			key    = event.key.key,
			mods   = mods_of(event.key.mod),
			repeat = event.key.repeat,
		}
		append(&state.events, key_event)

	case .KEY_UP:
		if event.key.key == sdl.K_SPACE {
			state.space = false
		}

	case .TEXT_INPUT:
		text := strings.clone(string(event.text.text), tick_alloc())
		text_event := Input_Event {
			kind = .Text,
			text = text,
		}
		append(&state.events, text_event)
		state.ime = ""
	case .TEXT_EDITING:
		state.ime = swap_clone(&state.ime_mem, string(event.edit.text))
	case .MOUSE_MOTION:
		state.mouse = {event.motion.x, event.motion.y}
		state.moved = true

	case .MOUSE_BUTTON_DOWN, .MOUSE_BUTTON_UP:
		state.mouse = {event.button.x, event.button.y}
		switch event.button.button {
		case 1:
			state.down = event.button.down
			if event.button.down {
				state.pressed = true
				state.clicks = int(event.button.clicks)
			} else {
				state.released = true
			}

		case 2:
			state.middle_down = event.button.down
			if event.button.down {
				state.middle_pressed = true
			}
		case 3:
			if event.button.down {
				state.right_pressed = true
			}
		case 4:
			if event.button.down {
				state.nav_button = -1
			}
		case 5:
			if event.button.down {
				state.nav_button = 1
			}
		}

	case .MOUSE_WHEEL:
		// SDL reports trackpad scrolls in tenths of a point; points move content under the fingers.
		state.wheel += {event.wheel.x, event.wheel.y} * WHEEL_UNITS_PER_POINT
		if !state.wheel_raw {
			state.wheel_px += {f64(event.wheel.x), f64(event.wheel.y)} * WHEEL_UNITS_PER_POINT
		}
		state.wheel_mods = mods_of(sdl.GetModState())

		// Notches come as whole lines; trackpads send fractions.
		wheel_amount := event.wheel.x
		if event.wheel.y != 0 {
			wheel_amount = event.wheel.y
		}
		if wheel_amount != 0 && wheel_amount == f32(i64(wheel_amount)) {
			state.wheel_step = true
		}
		state.mouse = {event.wheel.mouse_x, event.wheel.mouse_y}

	case .PINCH_UPDATE:
		state.pinch *= event.pinch.scale
	case .DROP_POSITION:
		state.mouse = {event.drop.x, event.drop.y}
	case .DROP_FILE:
		if event.drop.data != nil {
			dropped_path := strings.clone(string(event.drop.data))
			append(&state.drops, dropped_path)
		}
		state.drop_at = {event.drop.x, event.drop.y}
	case .WINDOW_FOCUS_GAINED, .SYSTEM_THEME_CHANGED:
		state.prefs_changed = true
	case .WINDOW_FOCUS_LOST:
		state.down = false
		state.space = false
		state.middle_down = false
	case .WINDOW_DISPLAY_CHANGED, .DISPLAY_CURRENT_MODE_CHANGED, .DISPLAY_ADDED, .DISPLAY_REMOVED:
		state.display_changed = true
	}
}

// On macOS the cursor is set on AppKit directly, never through SDL: SDL has no hand cursors, and its
// AppKit cursor rects, which window_chrome turns off, put the arrow back on every mouse move. It is
// set again whenever the mouse moves, and after any event AppKit changed it in (platform_poll).
apply_cursor :: proc() {
	wanted := state.cursor_want
	if wanted == state.cursor && !state.moved {
		return
	}

	native_cursor := state.cursors[wanted]
	sdl_cursor := state.sdl_cursors[wanted]
	if native_cursor != nil {
		native_cursor_set(native_cursor)
	} else if wanted != state.cursor && sdl_cursor != nil {
		_ = sdl.SetCursor(sdl_cursor)
	}
	state.cursor = wanted
}

clipboard_set :: proc(text: string) {
	_ = sdl.SetClipboardText(strings.clone_to_cstring(text, context.temp_allocator))
}

clipboard_get :: proc(allocator := context.allocator) -> string {
	clipboard_text := sdl.GetClipboardText()
	if clipboard_text == nil {
		return ""
	}

	text := strings.clone(string(cstring(clipboard_text)), allocator)
	sdl.free(rawptr(clipboard_text))

	return text
}

Rect :: render.Rect

contains :: render.rect_contains
