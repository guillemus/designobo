package renderer

import "../prof"
import "core:math"
import "core:slice"

LIVE_BUDGET :: 96 << 20
LIVE_LEFT_BUDGET :: 16 << 20
LIVE_MARGIN :: 0.5
LIVE_EDGE :: 0.2
LIVE_ZOOM_DRIFT :: 2.0
LIVE_MAGNIFY :: 1.1
LIVE_AHEAD :: 1.5
LIVE_AHEAD_MAX :: 4.0
LIVE_AHEAD_MS :: 60.0
LIVE_RESERVE :: 0.4

Live_Entry :: struct {
	screen:     i32,
	version:    u64,
	gen:        u32,
	edits:      u32,
	x, y:       f64,
	cam:        Camera,
	dpr:        f32,
	cover:      Rect,
	content:    u64,
	base:       u64,
	loads:      u64,
	incomplete: bool,
	retry:      bool,
	buffer:     u32,
	cap:        int,
	count:      int,
	cmds:       [dynamic]Draw_Cmd,
	texs:       [dynamic][2]u32,
	used:       u64,
	mag:        f32,
	gap:        bool,
}

Live_Ref :: struct {
	cmd:      i32,
	fallback: bool,
	slot:     i32,
	uid:      u64,
	entry:    i32,
	cam:      [4]f32,
}

Live_Want :: struct {
	ref:   i32,
	class: u8,
	d:     f32,
	est:   f64,
}

Lives :: struct {
	entries: [dynamic]Live_Entry,
	free:    [dynamic]i32,
	scratch: Batch,
	bytes:   int,
	wants:   [dynamic]Live_Want,
	waiting: bool,
}

Live_State :: enum u8 {
	Exact,
	Inexact,
	Retry,
	Stale,
	Magnified,
	Invalid,
	Edited,
	Missing,
}

lives_init :: proc() {
	l := &st.lives
	l.entries = make([dynamic]Live_Entry, 0, 64, st.alloc)
	l.free = make([dynamic]i32, 0, 64, st.alloc)
	l.wants = make([dynamic]Live_Want, 0, 64, st.alloc)
	batch_init(&l.scratch, st.alloc)
}

live_entry_of :: proc(fr: ^Frame) -> ^Live_Entry {
	if fr.pic < 0 || int(fr.pic) >= len(st.preview.screens) do return nil
	id := st.preview.screens[fr.pic].entry
	if id <= 0 do return nil
	return &st.lives.entries[id - 1]
}

live_free :: proc(id: i32) {
	if id <= 0 do return
	l := &st.lives
	e := &l.entries[id - 1]
	gpu_buffer_free(e.buffer)
	l.bytes -= e.cap
	delete(e.cmds)
	delete(e.texs)
	if e.screen >= 0 && int(e.screen) < len(st.preview.screens) && st.preview.screens[e.screen].entry == id {
		st.preview.screens[e.screen].entry = 0
	}
	e^ = {
		screen = -1,
	}
	append(&l.free, id)
}

lives_clear :: proc() {
	for &e, i in st.lives.entries {
		if e.screen >= 0 || e.buffer != 0 do live_free(i32(i + 1))
	}
}

live_transform :: proc(e: ^Live_Entry, fr: ^Frame) -> (cam: [4]f32, s: f64, ox, oy: f64) {
	z := st.cam.zoom * f64(st.dpr)
	s = st.cam.zoom / e.cam.zoom
	ox = ((e.cam.x - e.x) - (st.cam.x - fr.x)) * z
	oy = ((e.cam.y - e.y) - (st.cam.y - fr.y)) * z
	if s == 1 {
		ox, oy = math.round(ox), math.round(oy)
	}
	return {f32(s), f32(ox), f32(oy), 0}, s, ox, oy
}

@(private = "file")
live_valid :: proc(e: ^Live_Entry) -> bool {
	if e.base != st.base_gen || e.dpr != st.dpr do return false
	for t in e.texs do if gpu_texture_gen(t[0]) != t[1] do return false
	return true
}

live_state :: proc(fr: ^Frame, rb: Rect) -> (state: Live_State, cam: [4]f32) {
	e := live_entry_of(fr)
	if e == nil do return .Missing, {}
	if e.version != fr.version || e.gen != fr.gen || e.edits != fr.edits do return .Edited, {}
	if !live_valid(e) do return .Invalid, {}
	s, ox, oy: f64
	cam, s, ox, oy = live_transform(e, fr)

	w, h := st.css_w * st.dpr, st.css_h * st.dpr
	vis := rect_intersect(rb, {0, 0, w, h})
	edge := false
	if vis.w > 0 && vis.h > 0 {
		fs := f32(s)
		inner := Rect{(vis.x - f32(ox)) / fs, (vis.y - f32(oy)) / fs, vis.w / fs, vis.h / fs}
		c := e.cover
		if inner.x < c.x - 1 ||
		   inner.y < c.y - 1 ||
		   inner.x + inner.w > c.x + c.w + 1 ||
		   inner.y + inner.h > c.y + c.h + 1 {
			return .Invalid, cam
		}
		ex, ey := w * LIVE_EDGE / fs, h * LIVE_EDGE / fs
		r0 := Rect{(rb.x - f32(ox)) / fs, (rb.y - f32(oy)) / fs, rb.w / fs, rb.h / fs}
		edge =
			c.x > r0.x + 1 && inner.x - ex < c.x ||
			c.y > r0.y + 1 && inner.y - ey < c.y ||
			c.x + c.w < r0.x + r0.w - 1 && inner.x + inner.w + ex > c.x + c.w ||
			c.y + c.h < r0.y + r0.h - 1 && inner.y + inner.h + ey > c.y + c.h
	}

	if e.gap || s * f64(e.mag) > LIVE_MAGNIFY do return .Magnified, cam
	if edge do return .Stale, cam
	if e.content != st.content_gen do return .Stale, cam
	if e.incomplete && e.loads != st.loads do return .Stale, cam
	if s * live_ahead() < 1 / LIVE_ZOOM_DRIFT do return .Stale, cam
	if e.incomplete && e.retry do return .Retry, cam
	if s != 1 || abs(ox - math.round(ox)) > 1e-3 || abs(oy - math.round(oy)) > 1e-3 do return .Inexact, cam
	return .Exact, cam
}

live_drawable :: proc(state: Live_State) -> bool {
	return state <= .Magnified
}

live_ahead :: proc() -> f64 {
	if !st.zooming || st.zoom_rate <= 0 do return 1
	return clamp(LIVE_AHEAD * math.exp(st.zoom_rate * LIVE_AHEAD_MS), LIVE_AHEAD, LIVE_AHEAD_MAX)
}

live_ref :: proc(fr: ^Frame, ai: int, rb: Rect, fallback: bool) {
	c := &st.cache
	state, cam := live_state(fr, rb)
	entry: i32 = -1
	if live_drawable(state) {
		entry = st.preview.screens[fr.pic].entry - 1
		st.lives.entries[entry].used = st.frame_index
	}
	append(
		&c.refs,
		Live_Ref {
			cmd = i32(len(st.batch.cmds) - (fallback ? 1 : 0)),
			fallback = fallback,
			slot = i32(ai),
			uid = fr.uid,
			entry = entry,
			cam = cam,
		},
	)
}

@(private = "file")
live_emit :: proc(fr: ^Frame, keep: bool) -> i32 {
	l := &st.lives
	s := &st.preview.screens[fr.pic]
	id := s.entry
	if id <= 0 {
		if n := len(l.free); n > 0 {
			id = l.free[n - 1]
			pop(&l.free)
		} else {
			append(&l.entries, Live_Entry{screen = -1})
			id = i32(len(l.entries))
		}
		s.entry = id
		e := &l.entries[id - 1]
		e.screen = fr.pic
		e.cmds = make([dynamic]Draw_Cmd, 0, 4, st.alloc)
		e.texs = make([dynamic][2]u32, 0, 8, st.alloc)
	}

	sched_unit_begin(.Live)
	defer sched_unit_end(len(fr.nodes))
	mark := sched_mark()
	defer st.preview.screens[fr.pic].live_ms = sched_own_ms(mark)

	prev := &l.entries[id - 1]
	cam := st.cam
	cam.zoom = min(cam.zoom * (prev.cam.zoom > 0 ? live_ahead() : min(live_ahead(), LIVE_AHEAD)), MAX_ZOOM)
	if keep && st.zooming do cam = prev.cam
	k := f32(cam.zoom / st.cam.zoom)
	z := cam.zoom * f64(st.dpr)
	t := frame_xform(fr, cam)
	rb := xform_rect(t, fr.nodes[0].bounds)
	w, h := st.css_w * st.dpr * k, st.css_h * st.dpr * k
	ox, oy := f32((st.cam.x - cam.x) * z), f32((st.cam.y - cam.y) * z)
	view := Rect{ox - w * LIVE_MARGIN, oy - h * LIVE_MARGIN, w * (1 + 2 * LIVE_MARGIN), h * (1 + 2 * LIVE_MARGIN)}
	cover := rect_intersect({rb.x - 2, rb.y - 2, rb.w + 4, rb.h + 4}, view)

	saved := st.batch
	st.batch = l.scratch
	batch_begin(&st.batch)
	more, unready, partial := st.more_frames, st.unready, st.partial
	st.more_frames, st.partial = false, false
	st.cell_mag, st.cell_gap = 0, false
	st.recording = true
	draw_frame(fr, t, cover)
	st.recording = false
	batch_close(&st.batch)
	retry := st.more_frames || st.partial
	incomplete := retry || st.unready != unready || fr.text_pending
	st.more_frames, st.partial = more || st.more_frames, partial
	l.scratch = st.batch
	st.batch = saved

	e := &l.entries[id - 1]
	b := &l.scratch
	size := len(b.instances) * size_of(Instance)
	old := e.cap
	gpu_buffer_upload(&e.buffer, &e.cap, raw_data(b.instances), size)
	l.bytes += e.cap - old
	clear(&e.cmds)
	append(&e.cmds, ..b.cmds[:])
	clear(&e.texs)
	for &cmd in b.cmds {
		for tex in cmd.textures[:cmd.used] {
			seen := false
			for t in e.texs do if t[0] == tex do seen = true
			if !seen do append(&e.texs, [2]u32{tex, gpu_texture_gen(tex)})
		}
	}

	e.version, e.gen, e.edits = fr.version, fr.gen, fr.edits
	e.x, e.y = fr.x, fr.y
	e.cam = cam
	e.dpr = st.dpr
	e.cover = cover
	e.content = st.content_gen
	e.base = st.base_gen
	e.loads = st.loads
	e.incomplete = incomplete
	e.retry = retry
	e.count = len(b.instances)
	e.mag = max(st.cell_mag, 1)
	e.gap = st.cell_gap
	s.seen = true
	e.used = st.frame_index
	return id - 1
}

lives_update :: proc() {
	prof.zone("lives")
	c := &st.cache
	l := &st.lives
	if len(c.refs) == 0 do return
	clear(&l.wants)
	w, h := st.css_w * st.dpr, st.css_h * st.dpr
	cx, cy := w / 2, h / 2
	settled := !st.moving && !st.zooming
	waiting := false

	for &ref, ri in c.refs {
		ref.entry = -1
		if int(ref.slot) >= len(st.frames) do continue
		fr := &st.frames[ref.slot]
		if fr.uid != ref.uid || fr.stub || len(fr.nodes) == 0 do continue
		rb := xform_rect(frame_xform(fr), fr.nodes[0].bounds)
		state, cam := live_state(fr, rb)
		if live_drawable(state) {
			ref.entry = st.preview.screens[fr.pic].entry - 1
			ref.cam = cam
			l.entries[ref.entry].used = st.frame_index
			st.preview.screens[fr.pic].seen = true
		}

		class: u8
		switch state {
		case .Exact:
			continue
		case .Inexact:
			waiting = true
			if !settled do continue
			class = 4
		case .Retry:
			waiting = true
			if st.zooming do continue
			class = 3
		case .Stale:
			waiting = true
			class = 3
		case .Magnified:
			waiting = true
			class = cam[0] > LIVE_MAGNIFY ? 1 : 2
		case .Invalid, .Missing:
			waiting = true
			class = ref.fallback ? 1 : 0
		case .Edited:
			waiting = true
			class = 0
		}
		dx, dy := rb.x + rb.w / 2 - cx, rb.y + rb.h / 2 - cy
		est := max(sched_estimate(.Live, len(fr.nodes)), screen_cost(fr, true), screen_cost(fr, false))
		append(&l.wants, Live_Want{i32(ri), class, dx * dx + dy * dy, est})
	}

	slice.sort_by(
		l.wants[:],
		proc(a, b: Live_Want) -> bool {return a.class < b.class || a.class == b.class && a.d < b.d},
	)
	reserve: f64
	for want in l.wants do if want.class == 1 do reserve += want.est
	left := false
	for want in l.wants {
		if want.class == 1 do reserve -= want.est
		ref := &c.refs[want.ref]
		fr := &st.frames[ref.slot]
		prev := live_entry_of(fr)
		bytes := prev != nil ? prev.count * size_of(Instance) : len(fr.nodes) * 4 * size_of(Instance)
		est :=
			want.est +
			(host.direct_map == nil && host.direct_used > 0 || bytes > host.direct_cap - host.direct_used ? sched_stage_ms(len(host.staging) + bytes) - sched_stage_ms(len(host.staging)) : 0)
		if want.class > 0 && !sched_room_ms(.Live, est) {
			left = true
			break
		}
		sched.reserve = clamp(reserve, 0, sched_budget() * LIVE_RESERVE)
		ref.entry = live_emit(fr, want.class == 2)
		sched.reserve = 0
		e := &l.entries[ref.entry]
		ref.cam, _, _, _ = live_transform(e, fr)
	}

	gpu_direct_end()
	if left || waiting do st.more_frames = true
	l.waiting = left || waiting
	lives_touch()
	lives_trim()
}

@(private = "file")
lives_touch :: proc() {
	c := &st.cache
	texs := make([dynamic]u32, 0, 32, context.temp_allocator)
	for ref in c.refs {
		if ref.entry < 0 do continue
		for t in st.lives.entries[ref.entry].texs do append(&texs, t[0])
	}
	if len(texs) > 0 do touch_textures(texs[:])
}

@(private = "file")
lives_trim :: proc() {
	l := &st.lives
	for {
		left, oldest, oldest_left := 0, -1, -1
		for &e, i in l.entries {
			if e.screen < 0 || e.used >= st.frame_index do continue
			if oldest < 0 || e.used < l.entries[oldest].used do oldest = i
			if st.preview.screens[e.screen].live do continue
			left += e.cap
			if oldest_left < 0 || e.used < l.entries[oldest_left].used do oldest_left = i
		}
		if l.bytes > LIVE_BUDGET && oldest >= 0 {
			live_free(i32(oldest + 1))
		} else if left > LIVE_LEFT_BUDGET && oldest_left >= 0 {
			live_free(i32(oldest_left + 1))
		} else {
			return
		}
	}
}

live_memory :: proc() -> (bytes, entries: int) {
	for &e in st.lives.entries do if e.screen >= 0 do entries += 1
	return st.lives.bytes, entries
}

live_mag_stats :: proc() -> (max_s, max_m: f32, drawn, over: int) {
	w, h := st.css_w * st.dpr, st.css_h * st.dpr
	for ref in st.cache.refs {
		if ref.entry < 0 || int(ref.slot) >= len(st.frames) do continue
		fr := &st.frames[ref.slot]
		if fr.uid != ref.uid || len(fr.nodes) == 0 do continue
		if !rect_overlaps(xform_rect(frame_xform(fr), fr.nodes[0].bounds), {0, 0, w, h}) do continue
		e := &st.lives.entries[ref.entry]
		m := ref.cam[0] * e.mag
		max_s, max_m = max(max_s, ref.cam[0]), max(max_m, m)
		drawn += 1
		if e.gap || m > LIVE_MAGNIFY do over += 1
	}
	return
}
