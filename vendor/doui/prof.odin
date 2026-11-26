package doui

import "core:time"

Zone :: enum u8 {
	App,
	Layout,
	After_Layout,
	Paint,
	Cull_Check,
	A11y,
	Hash,
	Shape,
	Render,
	Render_Text,
	Present,
	A11y_Update,
}

Counter :: enum u8 {
	Builds,
	Shape_Misses,
	Shaped_Bytes,
	Text_Misses,
	Uncull,
}

Profile :: struct {
	enabled:  bool,
	zone_ns:  [Zone]i64,
	counters: [Counter]int,
}

profile: Profile

@(deferred_in_out = zone_end)
zone :: proc(which: Zone) -> time.Tick {
	if !profile.enabled {
		return {}
	}
	return time.tick_now()
}

zone_end :: proc(which: Zone, start: time.Tick) {
	if !profile.enabled do return

	profile.zone_ns[which] += i64(time.tick_since(start))
}

count :: proc(which: Counter, amount := 1) {
	profile.counters[which] += amount
}
