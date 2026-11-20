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

Unit_Rate :: struct {
	per:  f64,
	tail: f64,
	seen: int,
}

Open_Unit :: struct {
	kind:   Unit_Kind,
	t0:     f64,
	nested: f64,
}

Sched :: struct {
	on:         bool,
	period:     f64,
	margin:     f64,
	start:      f64,
	waited:     f64,
	spent:      f64,
	history:    [SCHED_HISTORY]f64,
	at:         int,
	fixed:      f64,
	busy:       bool,
	ran:        bool,
	refused:    bool,
	forced:     bool,
	stalled:    bool,
	nest_short: bool,
	starved:    bool,
	extra:      f64,
	reserve:    f64,
	rates:      [Unit_Kind]Unit_Rate,
	stack:      [8]Open_Unit,
	depth:      int,
	nested:     f64,
	raster:     f64,
	up_ratio:   f64,
	spent_by:   [Unit_Kind]f64,
	last_spent: f64,
	last_busy:  bool,
	trace:      proc(kind: Unit_Kind, ms: f64, weight: int),
}

sched: Sched

sched_set_rate :: proc(hz: f64) {
	hz := hz
	if hz <= 1 do hz = SCHED_DEFAULT_HZ
	sched.period = 1000 / hz
	sched.margin = max(0.8, sched.period * 0.1)
}

sched_begin :: proc(busy: bool, start := -1.0) {
	if sched.period == 0 do sched_set_rate(0)
	sched.on = true
	sched.start = start >= 0 ? start : real_ms()
	sched.waited, sched.spent, sched.raster = 0, 0, 0
	sched.busy, sched.ran, sched.refused, sched.forced = busy, false, false, false
	sched.starved, sched.nest_short, sched.extra, sched.reserve = sched.nest_short, false, 0, 0
	sched.spent_by = {}
	fixed: f64
	for v in sched.history do fixed = max(fixed, v)
	sched.fixed = fixed * 1.1 + (busy ? SCHED_BUSY_PAD_MS : SCHED_PAD_MS)
}

sched_end :: proc() -> (refused: bool) {
	if !sched.on do return false
	sched.on = false
	work := real_ms() - sched.start - sched.waited
	sched.history[sched.at] = clamp(work - sched.spent, 0, sched.period)
	sched.at = (sched.at + 1) % SCHED_HISTORY
	sched.last_spent, sched.last_busy = sched.spent, sched.busy
	sched.stalled = sched.refused && !sched.ran
	return sched.refused
}

sched_waited :: proc(ms: f64) {
	sched.waited += ms
}

sched_budget :: proc() -> f64 {
	return sched.period - sched.margin - sched.fixed
}

sched_left :: proc() -> f64 {
	now := real_ms()
	open := sched.depth > 0 ? now - sched.stack[0].t0 : 0
	now_fixed := now - sched.start - sched.waited - sched.spent - open
	fixed := max(sched.fixed, now_fixed + SCHED_TAIL_MS)
	return(
		sched.period -
		sched.margin -
		fixed -
		sched.spent -
		open -
		sched.reserve -
		sched.up_ratio * sched.raster -
		sched_stage_ms(len(host.staging)) -
		sched_pics_ms(len(st.preview.batch.instances)) \
	)
}

sched_pics_ms :: proc(n: int) -> f64 {
	return n > 0 ? sched_estimate(.Pics, n >> 6) : 0
}

sched_stage_ms :: proc(bytes: int) -> f64 {
	return bytes > 0 ? sched_estimate(.Stage, bytes >> 16) : 0
}

sched_estimate :: proc(kind: Unit_Kind, weight: int) -> f64 {
	r := sched.rates[kind]
	up := kind in RASTER_KINDS ? 1 + sched.up_ratio : 1
	if r.seen == 0 do return 0.05 * up
	return (r.per * 1.25 * f64(max(weight, 1)) + r.tail) * up
}

sched_room :: proc(kind: Unit_Kind, weight := 1) -> bool {
	return sched_room_ms(kind, sched_estimate(kind, weight))
}

sched_room_ms :: proc(kind: Unit_Kind, est: f64) -> bool {
	if !sched.on || sched_left() >= est do return true
	if !sched.busy && !sched.forced && (!sched.ran || sched.depth > 0) && (sched.stalled || est > sched_budget()) {
		sched.forced = true
		return true
	}
	if !sched.busy && sched.depth > 0 && sched.starved && sched.extra + est <= SCHED_NESTED_MS {
		sched.extra += est
		return true
	}
	sched.refused = true
	if sched.depth > 0 do sched.nest_short = true
	return false
}

sched_unit_begin :: proc(kind: Unit_Kind) {
	if sched.depth < len(sched.stack) do sched.stack[sched.depth] = {kind, real_ms(), sched.nested}
	sched.depth += 1
}

sched_unit_end :: proc(weight := 1) {
	if sched.depth == 0 do return
	sched.depth -= 1
	if sched.depth >= len(sched.stack) do return
	u := sched.stack[sched.depth]
	ms := real_ms() - u.t0
	own := max(ms - (sched.nested - u.nested), 0)
	if u.kind in RASTER_KINDS do sched.raster += own
	if sched.depth > 0 {
		sched.nested += own
	} else {
		sched.spent += ms
		if u.kind not_in RESERVED_KINDS do sched.ran = true
		if u.kind == .Upload {
			if sched.raster > 0.05 do sched.up_ratio = 0.9 * sched.up_ratio + 0.1 * min(ms / sched.raster, 2)
			sched.raster = 0
		}
	}
	sched_note(u.kind, u.kind == .Live ? own : ms, weight)
}

sched_note :: proc(kind: Unit_Kind, ms: f64, weight := 1) {
	sched.spent_by[kind] += ms
	r := &sched.rates[kind]
	w := f64(max(weight, 1))
	if r.seen > 0 do r.tail = 0.9 * r.tail + 0.1 * max(ms - r.per * w * 1.25, 0)
	r.per = r.seen == 0 ? ms / w : r.per * 0.85 + ms / w * 0.15
	r.seen += 1
	if sched.trace != nil do sched.trace(kind, ms, weight)
}

sched_mark :: proc() -> [2]f64 {
	return {real_ms(), sched.nested}
}

sched_own_ms :: proc(mark: [2]f64) -> f32 {
	return f32(max(real_ms() - mark[0] - (sched.nested - mark[1]), 0))
}
