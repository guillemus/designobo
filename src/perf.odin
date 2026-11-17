package designobo

import "core:fmt"
import "core:os"
import "core:sys/darwin"
import "core:sys/posix"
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
	dev:        bool,
	on:         bool,
	samples:    [PERF_HISTORY]Perf_Sample,
	head:       int,
	count:      int,
	shown_at:   f64,
	fps:        [32]u8,
	cpu:        [64]u8,
	ram:        [64]u8,
	scene:      [96]u8,
	fps_len:    int,
	cpu_len:    int,
	ram_len:    int,
	scene_len:  int,
	stats:      r.Stats,
}

perf: Perf

perf_load :: proc() {
	perf.dev = os.get_env("DESIGNOBO_DEV", context.temp_allocator) != ""
	perf.on = perf.dev && pref_get("perf", frame_alloc()) != ""
}

perf_keys :: proc() {
	if !perf.dev || !key(sdl.K_F, {.Ctrl}) do return
	perf.on = !perf.on
	perf.shown_at = 0
	pref_set("perf", perf.on ? "1" : "")
}

perf_frame :: proc(ms: f64) {
	if !perf.dev do return
	wait := f32(r.st.stats.wait_us) / 1000
	perf.samples[perf.head] = {r.real_ms(), max(f32(ms) - wait, 0), wait}
	perf.stats = r.st.stats
	perf.head = (perf.head + 1) % PERF_HISTORY
	perf.count = min(perf.count + 1, PERF_HISTORY)
}

perf_at :: proc(i: int) -> Perf_Sample {
	return perf.samples[(perf.head - perf.count + i + PERF_HISTORY) % PERF_HISTORY]
}

memory_footprint :: proc() -> u64 {
	info: darwin.rusage_info_v0
	if darwin.proc_pid_rusage(posix.getpid(), .V0, &info) != 0 do return 0
	return info.ri_phys_footprint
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
			mb(memory_footprint()),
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

	shadow(a, 8, {0, 6}, 18, rgb(0x000000, 90))
	rrect(a, 8, rgb(0x111214, 235))
	stroke(a, 8, 1, LINE)

	x := a.x + 12
	fps := string(perf.fps[:perf.fps_len])
	w := text(x, a.y + 30, fps, 22, TEXT, .Semibold)
	if fps != "idle" do text(x + w + 5, a.y + 30, "fps", SMALL, MUTED)
	cpu := string(perf.cpu[:perf.cpu_len])
	text(a.x + a.w - 12 - measure(cpu, SMALL), a.y + 28, cpu, SMALL, TEXT2)

	g := Rect{x, a.y + 40, W - 24, G}
	rrect(g, 4, rgb(0xffffff, 8))
	scale := g.h / 33.4
	for ms in ([2]f32{8.33, 16.7}) do hline(g.x, g.x + g.w, g.y + g.h - ms * scale, rgb(0xffffff, 28))

	bar := g.w / PERF_HISTORY
	for i in 0 ..< perf.count {
		s := perf_at(i)
		h := min(max(s.cpu * scale, 1), g.h)
		color := s.cpu <= 8.33 ? rgb(0x4ade80) : s.cpu <= 16.7 ? WARNING : DANGER
		bx := g.x + g.w - f32(perf.count - i) * bar
		rect({bx, g.y + g.h - h, max(bar - 0.5, 0.5), h}, color)
	}

	text(x, a.y + 102, string(perf.ram[:perf.ram_len]), SMALL, TEXT2)
	text(x, a.y + 120, string(perf.scene[:perf.scene_len]), SMALL, MUTED)
}
