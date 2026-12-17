package designobo

import "app:config"
import "app:platform"
import "app:prof"
import "app:render"
import "base:runtime"
import "core:c/libc"
import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:time"
import "libs:dui"

@(private = "file")
trace_file: ^libc.FILE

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
	id:       i64,
	distance: f32,
	kind:     render.Probe_Kind,
}

@(private = "file")
Trace_Tick :: struct {
	visible, sharp, soft, never, regressed, dots: int,
}

@(private = "file")
trace: struct {
	screens:        [dynamic]Trace_Screen,
	visit:          u32,
	spent:          f64,
	wait_us:        u64,
	gpu_ms:         f64,
	cpu_ns:         u64,
	builds:         u64,
	ticks:          u64,
	pictured:       int,
	meta_written:   bool,
	tick:           Trace_Tick,
	flat_distances: [dynamic]f32,
	newly_drawn:    [dynamic]Trace_New,
	units:          [dynamic]Trace_Unit,
}

Trace_Unit :: struct {
	kind:   dui.Unit_Kind,
	ms:     f32,
	weight: i32,
}

TRACE_ZONE_WORK :: 7.5
TRACE_ZONE_MS :: 0.3

@(private = "file")
TRACE_PICTURE_EVERY :: 4

DESIGNOBO_TRACE :: #config(DESIGNOBO_TRACE, false)

trace_init :: proc() {
	when !DESIGNOBO_TRACE {
		return
	}
	path := config.env.trace
	if path == "" do return

	trace_file = libc.fopen(strings.clone_to_cstring(path, context.temp_allocator), "w")
	if trace_file == nil do return

	render.probe_start()
	prof.start()
	trace.units = make([dynamic]Trace_Unit, 0, 4096, runtime.heap_allocator())
}

// On the scheduler of dui's renderer, which is there after trace_init.
trace_units :: proc() {
	if trace_file == nil do return

	render.sched.trace = proc(kind: dui.Unit_Kind, ms: f64, weight: int) {
		append(&trace.units, Trace_Unit{kind, f32(ms), i32(weight)})
	}
}

trace_step :: proc(index: int, step: string) {
	when !DESIGNOBO_TRACE {
		return
	}
	if trace_file == nil do return

	started_ms := render.real_ms()
	trace_write(fmt.tprintf("step\t%.3f\t%d\t%d\t%s\n", wall_ms(), index, prof.footprint(), step))
	trace.spent += render.real_ms() - started_ms
}

trace_frame :: proc(start: f64, step_ms, frame_ms: f64) {
	when !DESIGNOBO_TRACE {
		return
	}
	if trace_file == nil do return

	started_ms := render.real_ms()
	stats := render.state.stats
	trace_write(
		fmt.tprintf(
			"frame\t%.3f\t%.3f\t%.3f\t%d\t%d\t%d\t%d\t%d\n",
			wall_ms() - (render.real_ms() - start),
			step_ms,
			frame_ms,
			stats.instances,
			stats.nodes_visited,
			stats.draw_calls,
			stats.image_bytes,
			prof.footprint(),
		),
	)
	trace.spent += render.real_ms() - started_ms
}

trace_visit :: proc(page: i64) {
	when !DESIGNOBO_TRACE {
		return
	}
	if trace_file == nil do return

	started_ms := render.real_ms()
	trace.visit += 1
	trace_write(
		fmt.tprintf("visit\t%.3f\t%d\t%d\t%d\n", wall_ms(), trace.visit, page, len(app.frames)),
	)
	trace.spent += render.real_ms() - started_ms
}

@(private = "file")
trace_id :: proc(key: string) -> i64 {
	id: i64
	for i in 0 ..< len(key) {
		digit := key[i]
		if digit < '0' || digit > '9' {
			break
		}

		id = id * 10 + i64(digit - '0')
	}

	return id
}

@(private = "file")
trace_screen :: proc(id: i64) -> ^Trace_Screen {
	if id <= 0 || id >= TRACE_MAX_ID {
		return nil
	}

	if int(id) >= len(trace.screens) {
		new_len := max(int(id) + 1, 2 * len(trace.screens))
		resize(&trace.screens, new_len)
	}

	return &trace.screens[id]
}

trace_probe :: proc() {
	when !DESIGNOBO_TRACE {
		return
	}
	if trace_file == nil do return

	started_ms := render.real_ms()
	defer trace.spent += render.real_ms() - started_ms

	trace.tick = {}
	clear(&trace.flat_distances)
	clear(&trace.newly_drawn)
	if app.screen != .Editor do return

	counts := &trace.tick
	reuse_transform := render.state.cache.reuse_transform
	pixel_ratio := render.state.pixel_ratio
	canvas := canvas_rect()
	view_x := canvas.x * pixel_ratio
	view_y := canvas.y * pixel_ratio
	view_w := canvas.w * pixel_ratio
	view_h := canvas.h * pixel_ratio
	center_x := view_x + view_w / 2
	center_y := view_y + view_h / 2
	zoom := f32(render.state.cache.camera.zoom) * pixel_ratio

	live := make(map[i32]bool, len(render.state.cache.refs), context.temp_allocator)
	for ref in render.state.cache.refs {
		if ref.entry >= 0 do live[ref.slot] = true
	}

	for note in render.probe.notes {
		if int(note.slot) >= len(render.state.frames) {
			continue
		}

		drawn_frame := &render.state.frames[note.slot]
		if drawn_frame.uid != note.uid || len(drawn_frame.nodes) == 0 {
			continue
		}

		probed := note
		if live[probed.slot] do probed.kind = .Live

		x := probed.rect.x * reuse_transform[0] + reuse_transform[1]
		y := probed.rect.y * reuse_transform[0] + reuse_transform[2]
		w := probed.rect.w * reuse_transform[0]
		h := probed.rect.h * reuse_transform[0]
		outside_view :=
			x >= view_x + view_w || y >= view_y + view_h || x + w <= view_x || y + h <= view_y
		if outside_view do continue

		id := trace_id(render.frame_id(drawn_frame))
		traced_screen := trace_screen(id)
		if traced_screen == nil do continue

		offset_x := x + w / 2 - center_x
		offset_y := y + h / 2 - center_y
		distance := math.sqrt(offset_x * offset_x + offset_y * offset_y)
		counts.visible += 1

		if script.shot != "" {
			shot_line := fmt.tprintf(
				"shotrect\t%s\t%d\t%v\t%.1f\t%.1f\t%.1f\t%.1f\n",
				script.shot,
				id,
				probed.kind,
				x,
				y,
				w,
				h,
			)
			trace_write(shot_line)
		}

		#partial switch probed.kind {
		case .Dot:
			counts.dots += 1
		case .Flat:
			if traced_screen.ever {
				counts.regressed += 1
				if !traced_screen.flat {
					trace_write(
						fmt.tprintf(
							"lost\t%.3f\t%d\t%d\t%.1f\n",
							wall_ms(),
							trace.visit,
							id,
							distance,
						),
					)
				}
			} else {
				counts.never += 1
			}

			traced_screen.flat = true
			append(&trace.flat_distances, distance)
		case .Sharp, .Soft, .Live:
			if probed.kind == .Soft {
				counts.soft += 1
			} else {
				counts.sharp += 1
			}

			traced_screen.flat = false
			traced_screen.ever = true
			traced_screen.w = probed.rect.w / zoom
			traced_screen.h = probed.rect.h / zoom

			if traced_screen.visit != trace.visit {
				traced_screen.visit = trace.visit
				append(&trace.newly_drawn, Trace_New{id, distance, probed.kind})
			}
		}
	}

	if len(render.state.frames) < len(app.frames) {
		trace_gaps(view_x, view_y, view_w, view_h, pixel_ratio)
	}

	if len(trace.newly_drawn) > 0 do trace_firsts()
}

@(private = "file")
trace_gaps :: proc(view_x, view_y, view_w, view_h, pixel_ratio: f32) {
	zoom := render.state.camera.zoom * f64(pixel_ratio)
	for listed_frame in app.frames {
		traced_screen := trace_screen(listed_frame.id)
		if traced_screen == nil || !traced_screen.ever {
			continue
		}

		if render.frame_slot(frame_key(listed_frame.id)) >= 0 {
			continue
		}

		x := f32((listed_frame.x - render.state.camera.x) * zoom)
		y := f32((listed_frame.y - render.state.camera.y) * zoom)
		w := traced_screen.w * f32(zoom)
		h := traced_screen.h * f32(zoom)

		on_view := x < view_x + view_w && y < view_y + view_h && x + w > view_x && y + h > view_y
		if on_view {
			trace.tick.visible += 1
			trace.tick.regressed += 1
		}
	}
}

@(private = "file")
trace_firsts :: proc() {
	slice.sort(trace.flat_distances[:])

	new_distances := make([]f32, len(trace.newly_drawn), context.temp_allocator)
	for drawn, i in trace.newly_drawn {
		new_distances[i] = drawn.distance
	}
	slice.sort(new_distances)

	count_below :: proc(sorted: []f32, value: f32) -> int {
		low := 0
		high := len(sorted)
		for low < high {
			mid := (low + high) / 2
			if sorted[mid] < value {
				low = mid + 1
			} else {
				high = mid
			}
		}

		return low
	}

	now_ms := wall_ms()
	waiting := len(trace.flat_distances) + len(trace.newly_drawn)
	for drawn in trace.newly_drawn {
		rank :=
			count_below(trace.flat_distances[:], drawn.distance) +
			count_below(new_distances, drawn.distance)
		closer := count_below(trace.flat_distances[:], drawn.distance * TRACE_CLOSER)
		trace_write(
			fmt.tprintf(
				"first\t%.3f\t%d\t%d\t%.1f\t%d\t%d\t%d\t%v\n",
				now_ms,
				trace.visit,
				drawn.id,
				drawn.distance,
				rank,
				closer,
				waiting,
				drawn.kind,
			),
		)
	}
}

@(private = "file")
bit :: proc(on: bool) -> int {
	if on do return 1

	return 0
}

trace_tick :: proc(polled, step_ms, frame_ms, load_ms: f64, quiet: bool) {
	when !DESIGNOBO_TRACE {
		return
	}
	if trace_file == nil do return

	cpu_ms := f64(prof.thread_cpu_ns() - trace.cpu_ns) / 1e6
	defer trace.cpu_ns = prof.thread_cpu_ns()

	end := render.real_ms()
	wait := f64(render.probe.wait_us - trace.wait_us) / 1000
	trace.wait_us = render.probe.wait_us
	total := end - polled
	work := max(total - wait - trace.spent, 0)
	spent := trace.spent
	trace.spent = 0

	if !trace.meta_written {
		trace.meta_written = true
		trace_write(
			fmt.tprintf(
				"meta\t%.3f\t%.0f\t%.0f\t%.2f\n",
				1000 / render.sched.period,
				platform.state.w,
				platform.state.h,
				platform.state.density,
			),
		)
	}

	if trace.ticks % TRACE_PICTURE_EVERY == 0 {
		pictured := 0
		if app.screen == .Editor do pictured = render.probe_pictured()
		trace.pictured = pictured
	}

	trace.ticks += 1
	builds := render.probe.builds - trace.builds
	trace.builds = render.probe.builds

	counts := trace.tick
	editor_frames := 0
	if app.screen == .Editor {
		editor_frames = len(app.frames)
	}

	trace_write(
		fmt.tprintf(
			"tick\t%.3f\t%.3f\t%.3f\t%.3f\t%.3f\t%.3f\t%.3f\t%.3f\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%.3f\t%d\t%d\n",
			wall_ms() - (render.real_ms() - polled),
			work,
			wait,
			total,
			step_ms,
			frame_ms,
			load_ms,
			spent,
			counts.visible,
			counts.sharp,
			counts.soft,
			counts.never,
			counts.regressed,
			counts.dots,
			trace.pictured,
			editor_frames,
			bit(render.state.more_frames),
			bit(quiet),
			bit(render.state.zooming),
			bit(render.state.moving),
			builds,
			render.state.stats.instances,
			prof.footprint(),
			render.sched.spent,
			bit(render.sched.last_busy),
			render.state.stats.layer_moves,
		),
	)

	trace_write(fmt.tprintf("cpu\t%.3f\n", cpu_ms))

	gpu_ms := render.sched.gpu_ms
	trace_write(fmt.tprintf("gpu\t%.3f\t%.3f\n", wall_ms(), gpu_ms - trace.gpu_ms))
	trace.gpu_ms = gpu_ms

	if app.screen == .Editor {
		max_scale, max_magnification, drawn, over := render.live_mag_stats()
		trace_write(
			fmt.tprintf(
				"mag\t%.3f\t%.5f\t%.4f\t%.4f\t%d\t%d\n",
				wall_ms(),
				render.state.camera.zoom,
				max_scale,
				max_magnification,
				drawn,
				over,
			),
		)
	}

	main_thread_id := prof.thread_id()
	for zone in prof.take(context.temp_allocator) {
		if zone.thread_id != main_thread_id || work <= TRACE_ZONE_WORK {
			continue
		}

		zone_lines := strings.builder_make(0, 256, context.temp_allocator)
		for event in zone.events {
			ms := f64(event.duration) / 1e6
			if ms >= TRACE_ZONE_MS {
				fmt.sbprintf(&zone_lines, "zone\t%s\t%.3f\n", event.name, ms)
			}
		}

		trace_write(strings.to_string(zone_lines))
	}

	if len(trace.units) > 0 {
		unit_lines := strings.builder_make(0, len(trace.units) * 32, context.temp_allocator)
		for unit in trace.units {
			fmt.sbprintf(
				&unit_lines,
				"unit\t%s\t%.4f\t%d\n",
				dui.unit_kinds[unit.kind].name,
				unit.ms,
				unit.weight,
			)
		}

		trace_write(strings.to_string(unit_lines))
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
