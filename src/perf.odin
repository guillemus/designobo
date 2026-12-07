package designobo

import "app:db"
import "app:look"
import "app:platform"
import "app:prof"
import "app:render"
import "app:theme"
import "base:runtime"
import "core:fmt"
import "core:mem/virtual"
import "core:strings"
import "libs:dui"

PERF_HISTORY :: 120
PERF_REFRESH :: 0.25
PERF_GAP_MS :: 100

@(private = "file")
PERF_WINDOW_MS :: 1000

@(private = "file")
PERF_MIN_FPS_FRAMES :: 3

@(private = "file")
PERF_BUDGET_120_FPS_MS :: 8.33

@(private = "file")
PERF_BUDGET_60_FPS_MS :: 16.7

@(private = "file")
PERF_GRAPH_MAX_MS :: 33.4

@(private = "file")
PERF_PANEL_W :: 248

Perf_Sample :: struct {
	at:   f64,
	cpu:  f32,
	wait: f32,
}

Perf :: struct {
	visible:     bool,
	samples:     [PERF_HISTORY]Perf_Sample,
	next_sample: int,
	count:       int,
	shown_at:    f64,
	fps:         [32]u8,
	cpu:         [64]u8,
	ram:         [64]u8,
	scene:       [96]u8,
	fps_len:     int,
	cpu_len:     int,
	ram_len:     int,
	scene_len:   int,
	stats:       render.Stats,
}

perf: Perf

perf_load :: proc() {
	perf_pref := db.pref_get("perf", tick_alloc()) or_else ""
	perf.visible = perf_pref != ""
}

perf_keys :: proc() {
	if !take_key(.F, {.Ctrl}) {
		return
	}

	perf.visible = !perf.visible
	perf.shown_at = 0

	visible_pref := ""
	if perf.visible do visible_pref = "1"
	db_saved(db.pref_set("perf", visible_pref), "Can't save the perf overlay")
}

perf_frame :: proc(ms: f64) {
	wait := f32(render.state.stats.wait_us) / 1000
	sample := Perf_Sample {
		at   = render.real_ms(),
		cpu  = max(f32(ms) - wait, 0),
		wait = wait,
	}
	perf.samples[perf.next_sample] = sample

	perf.stats = render.state.stats
	perf.next_sample = (perf.next_sample + 1) % PERF_HISTORY
	perf.count = min(perf.count + 1, PERF_HISTORY)
}

perf_at :: proc(index: int) -> Perf_Sample {
	slot := (perf.next_sample - perf.count + index + PERF_HISTORY) % PERF_HISTORY
	return perf.samples[slot]
}

memory_lines :: proc(lines: ^[dynamic]render.Mem_Line, allocator: runtime.Allocator) {
	lines^ = make([dynamic]render.Mem_Line, allocator)
	render.memory_report(lines)

	add_arena_line :: proc(
		lines: ^[dynamic]render.Mem_Line,
		name: string,
		used_arena: ^virtual.Arena,
	) {
		append(lines, render.Mem_Line{"app", name, int(used_arena.total_used), 0})
	}

	add_arena_line(lines, "designs arena", &app.designs_arena)
	if app.views_arena != nil {
		add_arena_line(lines, "views arena", app.views_arena)
	}

	append(lines, render.Mem_Line{"process", "footprint", int(prof.footprint()), 0})

	for &line in lines {
		line.area = strings.clone(line.area, allocator)
		line.name = strings.clone(line.name, allocator)
	}
}

megabytes :: proc(bytes: u64) -> f64 {
	return f64(bytes) / (1 << 20)
}

thousands :: proc(buffer: []u8, count: u32) -> string {
	if count >= 10_000 {
		return fmt.bprintf(buffer, "%.0fk", f64(count) / 1000)
	}

	if count >= 1000 {
		return fmt.bprintf(buffer, "%.1fk", f64(count) / 1000)
	}

	return fmt.bprintf(buffer, "%d", count)
}

perf_refresh :: proc() {
	now_ms := render.real_ms()
	frame_count: f64
	active_ms: f64
	cpu_sum: f32
	cpu_max: f32
	recent_count := 0

	for i in 1 ..< perf.count {
		previous := perf_at(i - 1)
		sample := perf_at(i)
		if now_ms - sample.at > PERF_WINDOW_MS {
			continue
		}

		cpu_sum += sample.cpu
		cpu_max = max(cpu_max, sample.cpu)
		recent_count += 1

		if gap := sample.at - previous.at; gap <= PERF_GAP_MS {
			frame_count += 1
			active_ms += gap
		}
	}

	if frame_count >= PERF_MIN_FPS_FRAMES {
		perf.fps_len = len(fmt.bprintf(perf.fps[:], "%.0f", frame_count * 1000 / active_ms))
	} else {
		perf.fps_len = len(fmt.bprintf(perf.fps[:], "idle"))
	}

	if recent_count > 0 {
		cpu_average := cpu_sum / f32(recent_count)
		perf.cpu_len = len(
			fmt.bprintf(perf.cpu[:], "cpu %.1f ms · max %.1f", cpu_average, cpu_max),
		)
	} else {
		perf.cpu_len = len(fmt.bprintf(perf.cpu[:], "cpu —"))
	}

	footprint_mb := megabytes(prof.footprint())
	designs_mb := megabytes(u64(app.designs_arena.total_used))
	ram_text := fmt.bprintf(
		perf.ram[:],
		"RAM %.0f MB · designs %.0f MB",
		footprint_mb,
		designs_mb,
	)
	perf.ram_len = len(ram_text)

	nodes_buffer: [16]u8
	instances_buffer: [16]u8
	stats := perf.stats
	scene_text := fmt.bprintf(
		perf.scene[:],
		"%d frames · %s nodes · %s inst · %d draws",
		len(render.state.frames),
		thousands(nodes_buffer[:], stats.nodes_visited),
		thousands(instances_buffer[:], stats.instances),
		stats.draw_calls,
	)
	perf.scene_len = len(scene_text)
}

perf_overlay :: proc() {
	if !perf.visible do return

	if clock.time - perf.shown_at >= PERF_REFRESH || perf.shown_at == 0 {
		perf_refresh()
		perf.shown_at = clock.time
	}
	// Scripted runs refresh it only on frames they make, so idle settles.
	if !dui.scripted(dui_host.ui) do wake_in(PERF_REFRESH)

	area := Rect{0, 0, platform.state.w, platform.state.h}
	if app.screen == .Editor do area = canvas_rect()

	ui := dui_host.ui
	panel := dui.Box {
		position = .Absolute,
		offset = {area.x + area.w - 12 - PERF_PANEL_W, area.y + 64},
		width = dui.fixed(PERF_PANEL_W),
		padding = {left = 12, right = 12, top = 10, bottom = 10},
		gap = 4,
		radius = 8,
		fill = look.shade(theme.HUD, 235),
		border = theme.LINE,
		border_width = 1,
		shadow = {color = look.shade(theme.BLACK, 90), offset = {0, 6}, blur = 18},
	}
	if dui.column(ui, panel) {
		if dui.row(ui, {width = dui.grow(), gap = 5, align = .End}) {
			fps := string(perf.fps[:perf.fps_len])
			_ = dk_label(fps, {variant = .Title, weight = .Semibold, size = 22})
			if fps != "idle" {
				_ = dk_label("fps", {variant = .Label, tone = .Muted})
			}

			_ = dui.leaf(ui, {width = dui.grow()})
			_ = dk_label(string(perf.cpu[:perf.cpu_len]), {variant = .Label, tone = .Secondary})
		}

		draw_graph :: proc(graph: Rect, _: rawptr) {
			look.paint_rect(graph, look.shade(theme.WHITE, 8), 4)

			scale := graph.h / PERF_GRAPH_MAX_MS
			graph_bottom := graph.y + graph.h
			for budget_ms in ([2]f32{PERF_BUDGET_120_FPS_MS, PERF_BUDGET_60_FPS_MS}) {
				look.paint_hline(
					graph.x,
					graph.x + graph.w,
					graph_bottom - budget_ms * scale,
					look.shade(theme.WHITE, 28),
				)
			}

			bar_w := graph.w / PERF_HISTORY
			for i in 0 ..< perf.count {
				sample := perf_at(i)
				bar_h := min(max(sample.cpu * scale, 1), graph.h)

				color := theme.DANGER
				if sample.cpu <= PERF_BUDGET_120_FPS_MS {
					color = theme.SUCCESS
				} else if sample.cpu <= PERF_BUDGET_60_FPS_MS {
					color = theme.WARNING
				}

				bar_x := graph.x + graph.w - f32(perf.count - i) * bar_w
				bar := Rect{bar_x, graph_bottom - bar_h, max(bar_w - 0.5, 0.5), bar_h}
				look.paint_rect(bar, color)
			}
		}
		_ = dk_host({width = dui.grow(), height = dui.fixed(44)}, draw_graph)

		_ = dk_label(string(perf.ram[:perf.ram_len]), {variant = .Label, tone = .Secondary})
		_ = dk_label(string(perf.scene[:perf.scene_len]), {variant = .Label, tone = .Muted})
	}
}
