package designobo

import "base:runtime"
import "core:fmt"
import "core:mem/virtual"
import "core:strings"
import "db"
import "prof"
import r "render"
import sdl "vendor:sdl3"

PERF_HISTORY :: 120
PERF_REFRESH :: 0.25
PERF_GAP_MS :: 100

Perf_Sample :: struct {
	at:   f64,
	cpu:  f32,
	wait: f32,
}

Perf :: struct {
	on:        bool,
	samples:   [PERF_HISTORY]Perf_Sample,
	head:      int,
	count:     int,
	shown_at:  f64,
	fps:       [32]u8,
	cpu:       [64]u8,
	ram:       [64]u8,
	scene:     [96]u8,
	fps_len:   int,
	cpu_len:   int,
	ram_len:   int,
	scene_len: int,
	stats:     r.Stats,
}

perf: Perf

perf_load :: proc() {
	perf.on = db.pref_get("perf", frame_alloc()) != ""
}

perf_keys :: proc() {
	if !key(sdl.K_F, {.Ctrl}) do return
	perf.on = !perf.on
	perf.shown_at = 0
	pref_set("perf", perf.on ? "1" : "")
}

perf_frame :: proc(ms: f64) {
	wait := f32(r.st.stats.wait_us) / 1000
	perf.samples[perf.head] = {r.real_ms(), max(f32(ms) - wait, 0), wait}
	perf.stats = r.st.stats
	perf.head = (perf.head + 1) % PERF_HISTORY
	perf.count = min(perf.count + 1, PERF_HISTORY)
}

perf_at :: proc(i: int) -> Perf_Sample {
	return perf.samples[(perf.head - perf.count + i + PERF_HISTORY) % PERF_HISTORY]
}

memory_lines :: proc(lines: ^[dynamic]r.Mem_Line, allocator: runtime.Allocator) {
	lines^ = make([dynamic]r.Mem_Line, allocator)
	r.memory_report(lines)
	arena :: proc(lines: ^[dynamic]r.Mem_Line, name: string, a: ^virtual.Arena) {
		append(lines, r.Mem_Line{"app", name, int(a.total_used), 0})
	}
	arena(lines, "designs arena", &app.designs_arena)
	if app.views_arena != nil do arena(lines, "views arena", app.views_arena)
	arena(lines, "states arena", &app.states_arena)
	arena(lines, "shown arena", &app.shown_arena)
	arena(lines, "comments arena", &app.comments_arena)
	append(lines, r.Mem_Line{"process", "footprint", int(prof.footprint()), 0})
	for &l in lines {
		l.area = strings.clone(l.area, allocator)
		l.name = strings.clone(l.name, allocator)
	}
}

mb :: proc(bytes: u64) -> f64 {
	return f64(bytes) / (1 << 20)
}

thousands :: proc(buf: []u8, n: u32) -> string {
	if n >= 10_000 do return fmt.bprintf(buf, "%.0fk", f64(n) / 1000)
	if n >= 1000 do return fmt.bprintf(buf, "%.1fk", f64(n) / 1000)
	return fmt.bprintf(buf, "%d", n)
}

perf_refresh :: proc() {
	now_ms := r.real_ms()
	frames, active: f64
	cpu_sum, cpu_max: f32
	recent := 0

	for i in 1 ..< perf.count {
		a, b := perf_at(i - 1), perf_at(i)
		if now_ms - b.at > 1000 do continue
		cpu_sum += b.cpu
		cpu_max = max(cpu_max, b.cpu)
		recent += 1
		if gap := b.at - a.at; gap <= PERF_GAP_MS {
			frames += 1
			active += gap
		}
	}

	if frames >= 3 {
		perf.fps_len = len(fmt.bprintf(perf.fps[:], "%.0f", frames * 1000 / active))
	} else {
		perf.fps_len = len(fmt.bprintf(perf.fps[:], "idle"))
	}

	if recent > 0 {
		perf.cpu_len = len(fmt.bprintf(perf.cpu[:], "cpu %.1f ms · max %.1f", cpu_sum / f32(recent), cpu_max))
	} else {
		perf.cpu_len = len(fmt.bprintf(perf.cpu[:], "cpu —"))
	}

	perf.ram_len = len(
		fmt.bprintf(
			perf.ram[:],
			"RAM %.0f MB · designs %.0f MB",
			mb(prof.footprint()),
			mb(u64(app.designs_arena.total_used)),
		),
	)

	nodes, inst: [16]u8
	s := perf.stats
	perf.scene_len = len(
		fmt.bprintf(
			perf.scene[:],
			"%d frames · %s nodes · %s inst · %d draws",
			len(r.st.frames),
			thousands(nodes[:], s.nodes_visited),
			thousands(inst[:], s.instances),
			s.draw_calls,
		),
	)
}

perf_overlay :: proc() {
	if !perf.on do return

	if ui.t - perf.shown_at >= PERF_REFRESH || perf.shown_at == 0 {
		perf_refresh()
		perf.shown_at = ui.t
	}
	wake_in(PERF_REFRESH)

	W :: 248
	G :: 44
	area := app.screen == .Editor ? canvas_rect() : Rect{0, 0, plat.w, plat.h}
	a := Rect{area.x + area.w - W - 12, area.y + 64, W, 132}

	shadow(a, 8, {0, 6}, 18, shade(BLACK, 90))
	rrect(a, 8, shade(HUD, 235))
	stroke(a, 8, 1, LINE)

	x := a.x + 12
	fps := string(perf.fps[:perf.fps_len])
	w := text(x, a.y + 30, fps, 22, TEXT, .Semibold)
	if fps != "idle" do text(x + w + 5, a.y + 30, "fps", SMALL, MUTED)
	cpu := string(perf.cpu[:perf.cpu_len])
	text(a.x + a.w - 12 - measure(cpu, SMALL), a.y + 28, cpu, SMALL, TEXT2)

	g := Rect{x, a.y + 40, W - 24, G}
	rrect(g, 4, shade(WHITE, 8))
	scale := g.h / 33.4
	for ms in ([2]f32{8.33, 16.7}) do hline(g.x, g.x + g.w, g.y + g.h - ms * scale, shade(WHITE, 28))

	bar := g.w / PERF_HISTORY
	for i in 0 ..< perf.count {
		s := perf_at(i)
		h := min(max(s.cpu * scale, 1), g.h)
		color := s.cpu <= 8.33 ? SUCCESS : s.cpu <= 16.7 ? WARNING : DANGER
		bx := g.x + g.w - f32(perf.count - i) * bar
		rect({bx, g.y + g.h - h, max(bar - 0.5, 0.5), h}, color)
	}

	text(x, a.y + 102, string(perf.ram[:perf.ram_len]), SMALL, TEXT2)
	text(x, a.y + 120, string(perf.scene[:perf.scene_len]), SMALL, MUTED)
}
