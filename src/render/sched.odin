package renderer

Unit_Kind :: enum u8 {
	Install,
	View,
	Full,
	Picture,
	Glyph,
	Svg,
	Color,
	Image,
	Strip,
	Card,
	Upload,
	Live,
	Stage,
	Sweep,
	Pics,
}

UNIT_NAMES := [Unit_Kind]string {
	.Install = "install",
	.View    = "view",
	.Full    = "full",
	.Picture = "picture",
	.Glyph   = "glyph",
	.Svg     = "svg",
	.Color   = "color",
	.Image   = "image",
	.Strip   = "strip",
	.Card    = "card",
	.Upload  = "upload",
	.Live    = "live",
	.Stage   = "stage",
	.Sweep   = "sweep",
	.Pics    = "pics",
}

RASTER_KINDS :: bit_set[Unit_Kind]{.Glyph, .Svg, .Color}
RESERVED_KINDS :: bit_set[Unit_Kind]{.Upload, .Stage, .Pics}

SCHED_HISTORY :: 8
SCHED_DEFAULT_HZ :: 60
SCHED_TAIL_MS :: 0.6
SCHED_PAD_MS :: 0.2
SCHED_BUSY_PAD_MS :: 0.5
SCHED_NESTED_MS :: 0.5
SCHED_RATE_SAFETY :: 1.25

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
	spent:          f64,
	history:        [SCHED_HISTORY]f64,
	at:             int,
	fixed:          f64,
	busy:           bool,
	ran:            bool,
	refused:        bool,
	forced:         bool,
	stalled:        bool,
	nested_refused: bool,
	starved:        bool,
	extra:          f64,
	reserve:        f64,
	rates:          [Unit_Kind]Unit_Rate,
	stack:          [8]Open_Unit,
	depth:          int,
	nested:         f64,
	raster:         f64,
	upload_ratio:   f64,
	spent_by:       [Unit_Kind]f64,
	last_spent:     f64,
	last_busy:      bool,
	trace:          proc(kind: Unit_Kind, ms: f64, weight: int),
}

scheduler: Scheduler

sched_set_rate :: proc(hz: f64) {
	hz := hz
	if hz <= 1 {
		hz = SCHED_DEFAULT_HZ
	}

	scheduler.period = 1000 / hz
	scheduler.margin = max(0.8, scheduler.period * 0.1)
}

sched_begin :: proc(busy: bool, start := -1.0) {
	if scheduler.period == 0 {
		sched_set_rate(0)
	}

	scheduler.on = true
	if start >= 0 {
		scheduler.start = start
	} else {
		scheduler.start = real_ms()
	}

	scheduler.waited = 0
	scheduler.spent = 0
	scheduler.raster = 0
	scheduler.busy = busy
	scheduler.ran = false
	scheduler.refused = false
	scheduler.forced = false
	scheduler.starved = scheduler.nested_refused
	scheduler.nested_refused = false
	scheduler.extra = 0
	scheduler.reserve = 0
	scheduler.spent_by = {}

	slowest: f64
	for history_ms in scheduler.history {
		slowest = max(slowest, history_ms)
	}

	pad := SCHED_PAD_MS
	if busy {
		pad = SCHED_BUSY_PAD_MS
	}
	scheduler.fixed = slowest * 1.1 + pad
}

sched_end :: proc() -> (refused: bool) {
	if !scheduler.on {
		return false
	}

	scheduler.on = false
	work := real_ms() - scheduler.start - scheduler.waited
	scheduler.history[scheduler.at] = clamp(work - scheduler.spent, 0, scheduler.period)
	scheduler.at = (scheduler.at + 1) % SCHED_HISTORY
	scheduler.last_spent = scheduler.spent
	scheduler.last_busy = scheduler.busy
	scheduler.stalled = scheduler.refused && !scheduler.ran

	return scheduler.refused
}

sched_waited :: proc(ms: f64) {
	scheduler.waited += ms
}

sched_budget :: proc() -> f64 {
	return scheduler.period - scheduler.margin - scheduler.fixed
}

sched_left :: proc() -> f64 {
	now := real_ms()

	open_ms: f64 = 0
	if scheduler.depth > 0 {
		open_ms = now - scheduler.stack[0].started_at
	}

	now_fixed := now - scheduler.start - scheduler.waited - scheduler.spent - open_ms
	fixed_ms := max(scheduler.fixed, now_fixed + SCHED_TAIL_MS)
	upload_ms := scheduler.upload_ratio * scheduler.raster
	stage_ms := sched_stage_ms(len(host.staging))
	pics_ms := sched_pics_ms(len(state.preview.batch.instances))

	return(
		scheduler.period -
		scheduler.margin -
		fixed_ms -
		scheduler.spent -
		open_ms -
		scheduler.reserve -
		upload_ms -
		stage_ms -
		pics_ms \
	)
}

sched_pics_ms :: proc(instance_count: int) -> f64 {
	if instance_count > 0 {
		return sched_estimate(.Pics, instance_count >> 6)
	}

	return 0
}

sched_stage_ms :: proc(bytes: int) -> f64 {
	if bytes > 0 {
		return sched_estimate(.Stage, bytes >> 16)
	}

	return 0
}

sched_estimate :: proc(kind: Unit_Kind, weight: int) -> f64 {
	rate := scheduler.rates[kind]

	upload_factor: f64 = 1
	if kind in RASTER_KINDS {
		upload_factor = 1 + scheduler.upload_ratio
	}

	if rate.seen == 0 {
		return 0.05 * upload_factor
	}

	return (rate.ms_per_weight * SCHED_RATE_SAFETY * f64(max(weight, 1)) + rate.tail) * upload_factor
}

sched_room :: proc(kind: Unit_Kind, weight := 1) -> bool {
	return sched_room_ms(kind, sched_estimate(kind, weight))
}

sched_room_ms :: proc(kind: Unit_Kind, estimate_ms: f64) -> bool {
	if !scheduler.on || sched_left() >= estimate_ms {
		return true
	}

	can_force := !scheduler.busy && !scheduler.forced
	first_or_nested := !scheduler.ran || scheduler.depth > 0
	stuck_or_too_big := scheduler.stalled || estimate_ms > sched_budget()
	if can_force && first_or_nested && stuck_or_too_big {
		scheduler.forced = true
		return true
	}

	nested_and_starved := !scheduler.busy && scheduler.depth > 0 && scheduler.starved
	fits_extra := scheduler.extra + estimate_ms <= SCHED_NESTED_MS
	if nested_and_starved && fits_extra {
		scheduler.extra += estimate_ms
		return true
	}

	scheduler.refused = true
	if scheduler.depth > 0 {
		scheduler.nested_refused = true
	}

	return false
}

sched_unit_begin :: proc(kind: Unit_Kind) {
	if scheduler.depth < len(scheduler.stack) {
		scheduler.stack[scheduler.depth] = {kind, real_ms(), scheduler.nested}
	}

	scheduler.depth += 1
}

sched_unit_end :: proc(weight := 1) {
	if scheduler.depth == 0 {
		return
	}

	scheduler.depth -= 1
	if scheduler.depth >= len(scheduler.stack) {
		return
	}

	unit := scheduler.stack[scheduler.depth]
	ms := real_ms() - unit.started_at
	own_ms := max(ms - (scheduler.nested - unit.nested), 0)
	if unit.kind in RASTER_KINDS {
		scheduler.raster += own_ms
	}

	if scheduler.depth > 0 {
		scheduler.nested += own_ms
	} else {
		scheduler.spent += ms
		if unit.kind not_in RESERVED_KINDS {
			scheduler.ran = true
		}

		if unit.kind == .Upload {
			if scheduler.raster > 0.05 {
				upload_per_raster := min(ms / scheduler.raster, 2)
				scheduler.upload_ratio = 0.9 * scheduler.upload_ratio + 0.1 * upload_per_raster
			}
			scheduler.raster = 0
		}
	}

	noted_ms := ms
	if unit.kind == .Live {
		noted_ms = own_ms
	}

	sched_note(unit.kind, noted_ms, weight)
}

sched_note :: proc(kind: Unit_Kind, ms: f64, weight := 1) {
	scheduler.spent_by[kind] += ms

	rate := &scheduler.rates[kind]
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

	if scheduler.trace != nil {
		scheduler.trace(kind, ms, weight)
	}
}

sched_mark :: proc() -> [2]f64 {
	return {real_ms(), scheduler.nested}
}

sched_own_ms :: proc(mark: [2]f64) -> f32 {
	elapsed_ms := real_ms() - mark[0]
	nested_ms := scheduler.nested - mark[1]
	return f32(max(elapsed_ms - nested_ms, 0))
}
