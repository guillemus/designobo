package designobo

import "libs:dui"

Clock :: struct {
	time:       f64,
	dt:         f64,
	caret_time: f64,
	ticks:      u64,
	// Something wants another frame soon (dui.next_frame).
	busy:       bool,
	// The same for an animation, which only waits for time to pass: a script's virtual clock skips it.
	animating:  bool,
}

clock: Clock

clock_tick :: proc() {
	t := dui_host.ui.time
	clock.ticks += 1
	clock.dt = clamp(t - clock.time, 0, 0.1)
	clock.time = t
	clock.busy = false
	clock.animating = false
}

wake_in :: proc(seconds: f64) {
	dui.wake(dui_host.ui, clock.time + seconds)
}
