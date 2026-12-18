package dui

import "core:math"

TOUCH_SLOP :: 10
TOUCH_PRESS_DELAY :: 0.15
TOUCH_VELOCITY_WINDOW :: 0.1
TOUCH_FLING_TAU :: 0.15
TOUCH_FLING_STOP :: 20
TOUCH_FLING_TICK :: 1.0 / 120

Touch_Phase :: enum u8 {
	Down,
	Move,
	Up,
	Cancel,
}

@(private)
Touch_Sample :: struct {
	pos: Vec2,
	t:   f64,
}

// One finger on a touch screen: a pan past TOUCH_SLOP scrolls and never presses, a still finger
// presses after TOUCH_PRESS_DELAY, a quick tap clicks, and a lifted pan flings.
Touch_State :: struct {
	down:    bool,
	start:   Vec2,
	last:    Vec2,
	since:   f64,
	panning: bool,
	pressed: bool,
	caught:  bool,
	tap:     bool,
	pan:     Vec2,
	samples: [16]Touch_Sample,
	count:   int,
	fling:   Vec2,
	fling_t: f64,
	lifted:  bool,
	leave:   bool,
}

// time is the event's own clock in seconds, used only to measure the fling velocity.
input_touch :: proc(ui: ^UI, phase: Touch_Phase, pos: Vec2, time: f64) {
	touch := &ui.touch
	switch phase {
	case .Down:
		touch.caught = touch.fling != {}
		touch.fling = {}
		touch.down = true
		touch.start = pos
		touch.last = pos
		touch.since = ui.time
		touch.panning = false
		touch.pressed = false
		touch.count = 0
		touch_sample(touch, pos, time)
		input_pointer_move(ui, pos)

	case .Move:
		if !touch.down do return

		if !touch.panning && vlen(pos - touch.start) > TOUCH_SLOP {
			touch.panning = true
			touch.pan += pos - touch.start
			touch.last = pos
			if touch.pressed {
				input_pointer_cancel(ui)
				touch.pressed = false
			}
		} else if touch.panning {
			touch.pan += pos - touch.last
			touch.last = pos
		}

		touch_sample(touch, pos, time)

	case .Up, .Cancel:
		if !touch.down do return

		touch.down = false
		touch.lifted = true
		touch_sample(touch, pos, time)

		if phase == .Cancel {
			if touch.pressed do input_pointer_cancel(ui)
		} else if touch.panning {
			touch.fling = touch_velocity(touch)
			touch.fling_t = 0
		} else if touch.pressed {
			input_pointer_button(ui, .Left, false, touch.start)
		} else if !touch.caught {
			touch.tap = true
		}

		touch.pressed = false
		touch.panning = false
	}
}

@(private)
touch_sample :: proc(touch: ^Touch_State, pos: Vec2, time: f64) {
	sample_idx := touch.count % len(touch.samples)
	touch.samples[sample_idx] = {pos, time}
	touch.count += 1
}

@(private)
touch_velocity :: proc(touch: ^Touch_State) -> Vec2 {
	if touch.count < 2 do return {}

	newest_idx := (touch.count - 1) % len(touch.samples)
	newest := touch.samples[newest_idx]
	oldest := newest
	for back in 1 ..< min(touch.count, len(touch.samples)) {
		sample_idx := (touch.count - 1 - back) % len(touch.samples)
		sample := touch.samples[sample_idx]
		if newest.t - sample.t > TOUCH_VELOCITY_WINDOW do break

		oldest = sample
	}

	elapsed := f32(newest.t - oldest.t)
	if elapsed <= 0 do return {}

	return (newest.pos - oldest.pos) / elapsed
}

@(private)
touch_frame :: proc(ui: ^UI) {
	touch := &ui.touch
	invariant(!touch.pressed || touch.down, "dui: touch pressed without touching")
	invariant(!touch.panning || touch.down, "dui: touch panning without touching")
	invariant(!touch.down || touch.count > 0, "dui: touch is down with no samples")
	if touch.leave {
		touch.leave = false
		ui.pointer.inside = false
	}

	if touch.tap {
		touch.tap = false
		input_pointer_button(ui, .Left, true, touch.start)
		input_pointer_button(ui, .Left, false, touch.start)
	}

	if touch.down && !touch.panning && !touch.pressed && !touch.caught {
		press_at := touch.since + TOUCH_PRESS_DELAY
		if ui.time >= press_at {
			input_pointer_button(ui, .Left, true, touch.start)
			touch.pressed = true
		} else {
			wake(ui, press_at)
		}
	}

	if touch.pan != {} {
		input_wheel(ui, touch.pan, touch.start)
		touch.pan = {}
	}

	// Steps shorter than a tick accumulate, so reruns within one frame neither end nor stall it.
	if touch.fling != {} {
		if touch.fling_t == 0 do touch.fling_t = ui.time

		elapsed := ui.time - touch.fling_t
		if ui.time >= touch.fling_t + TOUCH_FLING_TICK {
			step := min(elapsed, 0.05)
			input_wheel(ui, touch.fling * f32(step), touch.start)
			touch.fling *= f32(math.exp(-step / TOUCH_FLING_TAU))
			if vlen(touch.fling) < TOUCH_FLING_STOP {
				touch.fling = {}
			}
			touch.fling_t = ui.time
		}

		if touch.fling != {} {
			wake(ui, touch.fling_t + TOUCH_FLING_TICK)
		}
	}

	// A finger leaves no hover behind once its tap or fling is done.
	if touch.lifted && !touch.down && touch.fling == {} {
		touch.lifted = false
		touch.leave = true
		ui.dirty = true
	}
}
