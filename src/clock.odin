package designobo

import "app:platform"

Clock :: struct {
	time:       f64,
	dt:         f64,
	wake_at:    f64,
	caret_time: f64,
	ticks:      u64,
	busy:       bool,
}

clock: Clock

clock_tick :: proc() {
	t := platform.now()
	clock.ticks += 1
	clock.dt = clamp(t - clock.time, 0, 0.1)
	clock.time = t
	clock.busy = false
}

wake_in :: proc(seconds: f64) {
	wake_time := clock.time + seconds
	if clock.wake_at == 0 || wake_time < clock.wake_at {
		clock.wake_at = wake_time
	}
}
