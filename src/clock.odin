package designobo

import "libs:dui"

Clock :: struct {
	time:       f64,
	dt:         f64,
	caret_time: f64,
	ticks:      u64,
	// Something wants another frame soon (dui.next_frame).
	busy:       bool,
}

clock: Clock

clock_tick :: proc() {
	t := dui_host.ctx.time
	clock.ticks += 1
	clock.dt = clamp(t - clock.time, 0, 0.1)
	clock.time = t
	clock.busy = false
}

wake_in :: proc(seconds: f64) {
	dui.wake(dui_host.ctx, clock.time + seconds)
}
