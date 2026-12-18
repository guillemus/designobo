#+build !js
package dui

import sdl "libs/sdl3"

Unit_Kind :: distinct u8

Unit_Flag :: enum u8 {
	Raster,
	Reserved,
	Own_Time,
}

Unit_Info :: struct {
	name:  string,
	flags: bit_set[Unit_Flag],
}

MAX_UNIT_KINDS :: 32

UNIT_GLYPH :: Unit_Kind(0)
UNIT_SVG :: Unit_Kind(1)
UNIT_COLOR :: Unit_Kind(2)
UNIT_IMAGE :: Unit_Kind(3)
UNIT_UPLOAD :: Unit_Kind(4)
UNIT_STAGE :: Unit_Kind(5)

unit_kinds := [MAX_UNIT_KINDS]Unit_Info {
	0 = {"glyph", {.Raster}},
	1 = {"svg", {.Raster}},
	2 = {"color", {.Raster}},
	3 = {"image", {}},
	4 = {"upload", {.Reserved}},
	5 = {"stage", {.Reserved}},
}
unit_kind_count := 6

sched_kind :: proc(name: string, flags: bit_set[Unit_Flag] = {}) -> Unit_Kind {
	assert(unit_kind_count < MAX_UNIT_KINDS, "too many scheduler unit kinds")
	kind := Unit_Kind(unit_kind_count)
	unit_kinds[kind] = {name, flags}
	unit_kind_count += 1
	return kind
}

SCHED_HISTORY :: 8
SCHED_DEFAULT_HZ :: 60
SCHED_TAIL_MS :: 0.6
SCHED_PAD_MS :: 0.2
SCHED_BUSY_PAD_MS :: 0.5
SCHED_NESTED_MS :: 0.5
SCHED_RATE_SAFETY :: 1.25
SCHED_FLOOR :: 0.125

Unit_Rate :: struct {
	ms_per_weight: f64,
	tail:          f64,
	seen:          int,
}

Open_Unit :: struct {
	kind:       Unit_Kind,
	started_at: f64,
	nested:     f64,
}

Scheduler :: struct {
	on:             bool,
	period:         f64,
	margin:         f64,
	start:          f64,
	waited:         f64,
	// GPU time of every command buffer finished so far, where the backend tells (Metal).
	gpu_ms:         f64,
	spent:          f64,
	history:        [SCHED_HISTORY]f64,
	at:             int,
	fixed:          f64,
	busy:           bool,
	ran:            bool,
	refused:        bool,
	forced:         bool,
	force_granted:  bool,
	stalled:        bool,
	nested_refused: bool,
	starved:        bool,
	extra:          f64,
	reserve:        f64,
	rates:          [MAX_UNIT_KINDS]Unit_Rate,
	stack:          [8]Open_Unit,
	depth:          int,
	nested:         f64,
	raster:         f64,
	upload_ratio:   f64,
	spent_by:       [MAX_UNIT_KINDS]f64,
	last_spent:     f64,
	last_busy:      bool,
	staging:        ^[dynamic]u8,
	trace:          proc(kind: Unit_Kind, ms: f64, weight: int),
	queued_ms:      proc() -> f64,
}

@(private)
real_ms :: proc() -> f64 {
	return f64(sdl.GetTicksNS()) / 1e6
}

sched_set_rate :: proc(sched: ^Scheduler, hz: f64) {
	rate_hz: f64 = SCHED_DEFAULT_HZ
	if hz > 1 do rate_hz = hz

	sched.period = 1000 / rate_hz
	sched.margin = max(0.8, sched.period * 0.1)
}

sched_begin :: proc(sched: ^Scheduler, busy: bool, start := -1.0) {
	if sched.period == 0 do sched_set_rate(sched, 0)

	sched.on = true
	if start >= 0 {
		sched.start = start
	} else {
		sched.start = real_ms()
	}

	sched.waited = 0
	sched.spent = 0
	sched.raster = 0
	sched.busy = busy
	sched.ran = false
	sched.refused = false
	sched.forced = false
	sched.force_granted = false
	sched.starved = sched.nested_refused
	sched.nested_refused = false
	sched.extra = 0
	sched.reserve = 0
	sched.spent_by = {}

	slowest: f64
	for history_ms in sched.history {
		slowest = max(slowest, history_ms)
	}

	pad := SCHED_PAD_MS
	if busy do pad = SCHED_BUSY_PAD_MS

	sched.fixed = slowest * 1.1 + pad
}

sched_end :: proc(sched: ^Scheduler) -> (refused: bool) {
	if !sched.on do return false

	invariant(sched.depth == 0, "dui: scheduler ended with open units")
	sched.on = false
	work := real_ms() - sched.start - sched.waited
	sched.history[sched.at] = clamp(work - sched.spent, 0, sched.period)
	sched.at = (sched.at + 1) % SCHED_HISTORY
	sched.last_spent = sched.spent
	sched.last_busy = sched.busy
	sched.stalled = sched.refused && !sched.ran

	return sched.refused
}

sched_budget :: proc(sched: ^Scheduler) -> f64 {
	return sched.period - sched.margin - sched.fixed
}

sched_left :: proc(sched: ^Scheduler) -> f64 {
	now := real_ms()

	open_ms: f64 = 0
	if sched.depth > 0 {
		open_ms = now - sched.stack[0].started_at
	}

	now_fixed := now - sched.start - sched.waited - sched.spent - open_ms
	fixed_ms := max(sched.fixed, now_fixed + SCHED_TAIL_MS)
	upload_ms := sched.upload_ratio * sched.raster

	stage_ms: f64 = 0
	if sched.staging != nil {
		stage_ms = sched_stage_ms(sched, len(sched.staging^))
	}

	queued_ms: f64 = 0
	if sched.queued_ms != nil {
		queued_ms = sched.queued_ms()
	}

	return(
		sched.period -
		sched.margin -
		fixed_ms -
		sched.spent -
		open_ms -
		sched.reserve -
		upload_ms -
		stage_ms -
		queued_ms \
	)
}

// However long the frame's own work takes, a frame that isn't busy gets a slice for units, so
// text, images and rasters keep arriving on a loaded machine.
sched_floor_left :: proc(sched: ^Scheduler) -> f64 {
	if sched.busy do return 0

	open_ms: f64 = 0
	if sched.depth > 0 {
		open_ms = real_ms() - sched.stack[0].started_at
	}
	return sched.period * SCHED_FLOOR - sched.spent - open_ms
}

sched_stage_ms :: proc(sched: ^Scheduler, bytes: int) -> f64 {
	if bytes > 0 {
		return sched_estimate(sched, UNIT_STAGE, bytes >> 16)
	}

	return 0
}

sched_estimate :: proc(sched: ^Scheduler, kind: Unit_Kind, weight: int) -> f64 {
	rate := sched.rates[kind]

	upload_factor: f64 = 1
	if .Raster in unit_kinds[kind].flags {
		upload_factor = 1 + sched.upload_ratio
	}

	if rate.seen == 0 do return 0.05 * upload_factor

	return(
		(rate.ms_per_weight * SCHED_RATE_SAFETY * f64(max(weight, 1)) + rate.tail) *
		upload_factor \
	)
}

sched_room :: proc(sched: ^Scheduler, kind: Unit_Kind, weight := 1) -> bool {
	return sched_room_ms(sched, kind, sched_estimate(sched, kind, weight))
}

sched_room_ms :: proc(sched: ^Scheduler, kind: Unit_Kind, estimate_ms: f64) -> bool {
	if !sched.on || sched_left(sched) >= estimate_ms {
		return true
	}
	if sched_floor_left(sched) >= estimate_ms do return true

	can_force := !sched.busy && !sched.forced
	first_or_nested := !sched.ran || sched.depth > 0
	stuck_or_too_big := sched.stalled || estimate_ms > sched_budget(sched)
	if can_force && first_or_nested && stuck_or_too_big {
		// Spent by the unit that runs on it: asking without running one leaves it for the next.
		sched.force_granted = true
		return true
	}

	nested_and_starved := !sched.busy && sched.depth > 0 && sched.starved
	fits_extra := sched.extra + estimate_ms <= SCHED_NESTED_MS
	if nested_and_starved && fits_extra {
		sched.extra += estimate_ms
		return true
	}

	sched.refused = true
	if sched.depth > 0 do sched.nested_refused = true

	return false
}

sched_unit_begin :: proc(sched: ^Scheduler, kind: Unit_Kind) {
	if sched.force_granted && .Reserved not_in unit_kinds[kind].flags {
		sched.forced = true
		sched.force_granted = false
	}
	if sched.depth < len(sched.stack) {
		sched.stack[sched.depth] = {kind, real_ms(), sched.nested}
	}

	sched.depth += 1
}

sched_unit_end :: proc(sched: ^Scheduler, weight := 1) {
	if sched.depth == 0 do return

	sched.depth -= 1
	if sched.depth >= len(sched.stack) do return

	unit := sched.stack[sched.depth]
	invariant(sched.nested >= unit.nested, "dui: scheduler nested time is below its unit start")
	ms := real_ms() - unit.started_at
	own_ms := max(ms - (sched.nested - unit.nested), 0)
	flags := unit_kinds[unit.kind].flags
	if .Raster in flags do sched.raster += own_ms

	if sched.depth > 0 {
		sched.nested += own_ms
	} else {
		sched.spent += ms
		if .Reserved not_in flags do sched.ran = true

		if unit.kind == UNIT_UPLOAD {
			if sched.raster > 0.05 {
				upload_per_raster := min(ms / sched.raster, 2)
				sched.upload_ratio = 0.9 * sched.upload_ratio + 0.1 * upload_per_raster
			}
			sched.raster = 0
		}
	}

	noted_ms := ms
	if .Own_Time in flags do noted_ms = own_ms

	sched_note(sched, unit.kind, noted_ms, weight)
}

sched_note :: proc(sched: ^Scheduler, kind: Unit_Kind, ms: f64, weight := 1) {
	sched.spent_by[kind] += ms

	rate := &sched.rates[kind]
	weight_f := f64(max(weight, 1))
	if rate.seen > 0 {
		expected_ms := rate.ms_per_weight * weight_f * SCHED_RATE_SAFETY
		rate.tail = 0.9 * rate.tail + 0.1 * max(ms - expected_ms, 0)
	}

	if rate.seen == 0 {
		rate.ms_per_weight = ms / weight_f
	} else {
		rate.ms_per_weight = rate.ms_per_weight * 0.85 + ms / weight_f * 0.15
	}

	rate.seen += 1

	if sched.trace != nil {
		sched.trace(kind, ms, weight)
	}
}

sched_mark :: proc(sched: ^Scheduler) -> [2]f64 {
	return {real_ms(), sched.nested}
}

sched_own_ms :: proc(sched: ^Scheduler, mark: [2]f64) -> f32 {
	elapsed_ms := real_ms() - mark[0]
	nested_ms := sched.nested - mark[1]
	return f32(max(elapsed_ms - nested_ms, 0))
}
