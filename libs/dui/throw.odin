package dui

import "core:math"

THROW_TAG :: 0x7a20
THROW_VELOCITY_WINDOW :: 0.1
// How far a throw carries per unit of release velocity, and how fast it settles.
THROW_PROJECT :: 0.25
THROW_TAU :: 0.08

Throw :: struct {
	snaps:    []f32,
	vertical: bool,
	paging:   bool,
}

@(private)
Throw_State :: struct {
	held:    bool,
	grab:    f32,
	from:    f32,
	start:   int,
	samples: [8]Touch_Sample,
	count:   int,
	gliding: bool,
	target:  f32,
	glide_t: f64,
}

// A draggable that can be thrown: while pressed, value follows the pointer along one axis; on
// release it glides on with the release velocity to a snap point, clamped to the first and last
// (with paging, at most one snap from where it was caught). A press while it glides catches it where
// it is. Returns true while it moves.
throwable :: proc(ui: ^UI, id: Id, value: ^f32, options: Throw) -> bool {
	if len(options.snaps) == 0 do return false

	throw, _ := get_state(ui, sub_id(id, THROW_TAG), Throw_State)

	axis := 0
	if options.vertical do axis = 1

	low := options.snaps[0]
	high := options.snaps[len(options.snaps) - 1]

	held := ui.active == id && ui.pointer.down[.Left]
	pointer: f32
	if held || throw.held do pointer = pointer_pos(ui)[axis]
	if held && !throw.held {
		throw.held = true
		throw.gliding = false
		throw.grab = pointer
		throw.from = value^
		throw.start = nearest_snap(options.snaps, value^)
		throw.count = 0
	}

	if throw.held {
		value^ = clamp(throw.from + pointer - throw.grab, low, high)

		sample_idx := throw.count % len(throw.samples)
		throw.samples[sample_idx] = {pointer_pos(ui), ui.time}
		throw.count += 1
	}

	if throw.held && !held {
		throw.held = false
		velocity := throw_velocity(throw, axis)
		pick := nearest_snap(options.snaps, value^ + velocity * THROW_PROJECT)
		if options.paging {
			pick = clamp(pick, throw.start - 1, throw.start + 1)
		}

		throw.target = options.snaps[pick]
		throw.gliding = true
		throw.glide_t = ui.time
	}

	if throw.gliding {
		delta_time := ui.time - throw.glide_t
		throw.glide_t = ui.time

		if motion_speed(ui) <= 0 {
			value^ = throw.target
		} else {
			value^ += (throw.target - value^) * (1 - f32(math.exp(-delta_time / THROW_TAU)))
		}

		if abs(throw.target - value^) < 0.5 {
			value^ = throw.target
			throw.gliding = false
		} else {
			wake(ui, ui.time + 1.0 / 120)
		}
		ui.dirty = true
	}

	invariant(!throw.held || !throw.gliding, "dui: throwable is held and gliding at once")
	return throw.held || throw.gliding
}

@(private)
nearest_snap :: proc(snaps: []f32, at: f32) -> int {
	best := 0
	for snap, snap_idx in snaps {
		if abs(snap - at) < abs(snaps[best] - at) {
			best = snap_idx
		}
	}

	return best
}

@(private)
throw_velocity :: proc(throw: ^Throw_State, axis: int) -> f32 {
	if throw.count < 2 do return 0

	sample_count := len(throw.samples)
	newest_idx := (throw.count - 1) % sample_count
	newest := throw.samples[newest_idx]
	oldest := newest
	for back in 1 ..< min(throw.count, sample_count) {
		sample_idx := (throw.count - 1 - back) % sample_count
		sample := throw.samples[sample_idx]
		if newest.t - sample.t > THROW_VELOCITY_WINDOW do break

		oldest = sample
	}

	elapsed := f32(newest.t - oldest.t)
	if elapsed <= 0 do return 0

	return (newest.pos[axis] - oldest.pos[axis]) / elapsed
}
