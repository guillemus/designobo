package designobo

import "base:intrinsics"
import "base:runtime"
import "core:c"
import "core:c/libc"
import "core:fmt"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strings"
import "core:sync"
import "core:sys/posix"
import "core:thread"
import "core:time"
import r "render"
import sdl "vendor:sdl3"

REC_ROOT :: "/tmp/designobo/perf-traces"
REC_FPS :: 30
REC_MAX_W :: 1920
REC_SAMPLE_MS :: 50
REC_THREADS :: 48
REC_SLOW :: 12
REC_STILLS :: 6

Rec_State :: enum u8 {
	Off,
	On,
	Saving,
}

Rec_Frame :: struct {
	t:       f64,
	step_ms: f32,
	ms:      f32,
	wait_ms: f32,
	mouse:   [2]f32,
	down:    bool,
	screen:  Screen,
	stats:   r.Stats,
}

Rec_Input_Kind :: enum u8 {
	Key,
	Text,
	Click,
	Release,
	Right_Click,
	Middle_Click,
	Nav,
	Wheel,
	Pinch,
	Resize,
	Screen,
}

Rec_Input :: struct {
	t:    f64,
	kind: Rec_Input_Kind,
	pos:  [2]f32,
	val:  [2]f32,
	text: string,
}

Rec_Thread :: struct {
	id:     u64,
	cpu_ns: u64,
}

Rec_Sample :: struct {
	t:         f64,
	footprint: u64,
	cpu_us:    i64,
	metal:     u64,
	gpu:       [3]i32,
	gpu_mem:   u64,
	threads:   [REC_THREADS]Rec_Thread,
	n_threads: int,
}

Session :: struct {
	arena:     virtual.Arena,
	dir:       string,
	stamp:     string,
	t0:        f64,
	t0_ns:     u64,
	t1:        f64,
	main_tid:  u64,
	density:   f32,
	size:      [2]f32,
	frames:    [dynamic]Rec_Frame,
	inputs:    [dynamic]Rec_Input,
	mem_start: [dynamic]r.Mem_Line,
	mem_end:   [dynamic]r.Mem_Line,
	screen:    Screen,
	project:   i64,
	sampling:  bool,
	sampler:   ^thread.Thread,
	samples:   [dynamic]Rec_Sample,
	names:     map[u64]string,
	ffmpeg:    ^libc.FILE,
	vw, vh:    u32,
	vscale:    f32,
	bgra:      bool,
	vmu:       sync.Mutex,
	vbuf:      [3][]u8,
	vmouse:    [3][3]f32,
	back:      int,
	mid:       int,
	front:     int,
	fresh:     bool,
	recording: bool,
	vthread:   ^thread.Thread,
	vframes:   int,
	vgot:      int,
	cpu:       os.Process,
	cpu_ok:    bool,
	finisher:  ^thread.Thread,
	finished:  bool,
}

Recorder :: struct {
	enabled: bool,
	state:   Rec_State,
	s:       ^Session,
}

rec: Recorder

rec_init :: proc() {
	r.thread_label("main")
	rec.enabled = os.get_env("DESIGNOBO_DEV", context.temp_allocator) != ""
}

rec_update :: proc() {
	if !rec.enabled do return
	if rec.state == .Saving && rec.s != nil && intrinsics.atomic_load(&rec.s.finished) do rec_done()
	if key(sdl.K_R, {.Ctrl, .Cmd}) {
		switch rec.state {
		case .Off:
			rec_start()
		case .On:
			rec_stop()
		case .Saving:
			toast("Still saving the last perf trace")
		}
	}
}

rec_quit :: proc() {
	if rec.state == .On do rec_stop()
	if rec.state == .Saving && rec.s != nil {
		fmt.println("designobo: saving the perf trace…")
		thread.join(rec.s.finisher)
		rec_done()
	}
}

@(private = "file")
rec_done :: proc() {
	s := rec.s
	thread.join(s.finisher)
	thread.destroy(s.finisher)
	fmt.printfln("designobo: perf trace in %s", s.dir)
	clipboard_set(
		tprintf("Here's a performance recording of the designobo desktop app, start with its report.md: %s", s.dir),
	)
	toast(tprintf("Perf recording saved to %s, copied to clipboard", s.dir))
	virtual.arena_destroy(&s.arena)
	free(s, runtime.heap_allocator())
	rec.s = nil
	rec.state = .Off
}

@(private = "file")
rec_start :: proc() {
	if r.video.on {
		toast("Can't record a perf trace while a script records")
		return
	}
	s := new(Session, runtime.heap_allocator())
	_ = virtual.arena_init_growing(&s.arena)
	context.allocator = virtual.arena_allocator(&s.arena)

	now := libc.time(nil)
	buf: [64]u8
	n := libc.strftime(raw_data(buf[:]), len(buf), "%Y-%m-%d_%H-%M-%S", libc.localtime(&now))
	s.stamp = strings.clone(string(buf[:n]))
	s.dir = fmt.aprintf("%s/%s", REC_ROOT, s.stamp)
	for i := 2; os.exists(s.dir); i += 1 {
		s.stamp = fmt.aprintf("%s-%d", string(buf[:n]), i)
		s.dir = fmt.aprintf("%s/%s", REC_ROOT, s.stamp)
	}
	if err := os.make_directory_all(s.dir); err != nil {
		toast(tprintf("Can't record a perf trace: %v", err))
		virtual.arena_destroy(&s.arena)
		free(s, runtime.heap_allocator())
		return
	}

	s.t0_ns = u64(sdl.GetTicksNS())
	s.t0 = f64(s.t0_ns) / 1e6
	s.main_tid = r.thread_id()
	s.density = plat.density
	s.size = {plat.w, plat.h}
	s.screen = app.screen
	s.project = app.project.id
	s.frames = make([dynamic]Rec_Frame, 0, 4096)
	s.inputs = make([dynamic]Rec_Input, 0, 1024)
	s.samples = make([dynamic]Rec_Sample, 0, 1024)
	memory_lines(&s.mem_start, context.allocator)
	rec.s = s
	rec.state = .On

	r.prof_start()

	w, h, bgra := r.video_start(REC_MAX_W, rec_sink)
	s.vw, s.vh, s.bgra, s.vscale = w, h, bgra, r.video.scale
	for &b in s.vbuf do b = make([]u8, w * h * 4)
	s.back, s.mid, s.front = 0, 1, 2
	posix.signal(.SIGPIPE, auto_cast posix.SIG_IGN)
	cmd := fmt.ctprintf(
		"ffmpeg -loglevel error -y -f rawvideo -pix_fmt %s -s %dx%d -framerate %d -i - -c:v h264_videotoolbox -b:v 10M -g %d -pix_fmt yuv420p '%s/video.mp4'",
		bgra ? "bgra" : "rgba",
		w,
		h,
		REC_FPS,
		REC_FPS * 2,
		s.dir,
	)
	s.ffmpeg = (^libc.FILE)(posix.popen(cmd, "w"))
	s.recording = true
	s.vthread = thread.create(rec_video)
	s.vthread.data = s
	thread.start(s.vthread)

	s.sampling = true
	s.sampler = thread.create(rec_sampler)
	s.sampler.data = s
	thread.start(s.sampler)

	p, err := os.process_start(
		{
			command = {
				"/usr/bin/sample",
				fmt.tprint(posix.getpid()),
				"3600",
				"1",
				"-mayDie",
				"-file",
				fmt.tprintf("%s/sample.txt", s.dir),
			},
		},
	)
	s.cpu, s.cpu_ok = p, err == nil

	fmt.printfln("designobo: recording a perf trace into %s", s.dir)
}

@(private = "file")
rec_stop :: proc() {
	s := rec.s
	context.allocator = virtual.arena_allocator(&s.arena)
	s.t1 = r.real_ms() - s.t0
	r.prof_stop()
	r.video_stop()
	if s.cpu_ok do posix.kill(posix.pid_t(s.cpu.pid), .SIGINT)
	memory_lines(&s.mem_end, context.allocator)
	intrinsics.atomic_store(&s.recording, false)
	intrinsics.atomic_store(&s.sampling, false)
	rec.state = .Saving
	s.finisher = thread.create(rec_finish)
	s.finisher.data = s
	thread.start(s.finisher)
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
	append(lines, r.Mem_Line{"process", "footprint", int(memory_footprint()), 0})
	for &l in lines {
		l.area = strings.clone(l.area, allocator)
		l.name = strings.clone(l.name, allocator)
	}
}

rec_frame :: proc(t_step, step_ms, frame_ms: f64) {
	s := rec.s
	if rec.state != .On || s == nil || t_step < s.t0 do return
	context.allocator = virtual.arena_allocator(&s.arena)
	st := r.st.stats
	t := t_step - s.t0

	append(
		&s.frames,
		Rec_Frame {
			t = t,
			step_ms = f32(step_ms),
			ms = f32(frame_ms),
			wait_ms = f32(st.wait_us) / 1000,
			mouse = plat.mouse,
			down = plat.down,
			screen = app.screen,
			stats = st,
		},
	)
}

rec_inputs :: proc(t_step: f64) {
	s := rec.s
	if rec.state != .On || s == nil || t_step < s.t0 do return
	context.allocator = virtual.arena_allocator(&s.arena)
	t := t_step - s.t0

	input :: proc(s: ^Session, t: f64, kind: Rec_Input_Kind, text := "", val := [2]f32{}) {
		append(&s.inputs, Rec_Input{t = t, kind = kind, pos = plat.mouse, val = val, text = strings.clone(text)})
	}

	for e in plat.events {
		switch e.kind {
		case .Key:
			if e.repeat do continue
			input(s, t, .Key, key_label(e.key, e.mods))
		case .Text:
			input(s, t, .Text, e.text)
		}
	}
	if plat.pressed do input(s, t, .Click, "", {f32(plat.clicks), 0})
	if plat.released do input(s, t, .Release)
	if plat.rpressed do input(s, t, .Right_Click)
	if plat.mpressed do input(s, t, .Middle_Click)
	if plat.nav != 0 do input(s, t, .Nav, plat.nav < 0 ? "back" : "forward")
	if plat.wheel != {} do input(s, t, .Wheel, "", plat.wheel)
	if plat.pinch != 1 do input(s, t, .Pinch, "", {plat.pinch, 0})
	if plat.resized do input(s, t, .Resize, "", {plat.w, plat.h})
	if app.screen != s.screen || app.project.id != s.project {
		s.screen, s.project = app.screen, app.project.id
		input(s, t, .Screen, app.screen == .Editor ? tprintf("editor: %s", app.project.name) : "dashboard")
	}
}

@(private = "file")
key_label :: proc(k: sdl.Keycode, mods: Mods) -> string {
	b := strings.builder_make(context.temp_allocator)
	if .Ctrl in mods do strings.write_string(&b, "Ctrl+")
	if .Alt in mods do strings.write_string(&b, "Alt+")
	if .Shift in mods do strings.write_string(&b, "Shift+")
	if .Cmd in mods do strings.write_string(&b, "Cmd+")
	strings.write_string(&b, string(sdl.GetKeyName(k)))
	return strings.to_string(b)
}

rec_timeout :: proc() -> f64 {
	if rec.state != .On do return -1
	return r.video_tick(false)
}

rec_idle :: proc() {
	if rec.state == .On do _ = r.video_tick(true)
}

rec_overlay :: proc() {
	if rec.state == .Off do return
	r.video.mouse = {plat.mouse.x, plat.mouse.y, plat.down ? 1 : 0}

	label := rec.state == .On ? "Recording perf" : "Saving perf trace…"
	w := measure(label, SMALL, .Medium) + 34
	a := Rect{plat.w - w - 12, 10, w, 24}
	shadow(a, 12, {0, 4}, 12, rgb(0x000000, 80))
	rrect(a, 12, rgb(0x111214, 235))
	stroke(a, 12, 1, LINE)
	dot := rec.state == .On ? rgb(0xef4444) : WARNING
	rrect({a.x + 11, a.y + 8, 8, 8}, 4, dot)
	mid_text(a.x + 25, a.y + 12, label, SMALL, TEXT, .Medium)
}

@(private = "file")
rec_sink :: proc(px: []u8, at: u64, mouse: [3]f32) {
	s := rec.s
	if s == nil do return
	r.zone("video copy")
	copy(s.vbuf[s.back], px)
	s.vmouse[s.back] = mouse
	sync.mutex_lock(&s.vmu)
	s.back, s.mid = s.mid, s.back
	s.fresh = true
	s.vgot += 1
	sync.mutex_unlock(&s.vmu)
}

@(private = "file")
rec_video :: proc(t: ^thread.Thread) {
	s := (^Session)(t.data)
	r.thread_label("perf video")
	n: u64 = 0
	backlog := 0
	have := false

	tick :: proc(s: ^Session, have: ^bool) {
		sync.mutex_lock(&s.vmu)
		if s.fresh {
			s.front, s.mid = s.mid, s.front
			s.fresh = false
			have^ = true
			draw_cursor(s, s.vbuf[s.front], s.vmouse[s.front])
		}
		sync.mutex_unlock(&s.vmu)
	}

	write :: proc(s: ^Session, times: int) {
		if s.ffmpeg == nil do return
		b := s.vbuf[s.front]
		for _ in 0 ..< times {
			if libc.fwrite(raw_data(b), 1, uint(len(b)), s.ffmpeg) != uint(len(b)) do return
			s.vframes += 1
		}
	}

	for intrinsics.atomic_load(&s.recording) {
		due := s.t0_ns + n * r.VIDEO_PERIOD_NS
		now := u64(sdl.GetTicksNS())
		if now < due {
			time.sleep(time.Duration(due - now))
			continue
		}
		tick(s, &have)
		n += 1
		if !have {
			backlog += 1
			continue
		}
		write(s, backlog + 1)
		backlog = 0
	}

	end := s.t0_ns + u64(max(s.t1, 0) * 1e6)
	for s.t0_ns + n * r.VIDEO_PERIOD_NS <= end {
		tick(s, &have)
		n += 1
		if !have {
			backlog += 1
			continue
		}
		write(s, backlog + 1)
		backlog = 0
	}
}

@(private = "file")
draw_cursor :: proc(s: ^Session, px: []u8, mouse: [3]f32) {
	k := s.density * s.vscale
	cx, cy := mouse.x * k, mouse.y * k
	R :: 7
	w, h := int(s.vw), int(s.vh)
	fill := mouse.z > 0 ? [3]u8{0xef, 0x44, 0x44} : [3]u8{255, 255, 255}
	for y in int(cy) - R ..= int(cy) + R {
		if y < 0 || y >= h do continue
		for x in int(cx) - R ..= int(cx) + R {
			if x < 0 || x >= w do continue
			dx, dy := f32(x) + 0.5 - cx, f32(y) + 0.5 - cy
			d := dx * dx + dy * dy
			if d > R * R do continue
			c := d > (R - 2) * (R - 2) ? [3]u8{0, 0, 0} : fill
			p := px[(y * w + x) * 4:][:4]
			if s.bgra do p[0], p[1], p[2] = c[2], c[1], c[0]
			else do p[0], p[1], p[2] = c[0], c[1], c[2]
			p[3] = 255
		}
	}
}

foreign import iokit "system:IOKit.framework"
foreign import corefoundation "system:CoreFoundation.framework"
foreign import mach "system:System"

@(private = "file")
foreign iokit {
	IOServiceMatching :: proc(name: cstring) -> rawptr ---
	IOServiceGetMatchingService :: proc(port: u32, matching: rawptr) -> u32 ---
	IORegistryEntryCreateCFProperty :: proc(entry: u32, key: rawptr, allocator: rawptr, options: u32) -> rawptr ---
}

@(private = "file")
foreign corefoundation {
	CFStringCreateWithCString :: proc(alloc: rawptr, s: cstring, encoding: u32) -> rawptr ---
	CFDictionaryGetValue :: proc(d: rawptr, key: rawptr) -> rawptr ---
	CFRelease :: proc(o: rawptr) ---
	CFNumberGetValue :: proc(num: rawptr, type: c.long, value: rawptr) -> b8 ---
}

@(private = "file")
foreign mach {
	mach_task_self_: u32
	task_threads :: proc(task: u32, list: ^[^]u32, count: ^u32) -> i32 ---
	thread_info :: proc(th: u32, flavor: u32, info: rawptr, count: ^u32) -> i32 ---
	mach_port_deallocate :: proc(task: u32, name: u32) -> i32 ---
	vm_deallocate :: proc(task: u32, addr: uintptr, size: uintptr) -> i32 ---
}

@(private = "file")
Thread_Identifier_Info :: struct {
	thread_id:      u64,
	thread_handle:  u64,
	dispatch_qaddr: u64,
}

@(private = "file")
Thread_Extended_Info :: struct {
	user_time:   u64,
	system_time: u64,
	cpu_usage:   i32,
	policy:      i32,
	run_state:   i32,
	flags:       i32,
	sleep_time:  i32,
	curpri:      i32,
	priority:    i32,
	maxpriority: i32,
	name:        [64]u8,
}

@(private = "file")
Gpu_Stats :: struct {
	service: u32,
	perf:    rawptr,
	keys:    [4]rawptr,
}

@(private = "file")
gpu_stats_open :: proc() -> Gpu_Stats {
	g: Gpu_Stats
	UTF8 :: 0x08000100
	g.service = IOServiceGetMatchingService(0, IOServiceMatching("IOAccelerator"))
	g.perf = CFStringCreateWithCString(nil, "PerformanceStatistics", UTF8)
	g.keys = {
		CFStringCreateWithCString(nil, "Device Utilization %", UTF8),
		CFStringCreateWithCString(nil, "Renderer Utilization %", UTF8),
		CFStringCreateWithCString(nil, "Tiler Utilization %", UTF8),
		CFStringCreateWithCString(nil, "In use system memory", UTF8),
	}
	return g
}

@(private = "file")
gpu_stats_read :: proc(g: ^Gpu_Stats, smp: ^Rec_Sample) {
	if g.service == 0 do return
	d := IORegistryEntryCreateCFProperty(g.service, g.perf, nil, 0)
	if d == nil do return
	defer CFRelease(d)
	SINT64 :: 4
	for k, i in g.keys {
		v: i64
		n := CFDictionaryGetValue(d, k)
		if n == nil || !CFNumberGetValue(n, SINT64, &v) do continue
		if i < 3 do smp.gpu[i] = i32(v)
		else do smp.gpu_mem = u64(v)
	}
}

@(private = "file")
threads_read :: proc(s: ^Session, smp: ^Rec_Sample) {
	list: [^]u32
	count: u32
	task := mach_task_self_
	if task_threads(task, &list, &count) != 0 do return
	for i in 0 ..< int(count) {
		th := list[i]
		defer mach_port_deallocate(task, th)
		if smp.n_threads >= REC_THREADS do continue
		id: Thread_Identifier_Info
		n := u32(size_of(id) / 4)
		if thread_info(th, 4, &id, &n) != 0 do continue
		ext: Thread_Extended_Info
		n = u32(size_of(ext) / 4)
		if thread_info(th, 5, &ext, &n) != 0 do continue
		smp.threads[smp.n_threads] = {id.thread_id, ext.user_time + ext.system_time}
		smp.n_threads += 1
		if id.thread_id not_in s.names {
			name := string(cstring(raw_data(ext.name[:])))
			s.names[id.thread_id] = strings.clone(name)
		}
	}
	vm_deallocate(task, uintptr(list), uintptr(count) * size_of(u32))
}

@(private = "file")
rec_sampler :: proc(t: ^thread.Thread) {
	s := (^Session)(t.data)
	r.thread_label("perf sampler")
	context.allocator = virtual.arena_allocator(&s.arena)
	s.names = make(map[u64]string)
	g := gpu_stats_open()

	for intrinsics.atomic_load(&s.sampling) {
		smp: Rec_Sample
		smp.t = r.real_ms() - s.t0
		smp.footprint = memory_footprint()
		ru: posix.rusage
		if posix.getrusage(.SELF, &ru) == .OK {
			smp.cpu_us =
				i64(ru.ru_utime.tv_sec) * 1_000_000 +
				i64(ru.ru_utime.tv_usec) +
				i64(ru.ru_stime.tv_sec) * 1_000_000 +
				i64(ru.ru_stime.tv_usec)
		}
		smp.metal = u64(r.gpu_allocated())
		gpu_stats_read(&g, &smp)
		threads_read(s, &smp)
		append(&s.samples, smp)
		time.sleep(REC_SAMPLE_MS * time.Millisecond)
	}
}

@(private = "file")
rec_finish :: proc(t: ^thread.Thread) {
	s := (^Session)(t.data)
	r.thread_label("perf save")
	context.allocator = virtual.arena_allocator(&s.arena)
	context.temp_allocator = context.allocator

	thread.join(s.vthread)
	thread.destroy(s.vthread)
	thread.join(s.sampler)
	thread.destroy(s.sampler)
	if s.ffmpeg != nil do posix.pclose((^posix.FILE)(s.ffmpeg))

	zones := r.prof_take()
	video := fmt.tprintf("%s/video.mp4", s.dir)
	has_video := os.exists(video)

	write_frames(s)
	write_inputs(s)
	write_resources(s)
	write_trace(s, zones)
	write_memory(s)

	slow := slowest(s)
	stills: [dynamic]string
	if has_video {
		libc.system(
			fmt.ctprintf(
				"ffmpeg -loglevel error -y -i '%s' -vf \"select=not(mod(n\\,%d)),scale=640:-2,tile=4x3\" -frames:v 1 -fps_mode vfr '%s/sheet.png'",
				video,
				max(s.vframes / 12, 1),
				s.dir,
			),
		)
		for i in 0 ..< min(len(slow), REC_STILLS) {
			f := s.frames[slow[i]]
			at := frame_video_s(f)
			name := fmt.tprintf("slow-%d-%.2fs.png", i + 1, at)
			libc.system(
				fmt.ctprintf(
					"ffmpeg -loglevel error -y -ss %.3f -i '%s' -frames:v 1 '%s/%s'",
					min(at, max(f64(s.vframes) / REC_FPS - 0.04, 0)),
					video,
					s.dir,
					name,
				),
			)
			append(&stills, name)
		}
	}

	if s.cpu_ok {
		if _, err := os.process_wait(s.cpu, 120 * time.Second); err != nil {
			_ = os.process_kill(s.cpu)
			_, _ = os.process_wait(s.cpu)
		}
	}

	write_report(s, zones, slow, stills[:], has_video)

	latest: cstring = REC_ROOT + "/latest"
	posix.unlink(latest)
	posix.symlink(strings.clone_to_cstring(s.stamp), latest)

	intrinsics.atomic_store(&s.finished, true)
	wake := sdl.Event {
		type = .USER,
	}
	_ = sdl.PushEvent(&wake)
}

@(private = "file")
frame_video_s :: proc(f: Rec_Frame) -> f64 {
	return (f.t + f64(f.step_ms) + f64(f.ms)) / 1000
}

@(private = "file")
frame_work :: proc(f: Rec_Frame) -> f32 {
	return f.step_ms + f.ms - f.wait_ms
}

@(private = "file")
slowest :: proc(s: ^Session) -> []int {
	Ranked :: struct {
		i:    int,
		work: f32,
	}
	ranked := make([]Ranked, len(s.frames))
	for f, i in s.frames do ranked[i] = {i, frame_work(f)}
	slice.sort_by(ranked, proc(a, b: Ranked) -> bool {return a.work > b.work})
	out := make([]int, min(len(ranked), REC_SLOW))
	for &v, i in out do v = ranked[i].i
	return out
}

@(private = "file")
save :: proc(s: ^Session, name: string, b: ^strings.Builder) {
	_ = os.write_entire_file(fmt.tprintf("%s/%s", s.dir, name), b.buf[:])
}

@(private = "file")
write_frames :: proc(s: ^Session) {
	b := strings.builder_make()
	fmt.sbprintln(
		&b,
		"t_ms\tvideo_s\tstep_ms\tframe_ms\twork_ms\twait_ms\tscreen\tmouse_x\tmouse_y\tdown\tnodes_visited\tinstances\tdraw_calls\tglyphs_drawn\tglyphs_vector\tglyphs_rastered\tsvgs_rastered\traster_px\traster_us\tflush_us\tframes\tnodes\ttext_nodes\tscene_mb\tcache_mb\timage_mb\timages_evicted\tatlas_pages\tsvg_pages",
	)
	for f in s.frames {
		st := f.stats
		fmt.sbprintfln(
			&b,
			"%.2f\t%.3f\t%.3f\t%.3f\t%.3f\t%.3f\t%v\t%.0f\t%.0f\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%.1f\t%.1f\t%.1f\t%d\t%d\t%d",
			f.t,
			frame_video_s(f),
			f.step_ms,
			f.ms,
			frame_work(f),
			f.wait_ms,
			f.screen,
			f.mouse.x,
			f.mouse.y,
			int(f.down),
			st.nodes_visited,
			st.instances,
			st.draw_calls,
			st.glyphs_drawn,
			st.glyphs_vector,
			st.glyphs_rastered,
			st.svgs_rastered,
			st.raster_px,
			st.raster_us,
			st.flush_us,
			st.frames,
			st.nodes,
			st.text_nodes,
			mb(u64(st.scene_bytes)),
			mb(u64(st.cache_bytes)),
			mb(u64(st.image_bytes)),
			st.images_evicted,
			st.atlas_pages,
			st.svg_pages,
		)
	}
	save(s, "frames.tsv", &b)
}

@(private = "file")
input_text :: proc(e: Rec_Input) -> string {
	switch e.kind {
	case .Key, .Text, .Nav, .Screen:
		return e.text
	case .Click:
		return fmt.tprintf("%d click(s)", int(e.val.x))
	case .Wheel:
		return fmt.tprintf("dx %.1f dy %.1f", e.val.x, e.val.y)
	case .Pinch:
		return fmt.tprintf("scale %.3f", e.val.x)
	case .Resize:
		return fmt.tprintf("%.0fx%.0f", e.val.x, e.val.y)
	case .Release, .Right_Click, .Middle_Click:
	}
	return ""
}

@(private = "file")
write_inputs :: proc(s: ^Session) {
	b := strings.builder_make()
	fmt.sbprintln(&b, "t_ms\tvideo_s\tkind\tdetail\tx\ty")
	for e in s.inputs {
		fmt.sbprintfln(&b, "%.2f\t%.3f\t%v\t%s\t%.0f\t%.0f", e.t, e.t / 1000, e.kind, input_text(e), e.pos.x, e.pos.y)
	}
	save(s, "inputs.tsv", &b)
}

@(private = "file")
Thread_Total :: struct {
	id:    u64,
	name:  string,
	first: u64,
	last:  u64,
	peak:  f64,
}

@(private = "file")
thread_totals :: proc(s: ^Session) -> []Thread_Total {
	out: [dynamic]Thread_Total
	find :: proc(out: ^[dynamic]Thread_Total, id: u64) -> int {
		for t, i in out do if t.id == id do return i
		return -1
	}
	for &smp, si in s.samples {
		for th in smp.threads[:smp.n_threads] {
			i := find(&out, th.id)
			if i < 0 {
				append(&out, Thread_Total{id = th.id, name = s.names[th.id], first = th.cpu_ns, last = th.cpu_ns})
				i = len(out) - 1
			}
			t := &out[i]
			t.last = th.cpu_ns
			back := si
			for back > 0 && smp.t - s.samples[back - 1].t <= 1000 do back -= 1
			if back < si {
				prev := &s.samples[back]
				for pt in prev.threads[:prev.n_threads] {
					if pt.id == th.id {
						t.peak = max(t.peak, f64(th.cpu_ns - pt.cpu_ns) / 1e4 / (smp.t - prev.t))
					}
				}
			}
		}
	}
	slice.sort_by(out[:], proc(a, b: Thread_Total) -> bool {return a.last - a.first > b.last - b.first})
	for &t in out {
		if t.name == "" do t.name = fmt.tprintf("thread %d", t.id)
	}
	return out[:]
}

@(private = "file")
write_resources :: proc(s: ^Session) {
	b := strings.builder_make()
	fmt.sbprintln(
		&b,
		"t_ms\tfootprint_mb\tcpu_pct\tmetal_mb\tgpu_device_pct\tgpu_renderer_pct\tgpu_tiler_pct\tgpu_system_mem_mb",
	)
	for smp, i in s.samples {
		cpu: f64
		if i > 0 {
			p := s.samples[i - 1]
			cpu = f64(smp.cpu_us - p.cpu_us) / 10 / (smp.t - p.t)
		}
		fmt.sbprintfln(
			&b,
			"%.1f\t%.1f\t%.1f\t%.1f\t%d\t%d\t%d\t%.0f",
			smp.t,
			mb(smp.footprint),
			cpu,
			mb(smp.metal),
			smp.gpu[0],
			smp.gpu[1],
			smp.gpu[2],
			mb(smp.gpu_mem),
		)
	}
	save(s, "resources.tsv", &b)

	totals := thread_totals(s)
	strings.builder_reset(&b)
	strings.write_string(&b, "t_ms")
	busy := make([dynamic]Thread_Total)
	for t in totals do if t.last - t.first >= 1_000_000 do append(&busy, t)
	totals = busy[:]
	for t in totals do fmt.sbprintf(&b, "\t%s", t.name)
	strings.write_byte(&b, '\n')
	for &smp, i in s.samples {
		if i == 0 do continue
		p := &s.samples[i - 1]
		fmt.sbprintf(&b, "%.1f", smp.t)
		for t in totals {
			a, c: u64
			for th in p.threads[:p.n_threads] do if th.id == t.id do a = th.cpu_ns
			for th in smp.threads[:smp.n_threads] do if th.id == t.id do c = th.cpu_ns
			pct := a > 0 && c >= a ? f64(c - a) / 1e4 / (smp.t - p.t) : 0
			fmt.sbprintf(&b, "\t%.1f", pct)
		}
		strings.write_byte(&b, '\n')
	}
	save(s, "threads.tsv", &b)
}

@(private = "file")
json_str :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	for c in s {
		switch c {
		case '"':
			strings.write_string(b, "\\\"")
		case '\\':
			strings.write_string(b, "\\\\")
		case '\n':
			strings.write_string(b, "\\n")
		case 0 ..< 0x20:
			fmt.sbprintf(b, "\\u%04x", int(c))
		case:
			strings.write_rune(b, c)
		}
	}
	strings.write_byte(b, '"')
}

@(private = "file")
write_trace :: proc(s: ^Session, zones: []r.Zones) {
	b := strings.builder_make()
	strings.write_string(&b, "{\"displayTimeUnit\":\"ms\",\"traceEvents\":[\n")
	first := true
	sep :: proc(b: ^strings.Builder, first: ^bool) {
		if !first^ do strings.write_string(b, ",\n")
		first^ = false
	}

	for z in zones {
		sep(&b, &first)
		name := z.name != "" ? z.name : s.names[z.tid]
		if name == "" do name = fmt.tprintf("thread %d", z.tid)
		fmt.sbprintf(&b, "{{\"ph\":\"M\",\"name\":\"thread_name\",\"pid\":1,\"tid\":%d,\"args\":{{\"name\":", z.tid)
		json_str(&b, name)
		strings.write_string(&b, "}}")
		for e in z.events {
			if e.start < s.t0_ns do continue
			sep(&b, &first)
			fmt.sbprintf(&b, "{{\"ph\":\"X\",\"name\":")
			json_str(&b, e.name)
			fmt.sbprintf(
				&b,
				",\"pid\":1,\"tid\":%d,\"ts\":%.3f,\"dur\":%.3f}}",
				z.tid,
				f64(e.start - s.t0_ns) / 1000,
				f64(e.dur) / 1000,
			)
		}
	}

	for f in s.frames {
		sep(&b, &first)
		fmt.sbprintf(
			&b,
			"{{\"ph\":\"C\",\"name\":\"frame work ms\",\"pid\":1,\"ts\":%.3f,\"args\":{{\"work\":%.3f,\"wait\":%.3f}}}}",
			f.t * 1000,
			frame_work(f),
			f.wait_ms,
		)
	}

	for smp, i in s.samples {
		sep(&b, &first)
		fmt.sbprintf(
			&b,
			"{{\"ph\":\"C\",\"name\":\"memory MB\",\"pid\":1,\"ts\":%.3f,\"args\":{{\"footprint\":%.1f,\"metal\":%.1f}}}}",
			smp.t * 1000,
			mb(smp.footprint),
			mb(smp.metal),
		)
		sep(&b, &first)
		fmt.sbprintf(
			&b,
			"{{\"ph\":\"C\",\"name\":\"gpu %%\",\"pid\":1,\"ts\":%.3f,\"args\":{{\"device\":%d,\"renderer\":%d,\"tiler\":%d}}}}",
			smp.t * 1000,
			smp.gpu[0],
			smp.gpu[1],
			smp.gpu[2],
		)
		if i > 0 {
			p := s.samples[i - 1]
			sep(&b, &first)
			fmt.sbprintf(
				&b,
				"{{\"ph\":\"C\",\"name\":\"process cpu %%\",\"pid\":1,\"ts\":%.3f,\"args\":{{\"cpu\":%.1f}}}}",
				smp.t * 1000,
				f64(smp.cpu_us - p.cpu_us) / 10 / (smp.t - p.t),
			)
		}
	}

	for e in s.inputs {
		sep(&b, &first)
		strings.write_string(&b, "{\"ph\":\"i\",\"s\":\"g\",\"name\":")
		json_str(&b, fmt.tprintf("%v %s", e.kind, input_text(e)))
		fmt.sbprintf(&b, ",\"pid\":1,\"tid\":%d,\"ts\":%.3f}}", s.main_tid, e.t * 1000)
	}

	strings.write_string(&b, "\n]}\n")
	save(s, "trace.json", &b)
}

@(private = "file")
write_memory :: proc(s: ^Session) {
	b := strings.builder_make()
	fmt.sbprintfln(&b, "%-9s %-28s %10s %10s %10s %9s", "area", "what", "start MB", "end MB", "delta MB", "count")
	for l in s.mem_end {
		start := 0
		for m in s.mem_start do if m.area == l.area && m.name == l.name do start = m.bytes
		fmt.sbprintfln(
			&b,
			"%-9s %-28s %10.1f %10.1f %+10.1f %9d",
			l.area,
			l.name,
			mb(u64(start)),
			mb(u64(l.bytes)),
			mb(u64(abs(l.bytes - start))) * (l.bytes < start ? -1 : 1),
			l.count,
		)
	}
	save(s, "memory.txt", &b)
}

@(private = "file")
Zone_Total :: struct {
	thread: string,
	name:   string,
	count:  int,
	total:  u64,
	max:    u64,
	durs:   [dynamic]u64,
}

@(private = "file")
pct :: proc(v: []f32, p: f64) -> f32 {
	if len(v) == 0 do return 0
	return v[min(int(f64(len(v) - 1) * p + 0.5), len(v) - 1)]
}

@(private = "file")
write_report :: proc(s: ^Session, zones: []r.Zones, slow: []int, stills: []string, has_video: bool) {
	b := strings.builder_make()
	dur := s.t1 / 1000

	fmt.sbprintfln(&b, "# Perf trace %s\n", s.stamp)
	fmt.sbprintfln(
		&b,
		"%.1f s recorded in a %.0fx%.0f pt window at %.0fx density, %s build. Times are from the start of the recording; `video.mp4` runs on the same clock (frame k is at k/%d s), give or take a frame.\n",
		dur,
		s.size.x,
		s.size.y,
		s.density,
		ODIN_DEBUG ? "debug" : "optimized",
		REC_FPS,
	)

	fmt.sbprintln(&b, "## Files\n")
	fmt.sbprintln(&b, "- `report.md`: this summary.")
	if has_video {
		fmt.sbprintfln(
			&b,
			"- `video.mp4`: the window at %dx%d, %d fps, %d frames (%d captured). The dot is the mouse, red while pressed. `sheet.png` is 12 frames of it; `slow-*.png` are the slowest frames below.",
			s.vw,
			s.vh,
			REC_FPS,
			s.vframes,
			s.vgot,
		)
		fmt.sbprintln(&b, "  A frame at a time: `ffmpeg -ss 12.34 -i video.mp4 -frames:v 1 out.png`.")
	} else {
		fmt.sbprintln(&b, "- No video: ffmpeg did not run (is it on PATH?).")
	}
	fmt.sbprintln(&b, "- `frames.tsv`: one line per drawn frame: timing, mouse, and the renderer's counters.")
	fmt.sbprintln(&b, "- `inputs.tsv`: keys, text, clicks, wheel, pinch, resizes and screen changes.")
	fmt.sbprintln(
		&b,
		"- `trace.json`: timing zones per thread, counters and inputs, for https://ui.perfetto.dev or chrome://tracing.",
	)
	fmt.sbprintfln(
		&b,
		"- `resources.tsv`, `threads.tsv`: every %d ms: footprint, process CPU, Metal memory, GPU utilization (system-wide), CPU per thread.",
		REC_SAMPLE_MS,
	)
	fmt.sbprintln(&b, "- `memory.txt`: the app's memory by what holds it, at the start and the end.")
	fmt.sbprintln(
		&b,
		"- `sample.txt`: macOS `sample` of every thread each 1 ms: a call tree and the functions on top of the stack.\n",
	)

	works := make([]f32, len(s.frames))
	waits := make([]f32, len(s.frames))
	for f, i in s.frames {
		works[i] = frame_work(f)
		waits[i] = f.wait_ms
	}
	slice.sort(works)
	slice.sort(waits)
	busy_frames, busy_ms: f64
	for i in 1 ..< len(s.frames) {
		gap := s.frames[i].t - s.frames[i - 1].t
		if gap <= 100 {
			busy_frames += 1
			busy_ms += gap
		}
	}
	over16, over33: int
	for w in works {
		if w > 16.7 do over16 += 1
		if w > 33.3 do over33 += 1
	}

	fmt.sbprintln(&b, "## Frames\n")
	fmt.sbprintfln(
		&b,
		"%d frames drawn; %.0f fps while busy (frames under 100 ms apart, %.1f s of the %.1f s).\n",
		len(s.frames),
		busy_ms > 0 ? busy_frames * 1000 / busy_ms : 0,
		busy_ms / 1000,
		dur,
	)
	fmt.sbprintln(
		&b,
		"Work is the main thread's time for a frame without waiting on the GPU or vsync (`step` + `frame` - `wait` in frames.tsv).\n",
	)
	fmt.sbprintln(&b, "| | p50 | p90 | p99 | max |")
	fmt.sbprintln(&b, "|---|---|---|---|---|")
	fmt.sbprintfln(
		&b,
		"| work ms | %.2f | %.2f | %.2f | %.2f |",
		pct(works, 0.5),
		pct(works, 0.9),
		pct(works, 0.99),
		pct(works, 1),
	)
	fmt.sbprintfln(
		&b,
		"| GPU/vsync wait ms | %.2f | %.2f | %.2f | %.2f |\n",
		pct(waits, 0.5),
		pct(waits, 0.9),
		pct(waits, 0.99),
		pct(waits, 1),
	)
	fmt.sbprintfln(&b, "%d frames over 16.7 ms of work, %d over 33.3 ms.\n", over16, over33)

	main_events: []r.Zone_Event
	for z in zones do if z.tid == s.main_tid do main_events = z.events

	fmt.sbprintln(&b, "### Slowest frames\n")
	fmt.sbprintln(
		&b,
		"| t s | video s | work ms | wait ms | nodes | inst | draws | glyph rasters | svg rasters | raster ms | biggest zones |",
	)
	fmt.sbprintln(&b, "|---|---|---|---|---|---|---|---|---|---|---|")
	for i in slow {
		f := s.frames[i]
		st := f.stats
		start := s.t0_ns + u64(f.t * 1e6)
		end := start + u64(f64(f.step_ms + f.ms) * 1e6)
		inside: [dynamic]r.Zone_Event
		for e in main_events {
			if e.start + 50_000 >= start && e.start + e.dur <= end + 50_000 && e.name != "frame" do append(&inside, e)
		}
		slice.sort_by(inside[:], proc(a, b: r.Zone_Event) -> bool {return a.dur > b.dur})
		zb := strings.builder_make()
		for e, k in inside[:min(len(inside), 5)] {
			if k > 0 do strings.write_string(&zb, ", ")
			fmt.sbprintf(&zb, "%s %.1f", e.name, f64(e.dur) / 1e6)
		}
		fmt.sbprintfln(
			&b,
			"| %.3f | %.2f | %.2f | %.2f | %d | %d | %d | %d | %d | %.1f | %s |",
			f.t / 1000,
			frame_video_s(f),
			frame_work(f),
			f.wait_ms,
			st.nodes_visited,
			st.instances,
			st.draw_calls,
			st.glyphs_rastered,
			st.svgs_rastered,
			f64(st.raster_us) / 1000,
			strings.to_string(zb),
		)
	}
	if len(stills) > 0 {
		fmt.sbprintln(&b)
		for name in stills do fmt.sbprintfln(&b, "![%s](%s)", name, name)
	}
	fmt.sbprintln(&b)

	fmt.sbprintln(&b, "## Zones\n")
	fmt.sbprintln(
		&b,
		"Hand-placed timers (`r.zone` in the source), nested: `frame` holds most of the others. `wait for events` is the main loop sleeping, `swapchain wait` is vsync, and `video capture` and `video copy` are this recorder's own cost.\n",
	)
	totals: [dynamic]Zone_Total
	for z in zones {
		tname := z.name != "" ? z.name : s.names[z.tid]
		if tname == "" do tname = fmt.tprintf("thread %d", z.tid)
		for e in z.events {
			if e.start < s.t0_ns do continue
			k := -1
			for t, i in totals do if t.thread == tname && t.name == e.name do k = i
			if k < 0 {
				append(&totals, Zone_Total{thread = tname, name = e.name})
				k = len(totals) - 1
			}
			t := &totals[k]
			t.count += 1
			t.total += e.dur
			t.max = max(t.max, e.dur)
			append(&t.durs, e.dur)
		}
	}
	slice.sort_by(totals[:], proc(a, b: Zone_Total) -> bool {return a.total > b.total})
	fmt.sbprintln(&b, "| thread | zone | count | total ms | % of time | mean ms | p95 ms | max ms |")
	fmt.sbprintln(&b, "|---|---|---|---|---|---|---|---|")
	for &t in totals {
		slice.sort(t.durs[:])
		fmt.sbprintfln(
			&b,
			"| %s | %s | %d | %.1f | %.1f | %.3f | %.3f | %.2f |",
			t.thread,
			t.name,
			t.count,
			f64(t.total) / 1e6,
			f64(t.total) / 1e6 / max(s.t1, 1) * 100,
			f64(t.total) / 1e6 / f64(t.count),
			f64(t.durs[min(int(f64(len(t.durs) - 1) * 0.95 + 0.5), len(t.durs) - 1)]) / 1e6,
			f64(t.max) / 1e6,
		)
	}
	fmt.sbprintln(&b)

	fmt.sbprintln(&b, "## CPU, memory and GPU\n")
	if len(s.samples) >= 2 {
		a, z := s.samples[0], s.samples[len(s.samples) - 1]
		peak_fp, peak_metal: u64
		peak_gpu: i32
		gpu_sum: f64
		peak_cpu: f64
		for smp, i in s.samples {
			peak_fp = max(peak_fp, smp.footprint)
			peak_metal = max(peak_metal, smp.metal)
			peak_gpu = max(peak_gpu, smp.gpu[0])
			gpu_sum += f64(smp.gpu[0])
			back := i
			for back > 0 && smp.t - s.samples[back - 1].t <= 1000 do back -= 1
			if back < i {
				p := s.samples[back]
				peak_cpu = max(peak_cpu, f64(smp.cpu_us - p.cpu_us) / 10 / (smp.t - p.t))
			}
		}
		fmt.sbprintln(&b, "| | start | end | peak |")
		fmt.sbprintln(&b, "|---|---|---|---|")
		fmt.sbprintfln(&b, "| footprint MB | %.0f | %.0f | %.0f |", mb(a.footprint), mb(z.footprint), mb(peak_fp))
		fmt.sbprintfln(&b, "| Metal allocated MB | %.0f | %.0f | %.0f |\n", mb(a.metal), mb(z.metal), mb(peak_metal))
		fmt.sbprintfln(
			&b,
			"Process CPU: %.0f%% of one core on average, %.0f%% at most over a second (includes the recorder's own threads and `sample`'s pauses).",
			f64(z.cpu_us - a.cpu_us) / 10 / max(z.t - a.t, 1),
			peak_cpu,
		)
		fmt.sbprintfln(
			&b,
			"GPU (whole machine, other apps included): %.0f%% busy on average, %d%% at most.\n",
			gpu_sum / f64(len(s.samples)),
			peak_gpu,
		)

		fmt.sbprintln(&b, "| thread | CPU ms | avg % of a core | peak % over 1 s |")
		fmt.sbprintln(&b, "|---|---|---|---|")
		for t in thread_totals(s) {
			ms := f64(t.last - t.first) / 1e6
			if ms < 1 do continue
			fmt.sbprintfln(&b, "| %s | %.0f | %.1f | %.0f |", t.name, ms, ms / max(z.t - a.t, 1) * 100, t.peak)
		}
		fmt.sbprintln(&b)
	}

	fmt.sbprintln(&b, "### Memory by what holds it (memory.txt)\n")
	fmt.sbprintln(&b, "| area | what | start MB | end MB |")
	fmt.sbprintln(&b, "|---|---|---|---|")
	for l in s.mem_end {
		start := 0
		for m in s.mem_start do if m.area == l.area && m.name == l.name do start = m.bytes
		if max(start, l.bytes) < 1 << 19 do continue
		fmt.sbprintfln(&b, "| %s | %s | %.1f | %.1f |", l.area, l.name, mb(u64(start)), mb(u64(l.bytes)))
	}
	fmt.sbprintln(&b)

	fmt.sbprintln(&b, "## Inputs\n")
	if len(s.inputs) == 0 do fmt.sbprintln(&b, "None.")
	shown := 0
	for e in s.inputs {
		if e.kind == .Wheel || e.kind == .Pinch do continue
		if shown == 300 {
			fmt.sbprintln(&b, "- … the rest is in inputs.tsv")
			break
		}
		fmt.sbprintfln(&b, "- %.2f s: %v %s at %.0f,%.0f", e.t / 1000, e.kind, input_text(e), e.pos.x, e.pos.y)
		shown += 1
	}
	wheels, pinches: int
	for e in s.inputs {
		if e.kind == .Wheel do wheels += 1
		if e.kind == .Pinch do pinches += 1
	}
	if wheels + pinches > 0 do fmt.sbprintfln(&b, "\n%d frames with wheel input and %d with pinches; inputs.tsv has each.", wheels, pinches)
	fmt.sbprintln(&b)

	fmt.sbprintln(&b, "## Where the CPU went (sample.txt)\n")
	data, err := os.read_entire_file(fmt.tprintf("%s/sample.txt", s.dir), context.allocator)
	if err != nil {
		fmt.sbprintln(&b, "`sample` did not write its report.")
	} else {
		text := string(data)
		if i := strings.index(text, "Sort by top of stack"); i >= 0 {
			IDLE :: []string {
				"__workq_kernreturn",
				"__ulock_wait",
				"__semwait_signal",
				"mach_msg2_trap",
				"__psynch_cvwait",
				"start_wqthread",
				"__select",
				"kevent",
				"__psynch_mutexwait",
				"semaphore_timedwait_trap",
				"semaphore_wait_trap",
			}
			fmt.sbprintln(
				&b,
				"Functions on top of the stack, in samples (1 ms each), all threads, without threads sleeping in the kernel:\n",
			)
			fmt.sbprintln(&b, "```")
			n := 0
			lines: for l in strings.split_lines(text[i:])[1:] {
				if strings.trim_space(l) == "" do break
				for w in IDLE do if strings.contains(l, w) do continue lines
				fmt.sbprintln(&b, l)
				n += 1
				if n == 40 do break
			}
			fmt.sbprintln(&b, "```")
		}
		if !ODIN_DEBUG {
			fmt.sbprintln(
				&b,
				"\nThe optimized build has no frame pointers, so the call tree in sample.txt stops at the first Odin function; the dev build (`mise run dev`) has whole stacks.",
			)
		}
	}

	save(s, "report.md", &b)
}
