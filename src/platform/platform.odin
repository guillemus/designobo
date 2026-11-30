package platform

import "app:arena"
import "app:render"
import "base:runtime"
import "core:log"
import "core:mem/virtual"
import "core:os"
import sdl "libs:dui/libs/sdl3"

// The mouse, gathered from the window's events (platform_event) into a still picture a frame
// long. Keys, text, the wheel and gestures go to dui.

Mods :: bit_set[enum u8 {
	Shift,
	Ctrl,
	Alt,
	Cmd,
}]

Platform :: struct {
	w, h:           f32, // window size in points
	density:        f32, // pixels per point
	mouse:          [2]f32,
	down:           bool,
	pressed:        bool,
	released:       bool,
	clicks:         int,
	right_pressed:  bool,
	middle_pressed: bool,
	nav_button:     int, // the mouse's back (-1) or forward (1) button
	mods:           Mods,
	moved:          bool,
	resized:        bool,
	got_input:      bool,
	notified:       bool,
	tick_arena:     virtual.Arena,
}

state: Platform

platform_init :: proc() {
	_ = virtual.arena_init_growing(&state.tick_arena)
}

tick_alloc :: proc() -> runtime.Allocator {
	return virtual.arena_allocator(&state.tick_arena)
}

die :: proc(what: string) -> ! {
	log.errorf("%s failed: %s", what, sdl.GetError())
	os.exit(1)
}

now :: proc() -> f64 {
	return render.host_now() / 1000
}

// The app's window, for SDL calls that want one.
window :: proc() -> ^sdl.Window {
	count: i32
	windows := sdl.GetWindows(&count)
	defer sdl.free(windows)

	if count <= 0 do return nil

	return windows[0]
}

// Each frame starts with the window's size, dui's modifiers and nothing pressed yet.
frame_begin :: proc(size: [2]f32, density: f32, mods: u8) {
	size_changed := state.w != size.x || state.h != size.y
	state.resized = state.w != 0 && size_changed
	state.w = size.x
	state.h = size.y
	state.density = density
	state.mods = transmute(Mods)mods
	_ = arena.reset(&state.tick_arena)
}

frame_end :: proc() {
	state.pressed = false
	state.released = false
	state.right_pressed = false
	state.middle_pressed = false
	state.nav_button = 0
	state.got_input = false
	state.moved = false
}

mods_of :: proc(keymod: sdl.Keymod) -> Mods {
	mods: Mods
	if .LSHIFT in keymod || .RSHIFT in keymod {
		mods += {.Shift}
	}
	if .LALT in keymod || .RALT in keymod {
		mods += {.Alt}
	}

	if .LCTRL in keymod || .RCTRL in keymod {
		mods += {.Ctrl}
	}
	if .LGUI in keymod || .RGUI in keymod {
		mods += {.Cmd}
	}

	return mods
}

platform_event :: proc(event: ^sdl.Event) {
	state.got_input = true

	#partial switch event.type {
	case .USER:
		state.notified = true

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
			if event.button.down do state.middle_pressed = true
		case 3:
			if event.button.down do state.right_pressed = true
		case 4:
			if event.button.down do state.nav_button = -1
		case 5:
			if event.button.down do state.nav_button = 1
		}

	case .MOUSE_WHEEL:
		state.mouse = {event.wheel.mouse_x, event.wheel.mouse_y}

	case .DROP_POSITION:
		state.mouse = {event.drop.x, event.drop.y}
	case .WINDOW_FOCUS_LOST:
		state.down = false
	}
}

Rect :: render.Rect

contains :: render.rect_contains
