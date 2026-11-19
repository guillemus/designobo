package designobo

import "base:runtime"
import "core:c/libc"
import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strings"
import "core:time"
import r "render"
import sdl "vendor:sdl3"

@(private = "file")
trace_file: ^libc.FILE

foreign import libproc "system:System"

@(private = "file")
foreign libproc {
	proc_pid_rusage :: proc(pid: i32, flavor: i32, buffer: rawptr) -> i32 ---
	getpid :: proc() -> i32 ---
}

@(private = "file")
TRACE_MAX_ID :: 1 << 22

@(private = "file")
TRACE_CLOSER :: 0.8

@(private = "file")
Trace_Screen :: struct {
	visit: u32,
	ever:  bool,
	flat:  bool,
	w, h:  f32,
}

@(private = "file")
Trace_New :: struct {
	id:   i64,
	dist: f32,
	kind: r.Probe_Kind,
}

@(private = "file")
Trace_Tick :: struct {
	visible, sharp, soft, never, regressed, dots: int,
}

@(private = "file")
trace: struct {
	screens:  [dynamic]Trace_Screen,
	visit:    u32,
	spent:    f64,
	wait_us:  u64,
	builds:   u64,
	ticks:    u64,
	pictured: int,
	meta:     bool,
	tick:     Trace_Tick,
	flats:    [dynamic]f32,
	news:     [dynamic]Trace_New,
	units:    [dynamic]Trace_Unit,
}

Trace_Unit :: struct {
	kind:   r.Unit_Kind,
	ms:     f32,
	weight: i32,
}

TRACE_ZONE_WORK :: 7.5
TRACE_ZONE_MS :: 0.3

trace_init :: proc() {
	path := os.get_env("DESIGNOBO_TRACE", context.temp_allocator)
	if path == "" do return
	trace_file = libc.fopen(strings.clone_to_cstring(path, context.temp_allocator), "w")
	if trace_file == nil do return
	r.probe_start()
	r.prof_start()
	trace.units = make([dynamic]Trace_Unit, 0, 4096, runtime.heap_allocator())
	r.sched.trace = proc(kind: r.Unit_Kind, ms: f64, weight: int) {
		append(&trace.units, Trace_Unit{kind, f32(ms), i32(weight)})
	}
}

trace_step :: proc(index: int, step: string) {
	if trace_file == nil do return
	t0 := r.real_ms()
	trace_write(fmt.tprintf("step\t%.3f\t%d\t%d\t%s\n", wall_ms(), index, footprint(), step))
	trace.spent += r.real_ms() - t0
}

trace_frame :: proc(start: f64, step_ms, frame_ms: f64) {
	if trace_file == nil do return
	t0 := r.real_ms()
	s := r.st.stats
	trace_write(
		fmt.tprintf(
			"frame\t%.3f\t%.3f\t%.3f\t%d\t%d\t%d\t%d\t%d\n",
			wall_ms() - (r.real_ms() - start),
			step_ms,
			frame_ms,
			s.instances,
			s.nodes_visited,
			s.draw_calls,
			s.image_bytes,
			footprint(),
		),
	)
	trace.spent += r.real_ms() - t0
}

trace_visit :: proc(page: i64) {
	if trace_file == nil do return
	t0 := r.real_ms()
	trace.visit += 1
	trace_write(fmt.tprintf("visit\t%.3f\t%d\t%d\t%d\n", wall_ms(), trace.visit, page, len(app.frames)))
	trace.spent += r.real_ms() - t0
}

@(private = "file")
trace_id :: proc(key: string) -> i64 {
	n: i64
	for i in 0 ..< len(key) {
		c := key[i]
		if c < '0' || c > '9' do break
		n = n * 10 + i64(c - '0')
	}
	return n
}

@(private = "file")
trace_screen :: proc(id: i64) -> ^Trace_Screen {
	if id <= 0 || id >= TRACE_MAX_ID do return nil
	if int(id) >= len(trace.screens) do resize(&trace.screens, max(int(id) + 1, 2 * len(trace.screens)))
	return &trace.screens[id]
}

trace_probe :: proc() {
	if trace_file == nil do return
	t0 := r.real_ms()
	defer trace.spent += r.real_ms() - t0

	trace.tick = {}
	clear(&trace.flats)
	clear(&trace.news)
	if app.screen != .Editor || app.bare do return

	t := &trace.tick
	xf := r.st.cache.xf
	d := r.st.dpr
	v := canvas_rect()
	vx, vy, vw, vh := v.x * d, v.y * d, v.w * d, v.h * d
	cx, cy := vx + vw / 2, vy + vh / 2
	zoom := f32(r.st.cache.cam.zoom) * d
	live := make(map[i32]bool, len(r.st.cache.refs), context.temp_allocator)
	for ref in r.st.cache.refs do if ref.entry >= 0 do live[ref.slot] = true

	for note in r.probe.notes {
		if int(note.slot) >= len(r.st.frames) do continue
		fr := &r.st.frames[note.slot]
		if fr.uid != note.uid || len(fr.nodes) == 0 do continue
		n := note
		if live[n.slot] do n.kind = .Live

		x, y := n.rect.x * xf[0] + xf[1], n.rect.y * xf[0] + xf[2]
		w, h := n.rect.w * xf[0], n.rect.h * xf[0]
		if x >= vx + vw || y >= vy + vh || x + w <= vx || y + h <= vy do continue

		id := trace_id(r.frame_id(fr))
		sc := trace_screen(id)
		if sc == nil do continue

		mx, my := x + w / 2 - cx, y + h / 2 - cy
		dist := math.sqrt(mx * mx + my * my)
		t.visible += 1
		if script.shot != "" {
			trace_write(
				fmt.tprintf("shotrect\t%s\t%d\t%v\t%.1f\t%.1f\t%.1f\t%.1f\n", script.shot, id, n.kind, x, y, w, h),
			)
		}

		#partial switch n.kind {
		case .Dot:
			t.dots += 1
		case .Flat:
			if sc.ever {
				t.regressed += 1
				if !sc.flat do trace_write(fmt.tprintf("lost\t%.3f\t%d\t%d\t%.1f\n", wall_ms(), trace.visit, id, dist))
			} else {
				t.never += 1
			}
			sc.flat = true
			append(&trace.flats, dist)
		case .Sharp, .Soft, .Live:
			if n.kind == .Soft do t.soft += 1
			else do t.sharp += 1
			sc.flat = false
			sc.ever = true
			sc.w, sc.h = n.rect.w / zoom, n.rect.h / zoom
			if sc.visit != trace.visit {
				sc.visit = trace.visit
				append(&trace.news, Trace_New{id, dist, n.kind})
			}
		}
	}

	if len(r.st.frames) < len(app.frames) do trace_gaps(vx, vy, vw, vh, d)
	if len(trace.news) > 0 do trace_firsts()
}

@(private = "file")
trace_gaps :: proc(vx, vy, vw, vh, d: f32) {
	z := r.st.cam.zoom * f64(d)
	for f in app.frames {
		sc := trace_screen(f.id)
		if sc == nil || !sc.ever || r.frame_slot(frame_key(f.id)) >= 0 do continue
		x, y := f32((f.x - r.st.cam.x) * z), f32((f.y - r.st.cam.y) * z)
		w, h := sc.w * f32(z), sc.h * f32(z)
		if x < vx + vw && y < vy + vh && x + w > vx && y + h > vy {
			trace.tick.visible += 1
			trace.tick.regressed += 1
		}
	}
}

@(private = "file")
trace_firsts :: proc() {
	slice.sort(trace.flats[:])
	dists := make([]f32, len(trace.news), context.temp_allocator)
	for n, i in trace.news do dists[i] = n.dist
	slice.sort(dists)

	below :: proc(xs: []f32, v: f32) -> int {
		lo, hi := 0, len(xs)
		for lo < hi {
			mid := (lo + hi) / 2
			if xs[mid] < v do lo = mid + 1
			else do hi = mid
		}
		return lo
	}

	at := wall_ms()
	waiting := len(trace.flats) + len(trace.news)
	for n in trace.news {
		rank := below(trace.flats[:], n.dist) + below(dists, n.dist)
		closer := below(trace.flats[:], n.dist * TRACE_CLOSER)
		trace_write(
			fmt.tprintf(
				"first\t%.3f\t%d\t%d\t%.1f\t%d\t%d\t%d\t%v\n",
				at,
				trace.visit,
				n.id,
				n.dist,
				rank,
				closer,
				waiting,
				n.kind,
			),
		)
	}
}

trace_tick :: proc(polled, step_ms, frame_ms, load_ms: f64, quiet: bool) {
	if trace_file == nil do return
	end := r.real_ms()
	wait := f64(r.probe.wait_us - trace.wait_us) / 1000
	trace.wait_us = r.probe.wait_us
	total := end - polled
	work := max(total - wait - trace.spent, 0)
	spent := trace.spent
	trace.spent = 0

	if !trace.meta {
		trace.meta = true
		trace_write(fmt.tprintf("meta\t%.3f\t%.0f\t%.0f\t%.2f\n", 1000 / r.sched.period, plat.w, plat.h, plat.density))
	}

	if trace.ticks % 4 == 0 do trace.pictured = app.screen == .Editor ? r.probe_pictured() : 0
	trace.ticks += 1
	builds := r.probe.builds - trace.builds
	trace.builds = r.probe.builds

	t := trace.tick
	trace_write(
		fmt.tprintf(
			"tick\t%.3f\t%.3f\t%.3f\t%.3f\t%.3f\t%.3f\t%.3f\t%.3f\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%.3f\t%d\n",
			wall_ms() - (r.real_ms() - polled),
			work,
			wait,
			total,
			step_ms,
			frame_ms,
			load_ms,
			spent,
			t.visible,
			t.sharp,
			t.soft,
			t.never,
			t.regressed,
			t.dots,
			trace.pictured,
			app.screen == .Editor ? len(app.frames) : 0,
			r.st.more_frames ? 1 : 0,
			quiet ? 1 : 0,
			r.st.zooming ? 1 : 0,
			r.st.moving ? 1 : 0,
			builds,
			r.st.stats.instances,
			footprint(),
			r.sched.last_spent,
			r.sched.last_busy ? 1 : 0,
		),
	)
	if app.screen == .Editor {
		max_s, max_m, drawn, over := r.live_mag_stats()
		trace_write(fmt.tprintf("mag\t%.3f\t%.5f\t%.4f\t%.4f\t%d\t%d\n", wall_ms(), r.st.cam.zoom, max_s, max_m, drawn, over))
	}
	main_tid := r.thread_id()
	for z in r.prof_take(context.temp_allocator) {
		if z.tid != main_tid || work <= TRACE_ZONE_WORK do continue
		b := strings.builder_make(0, 256, context.temp_allocator)
		for e in z.events {
			ms := f64(e.dur) / 1e6
			if ms >= TRACE_ZONE_MS do fmt.sbprintf(&b, "zone\t%s\t%.3f\n", e.name, ms)
		}
		trace_write(strings.to_string(b))
	}
	if len(trace.units) > 0 {
		b := strings.builder_make(0, len(trace.units) * 32, context.temp_allocator)
		for u in trace.units do fmt.sbprintf(&b, "unit\t%s\t%.4f\t%d\n", r.UNIT_NAMES[u.kind], u.ms, u.weight)
		trace_write(strings.to_string(b))
		clear(&trace.units)
	}
}

@(private = "file")
trace_write :: proc(line: string) {
	libc.fwrite(raw_data(line), 1, uint(len(line)), trace_file)
	libc.fflush(trace_file)
}

@(private = "file")
wall_ms :: proc() -> f64 {
	return f64(time.to_unix_nanoseconds(time.now())) / 1e6
}

@(private = "file")
footprint :: proc() -> u64 {
	info: [64]u64
	if proc_pid_rusage(getpid(), 2, &info) != 0 do return 0
	return info[9]
}
