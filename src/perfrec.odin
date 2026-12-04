package designobo

import "app:applog"
import "app:config"
import "app:look"
import "app:platform"
import "app:prof"
import "app:render"
import "app:theme"
import "base:intrinsics"
import "base:runtime"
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
import "libs:dui"
import sdl "libs:dui/libs/sdl3"

REC_ROOT :: "/tmp/designobo/perf-traces"
REC_FPS :: 30
REC_MAX_W :: 1920
REC_SAMPLE_MS :: 50
REC_SLOW :: 12
REC_STILLS :: 6

@(private = "file")
CURSOR_RADIUS :: 7

@(private = "file")
SHEET_FRAMES :: 12

@(private = "file")
PEAK_WINDOW_MS :: 1000

@(private = "file")
BUSY_GAP_MS :: 100

@(private = "file")
FRAME_BUDGET_60_FPS_MS :: 16.7

@(private = "file")
FRAME_BUDGET_30_FPS_MS :: 33.3

@(private = "file")
ZONE_SLACK_NS :: 50_000

@(private = "file")
BIGGEST_ZONES_SHOWN :: 5

@(private = "file")
MEMORY_REPORT_MIN_BYTES :: 1 << 19

@(private = "file")
INPUTS_SHOWN :: 300

@(private = "file")
TOP_FUNCTIONS_SHOWN :: 40

Rec_State :: enum u8 {
	Off,
	On,
	Saving,
}

Rec_Frame :: struct {
	time:    f64,
	step_ms: f32,
	ms:      f32,
	wait_ms: f32,
	mouse:   [2]f32,
	down:    bool,
	screen:  Screen,
	stats:   render.Stats,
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
	time:     f64,
	kind:     Rec_Input_Kind,
	position: [2]f32,
	value:    [2]f32,
	text:     string,
}

Rec_Sample :: struct {
	time:         f64,
	footprint:    u64,
	cpu_us:       i64,
	metal:        u64,
	gpu:          [3]i32,
	gpu_mem:      u64,
	threads:      [prof.MAX_THREADS]prof.Thread_Cpu,
	thread_count: int,
}

Session :: struct {
	arena:            virtual.Arena,
	dir:              string,
	stamp:            string,
	start_time:       f64,
	start_ns:         u64,
	end_time:         f64,
	main_thread_id:   u64,
	density:          f32,
	size:             [2]f32,
	frames:           [dynamic]Rec_Frame,
	inputs:           [dynamic]Rec_Input,
	mem_start:        [dynamic]render.Mem_Line,
	mem_end:          [dynamic]render.Mem_Line,
	screen:           Screen,
	project:          i64,
	sampling:         bool,
	sampler:          ^thread.Thread,
	samples:          [dynamic]Rec_Sample,
	names:            map[u64]string,
	ffmpeg_path:      string,
	ffmpeg:           ^libc.FILE,
	video_w, video_h: u32,
	video_scale:      f32,
	bgra:             bool,
	video_mutex:      sync.Mutex,
	video_buffers:    [3][]u8,
	video_mouse:      [3][3]f32,
	back:             int,
	mid:              int,
	front:            int,
	fresh:            bool,
	recording:        bool,
	video_thread:     ^thread.Thread,
	video_frames:     int,
	video_captured:   int,
	cpu_sampler:      os.Process,
	cpu_sampling:     bool,
	finisher:         ^thread.Thread,
	finished:         bool,
}

Recorder :: struct {
	state:   Rec_State,
	session: ^Session,
}

recorder: Recorder

rec_update :: proc() {
	when !DESIGNOBO_DEV {
		return
	}

	saved :=
		recorder.state == .Saving &&
		recorder.session != nil &&
		intrinsics.atomic_load(&recorder.session.finished)
	if saved do rec_done()

	if take_key(.R, {.Ctrl, .Cmd}) {
		switch recorder.state {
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
	when !DESIGNOBO_DEV {
		return
	}
	if recorder.state == .On do rec_stop()

	if recorder.state == .Saving && recorder.session != nil {
		fmt.println("designobo: saving the perf trace…")
		thread.join(recorder.session.finisher)
		rec_done()
	}
}

@(private = "file")
rec_done :: proc() {
	session := recorder.session
	thread.join(session.finisher)
	thread.destroy(session.finisher)

	fmt.printfln("designobo: perf trace in %s", session.dir)
	clipboard_set(
		tprintf(
			"Here's a performance recording of the designobo desktop app, start with its report.md: %s",
			session.dir,
		),
	)
	toast(tprintf("Perf recording saved to %s, copied to clipboard", session.dir))

	virtual.arena_destroy(&session.arena)
	free(session, runtime.heap_allocator())
	recorder.session = nil
	recorder.state = .Off
}

@(private = "file")
rec_start :: proc() {
	if render.video.on {
		toast("Can't record a perf trace while a script records")
		return
	}

	session := new(Session, runtime.heap_allocator())
	_ = virtual.arena_init_growing(&session.arena)
	context.allocator = virtual.arena_allocator(&session.arena)

	wall_clock := libc.time(nil)
	stamp_buf: [64]u8
	local_time := libc.localtime(&wall_clock)
	stamp_len := libc.strftime(
		raw_data(stamp_buf[:]),
		len(stamp_buf),
		"%Y-%m-%d_%H-%M-%S",
		local_time,
	)
	base_stamp := string(stamp_buf[:stamp_len])

	session.stamp = strings.clone(base_stamp)
	session.dir = fmt.aprintf("%s/%s", REC_ROOT, session.stamp)
	for suffix := 2; os.exists(session.dir); suffix += 1 {
		session.stamp = fmt.aprintf("%s-%d", base_stamp, suffix)
		session.dir = fmt.aprintf("%s/%s", REC_ROOT, session.stamp)
	}

	if err := os.make_directory_all(session.dir); err != nil {
		toast(tprintf("Can't record a perf trace: %v", err))
		virtual.arena_destroy(&session.arena)
		free(session, runtime.heap_allocator())
		return
	}

	session.start_ns = u64(sdl.GetTicksNS())
	session.start_time = f64(session.start_ns) / 1e6
	session.main_thread_id = prof.thread_id()
	session.density = platform.state.density
	session.size = {platform.state.w, platform.state.h}
	session.screen = app.screen
	session.project = app.project.id
	session.frames = make([dynamic]Rec_Frame, 0, 4096)
	session.inputs = make([dynamic]Rec_Input, 0, 1024)
	session.samples = make([dynamic]Rec_Sample, 0, 1024)
	memory_lines(&session.mem_start, context.allocator)
	recorder.session = session
	recorder.state = .On

	prof.start()

	session.ffmpeg_path = find_ffmpeg()
	if session.ffmpeg_path != "" {
		rec_video_start(session)
	} else {
		toast("No ffmpeg found, recording the perf trace without video")
	}

	session.sampling = true
	session.sampler = thread.create(rec_sampler)
	session.sampler.data = session
	session.sampler.init_context = applog.thread_context()
	thread.start(session.sampler)

	sample_path := fmt.tprintf("%s/sample.txt", session.dir)
	session.cpu_sampler, session.cpu_sampling = prof.cpu_sampler_start(sample_path)

	fmt.printfln("designobo: recording a perf trace into %s", session.dir)
}

// Homebrew's folders come first: an app opened from the Dock or Finder has a PATH without them.
@(private = "file")
find_ffmpeg :: proc() -> string {
	path_variable := config.env.path
	dirs := strings.concatenate(
		{"/opt/homebrew/bin:/usr/local/bin:", path_variable},
		context.temp_allocator,
	)
	for dir in strings.split_iterator(&dirs, ":") {
		if dir == "" do continue
		path := fmt.tprintf("%s/ffmpeg", dir)
		if os.exists(path) do return strings.clone(path)
	}
	return ""
}

@(private = "file")
rec_video_start :: proc(session: ^Session) {
	video_w, video_h, bgra := render.video_start(dui_frame_size(), REC_MAX_W, rec_sink)
	session.video_w = video_w
	session.video_h = video_h
	session.bgra = bgra
	session.video_scale = render.video.scale
	for &buffer in session.video_buffers {
		buffer = make([]u8, video_w * video_h * 4)
	}

	session.back = 0
	session.mid = 1
	session.front = 2
	posix.signal(.SIGPIPE, auto_cast posix.SIG_IGN)

	pixel_format := "rgba"
	if bgra do pixel_format = "bgra"

	command := fmt.ctprintf(
		"'%s' -loglevel error -y -f rawvideo -pix_fmt %s -s %dx%d -framerate %d -i - -c:v %s -b:v 10M -g %d -pix_fmt yuv420p '%s/video.mp4'",
		session.ffmpeg_path,
		pixel_format,
		video_w,
		video_h,
		REC_FPS,
		prof.VIDEO_ENCODER,
		REC_FPS * 2,
		session.dir,
	)
	session.ffmpeg = (^libc.FILE)(posix.popen(command, "w"))
	session.recording = true
	session.video_thread = thread.create(rec_video)
	session.video_thread.data = session
	session.video_thread.init_context = applog.thread_context()
	thread.start(session.video_thread)
}

@(private = "file")
rec_stop :: proc() {
	session := recorder.session
	context.allocator = virtual.arena_allocator(&session.arena)
	session.end_time = render.real_ms() - session.start_time

	prof.stop()
	render.video_stop()
	if session.cpu_sampling {
		posix.kill(posix.pid_t(session.cpu_sampler.pid), .SIGINT)
	}

	memory_lines(&session.mem_end, context.allocator)
	intrinsics.atomic_store(&session.recording, false)
	intrinsics.atomic_store(&session.sampling, false)
	recorder.state = .Saving

	session.finisher = thread.create(rec_finish)
	session.finisher.data = session
	session.finisher.init_context = applog.thread_context()
	thread.start(session.finisher)
}

rec_frame :: proc(step_start, step_ms, frame_ms: f64) {
	when !DESIGNOBO_DEV {
		return
	}
	session := recorder.session
	if recorder.state != .On || session == nil || step_start < session.start_time {
		return
	}

	context.allocator = virtual.arena_allocator(&session.arena)
	stats := render.state.stats
	since_start := step_start - session.start_time

	frame := Rec_Frame {
		time    = since_start,
		step_ms = f32(step_ms),
		ms      = f32(frame_ms),
		wait_ms = f32(stats.wait_us) / 1000,
		mouse   = platform.state.mouse,
		down    = platform.state.down,
		screen  = app.screen,
		stats   = stats,
	}
	append(&session.frames, frame)
}

@(private = "file")
add_input :: proc(
	session: ^Session,
	at: f64,
	kind: Rec_Input_Kind,
	text := "",
	value := [2]f32{},
) {
	input := Rec_Input {
		time     = at,
		kind     = kind,
		position = platform.state.mouse,
		value    = value,
		text     = strings.clone(text),
	}
	append(&session.inputs, input)
}

// Keys and typed text as they arrive, for the recording's input log.
rec_event :: proc(event: ^sdl.Event) {
	when !DESIGNOBO_DEV {
		return
	}
	session := recorder.session
	if recorder.state != .On || session == nil {
		return
	}

	context.allocator = virtual.arena_allocator(&session.arena)
	since_start := render.real_ms() - session.start_time
	#partial switch event.type {
	case .KEY_DOWN:
		if !event.key.repeat {
			add_input(session, since_start, .Key, key_label(event.key.key, mods_of(event.key.mod)))
		}
	case .TEXT_INPUT:
		add_input(session, since_start, .Text, string(event.text.text))
	}
}

rec_inputs :: proc(step_start: f64) {
	when !DESIGNOBO_DEV {
		return
	}
	session := recorder.session
	if recorder.state != .On || session == nil || step_start < session.start_time {
		return
	}

	context.allocator = virtual.arena_allocator(&session.arena)
	since_start := step_start - session.start_time

	if platform.state.pressed {
		add_input(session, since_start, .Click, "", {f32(platform.state.clicks), 0})
	}
	if platform.state.released {
		add_input(session, since_start, .Release)
	}
	if platform.state.right_pressed {
		add_input(session, since_start, .Right_Click)
	}
	if platform.state.middle_pressed {
		add_input(session, since_start, .Middle_Click)
	}
	if platform.state.nav_button != 0 {
		direction := "forward"
		if platform.state.nav_button < 0 do direction = "back"
		add_input(session, since_start, .Nav, direction)
	}
	pointer := dui_host.ui.pointer
	if pointer.wheel != {} {
		add_input(session, since_start, .Wheel, "", pointer.wheel)
	}
	if pointer.zoom != 0 && pointer.zoom != 1 {
		add_input(session, since_start, .Pinch, "", {pointer.zoom, 0})
	}
	if platform.state.resized {
		add_input(session, since_start, .Resize, "", {platform.state.w, platform.state.h})
	}

	if app.screen != session.screen || app.project.id != session.project {
		session.screen = app.screen
		session.project = app.project.id

		screen_label := "dashboard"
		if app.screen == .Editor {
			screen_label = tprintf("editor: %s", app.project.name)
		}
		add_input(session, since_start, .Screen, screen_label)
	}
}

@(private = "file")
key_label :: proc(keycode: sdl.Keycode, mods: Mods) -> string {
	label := strings.builder_make(context.temp_allocator)
	if .Ctrl in mods do strings.write_string(&label, "Ctrl+")
	if .Alt in mods do strings.write_string(&label, "Alt+")
	if .Shift in mods do strings.write_string(&label, "Shift+")
	if .Cmd in mods do strings.write_string(&label, "Cmd+")

	strings.write_string(&label, string(sdl.GetKeyName(keycode)))
	return strings.to_string(label)
}

rec_timeout :: proc() -> f64 {
	when !DESIGNOBO_DEV {
		return -1
	}
	if recorder.state != .On do return -1

	return render.video_tick(false)
}

rec_idle :: proc() {
	when !DESIGNOBO_DEV {
		return
	}
	if recorder.state == .On do _ = render.video_tick(true)
}

rec_overlay :: proc() {
	when !DESIGNOBO_DEV {
		return
	}
	if recorder.state == .Off do return

	pressed: f32 = 0
	if platform.state.down do pressed = 1
	render.video.mouse = {platform.state.mouse.x, platform.state.mouse.y, pressed}

	label := "Saving perf trace…"
	dot_color := theme.WARNING
	if recorder.state == .On {
		label = "Recording perf"
		dot_color = theme.PRESENCE_RED
	}

	ui := dui_host.ui
	pill := dui.Box {
		dir = .Row,
		position = .Absolute,
		anchor = {1, 0},
		pivot = {1, 0},
		offset = {-12, 10},
		height = dui.fixed(24),
		padding = {left = 11, right = 12},
		gap = 6,
		align = .Center,
		radius = 12,
		fill = look.shade(theme.HUD, 235),
		border = theme.LINE,
		border_width = 1,
		shadow = {color = look.shade(theme.BLACK, 80), offset = {0, 4}, blur = 12},
	}
	if dui.row(ui, pill) {
		_ = dui.leaf(
			ui,
			{width = dui.fixed(8), height = dui.fixed(8), radius = 4, fill = dot_color},
		)
		_ = dk_label(label, {variant = .Label, weight = .Medium})
	}
}

@(private = "file")
rec_sink :: proc(pixels: []u8, at: u64, mouse: [3]f32) {
	session := recorder.session
	if session == nil do return

	prof.zone("video copy")
	copy(session.video_buffers[session.back], pixels)
	session.video_mouse[session.back] = mouse

	sync.mutex_lock(&session.video_mutex)
	session.back, session.mid = session.mid, session.back
	session.fresh = true
	session.video_captured += 1
	sync.mutex_unlock(&session.video_mutex)
}

@(private = "file")
rec_video :: proc(worker: ^thread.Thread) {
	session := (^Session)(worker.data)
	prof.thread_label("perf video")
	periods: u64 = 0
	backlog := 0
	has_frame := false

	take_fresh_frame :: proc(session: ^Session, has_frame: ^bool) {
		sync.mutex_lock(&session.video_mutex)
		if session.fresh {
			session.front, session.mid = session.mid, session.front
			session.fresh = false
			has_frame^ = true
			draw_cursor(
				session,
				session.video_buffers[session.front],
				session.video_mouse[session.front],
			)
		}
		sync.mutex_unlock(&session.video_mutex)
	}

	write_frame :: proc(session: ^Session, times: int) {
		if session.ffmpeg == nil do return

		frame_pixels := session.video_buffers[session.front]
		for _ in 0 ..< times {
			written := libc.fwrite(
				raw_data(frame_pixels),
				1,
				uint(len(frame_pixels)),
				session.ffmpeg,
			)
			if written != uint(len(frame_pixels)) {
				return
			}

			session.video_frames += 1
		}
	}

	for intrinsics.atomic_load(&session.recording) {
		due_ns := session.start_ns + periods * render.VIDEO_PERIOD_NS
		now_ns := u64(sdl.GetTicksNS())
		if now_ns < due_ns {
			time.sleep(time.Duration(due_ns - now_ns))
			continue
		}

		take_fresh_frame(session, &has_frame)
		periods += 1
		if !has_frame {
			backlog += 1
			continue
		}

		write_frame(session, backlog + 1)
		backlog = 0
	}

	end_ns := session.start_ns + u64(max(session.end_time, 0) * 1e6)
	for session.start_ns + periods * render.VIDEO_PERIOD_NS <= end_ns {
		take_fresh_frame(session, &has_frame)
		periods += 1
		if !has_frame {
			backlog += 1
			continue
		}

		write_frame(session, backlog + 1)
		backlog = 0
	}
}

@(private = "file")
draw_cursor :: proc(session: ^Session, pixels: []u8, mouse: [3]f32) {
	scale := session.density * session.video_scale
	cursor_x := mouse.x * scale
	cursor_y := mouse.y * scale
	w := int(session.video_w)
	h := int(session.video_h)

	fill_color := [3]u8{255, 255, 255}
	if mouse.z > 0 {
		fill_color = {0xef, 0x44, 0x44}
	}

	for y in int(cursor_y) - CURSOR_RADIUS ..= int(cursor_y) + CURSOR_RADIUS {
		if y < 0 || y >= h {
			continue
		}

		for x in int(cursor_x) - CURSOR_RADIUS ..= int(cursor_x) + CURSOR_RADIUS {
			if x < 0 || x >= w {
				continue
			}

			dx := f32(x) + 0.5 - cursor_x
			dy := f32(y) + 0.5 - cursor_y
			distance_squared := dx * dx + dy * dy
			if distance_squared > CURSOR_RADIUS * CURSOR_RADIUS {
				continue
			}

			color := fill_color
			if distance_squared > (CURSOR_RADIUS - 2) * (CURSOR_RADIUS - 2) {
				color = {0, 0, 0}
			}

			pixel := pixels[(y * w + x) * 4:][:4]
			if session.bgra {
				pixel[0] = color[2]
				pixel[1] = color[1]
				pixel[2] = color[0]
			} else {
				pixel[0] = color[0]
				pixel[1] = color[1]
				pixel[2] = color[2]
			}
			pixel[3] = 255
		}
	}
}

@(private = "file")
rec_sampler :: proc(worker: ^thread.Thread) {
	session := (^Session)(worker.data)
	prof.thread_label("perf sampler")
	context.allocator = virtual.arena_allocator(&session.arena)
	session.names = make(map[u64]string)
	gpu_reader := prof.gpu_stats_open()

	for intrinsics.atomic_load(&session.sampling) {
		sample: Rec_Sample
		sample.time = render.real_ms() - session.start_time
		sample.footprint = prof.footprint()

		usage: posix.rusage
		if posix.getrusage(.SELF, &usage) == .OK {
			sample.cpu_us =
				i64(usage.ru_utime.tv_sec) * 1_000_000 +
				i64(usage.ru_utime.tv_usec) +
				i64(usage.ru_stime.tv_sec) * 1_000_000 +
				i64(usage.ru_stime.tv_usec)
		}

		sample.metal = u64(prof.gpu_allocated())
		gpu_stats := prof.gpu_stats_read(&gpu_reader)
		sample.gpu = gpu_stats.utilization
		sample.gpu_mem = gpu_stats.mem
		sample.thread_count = prof.threads(sample.threads[:], &session.names)
		append(&session.samples, sample)

		time.sleep(REC_SAMPLE_MS * time.Millisecond)
	}
}

@(private = "file")
rec_finish :: proc(worker: ^thread.Thread) {
	session := (^Session)(worker.data)
	prof.thread_label("perf save")
	context.allocator = virtual.arena_allocator(&session.arena)
	context.temp_allocator = context.allocator

	if session.video_thread != nil {
		thread.join(session.video_thread)
		thread.destroy(session.video_thread)
	}
	thread.join(session.sampler)
	thread.destroy(session.sampler)
	if session.ffmpeg != nil {
		posix.pclose((^posix.FILE)(session.ffmpeg))
	}

	zones := prof.take()
	video_path := fmt.tprintf("%s/video.mp4", session.dir)
	has_video := os.exists(video_path)

	write_frames(session)
	write_inputs(session)
	write_resources(session)
	write_trace(session, zones)
	write_memory(session)

	slow_frames := slowest(session)
	stills: [dynamic]string
	if has_video {
		sheet_every := max(session.video_frames / SHEET_FRAMES, 1)
		sheet_command := fmt.ctprintf(
			"'%s' -loglevel error -y -i '%s' -vf \"select=not(mod(n\\,%d)),scale=640:-2,tile=4x3\" -frames:v 1 -fps_mode vfr '%s/sheet.png'",
			session.ffmpeg_path,
			video_path,
			sheet_every,
			session.dir,
		)
		libc.system(sheet_command)

		for i in 0 ..< min(len(slow_frames), REC_STILLS) {
			frame := session.frames[slow_frames[i]]
			video_at := frame_video_s(frame)
			still_name := fmt.tprintf("slow-%d-%.2fs.png", i + 1, video_at)

			last_frame_at := max(f64(session.video_frames) / REC_FPS - 0.04, 0)
			still_command := fmt.ctprintf(
				"'%s' -loglevel error -y -ss %.3f -i '%s' -frames:v 1 '%s/%s'",
				session.ffmpeg_path,
				min(video_at, last_frame_at),
				video_path,
				session.dir,
				still_name,
			)
			libc.system(still_command)
			append(&stills, still_name)
		}
	}

	if session.cpu_sampling {
		_, err := os.process_wait(session.cpu_sampler, 120 * time.Second)
		if err != nil {
			_ = os.process_kill(session.cpu_sampler)
			_, _ = os.process_wait(session.cpu_sampler)
		}
	}

	write_report(session, zones, slow_frames, stills[:], has_video)

	latest: cstring = REC_ROOT + "/latest"
	posix.unlink(latest)
	posix.symlink(strings.clone_to_cstring(session.stamp), latest)

	intrinsics.atomic_store(&session.finished, true)
	wake := sdl.Event {
		type = .USER,
	}
	_ = sdl.PushEvent(&wake)
}

@(private = "file")
frame_video_s :: proc(frame: Rec_Frame) -> f64 {
	return (frame.time + f64(frame.step_ms) + f64(frame.ms)) / 1000
}

@(private = "file")
frame_work :: proc(frame: Rec_Frame) -> f32 {
	return frame.step_ms + frame.ms - frame.wait_ms
}

@(private = "file")
slowest :: proc(session: ^Session) -> []int {
	Ranked :: struct {
		index: int,
		work:  f32,
	}

	ranked := make([]Ranked, len(session.frames))
	for frame, i in session.frames {
		ranked[i] = {i, frame_work(frame)}
	}

	slice.sort_by(ranked, proc(a, b: Ranked) -> bool {
		return a.work > b.work
	})

	slowest_indices := make([]int, min(len(ranked), REC_SLOW))
	for &slowest_index, i in slowest_indices {
		slowest_index = ranked[i].index
	}

	return slowest_indices
}

@(private = "file")
save :: proc(session: ^Session, name: string, builder: ^strings.Builder) {
	path := fmt.tprintf("%s/%s", session.dir, name)
	_ = os.write_entire_file(path, builder.buf[:])
}

@(private = "file")
write_frames :: proc(session: ^Session) {
	table := strings.builder_make()
	fmt.sbprintln(
		&table,
		"t_ms\tvideo_s\tstep_ms\tframe_ms\twork_ms\twait_ms\tscreen\tmouse_x\tmouse_y\tdown\tnodes_visited\tinstances\tdraw_calls\tglyphs_drawn\tglyphs_vector\tglyphs_rastered\tsvgs_rastered\traster_px\traster_us\tflush_us\tframes\tnodes\ttext_nodes\tscene_mb\tcache_mb\timage_mb\timages_evicted\tatlas_pages\tsvg_pages",
	)

	for frame in session.frames {
		stats := frame.stats
		fmt.sbprintfln(
			&table,
			"%.2f\t%.3f\t%.3f\t%.3f\t%.3f\t%.3f\t%v\t%.0f\t%.0f\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%.1f\t%.1f\t%.1f\t%d\t%d\t%d",
			frame.time,
			frame_video_s(frame),
			frame.step_ms,
			frame.ms,
			frame_work(frame),
			frame.wait_ms,
			frame.screen,
			frame.mouse.x,
			frame.mouse.y,
			int(frame.down),
			stats.nodes_visited,
			stats.instances,
			stats.draw_calls,
			stats.glyphs_drawn,
			stats.glyphs_vector,
			stats.glyphs_rastered,
			stats.svgs_rastered,
			stats.raster_px,
			stats.raster_us,
			stats.flush_us,
			stats.frames,
			stats.nodes,
			stats.text_nodes,
			megabytes(u64(stats.scene_bytes)),
			megabytes(u64(stats.cache_bytes)),
			megabytes(u64(stats.image_bytes)),
			stats.images_evicted,
			stats.atlas_pages,
			stats.svg_pages,
		)
	}

	save(session, "frames.tsv", &table)
}

@(private = "file")
input_text :: proc(input: Rec_Input) -> string {
	switch input.kind {
	case .Key, .Text, .Nav, .Screen:
		return input.text
	case .Click:
		return fmt.tprintf("%d click(s)", int(input.value.x))
	case .Wheel:
		return fmt.tprintf("dx %.1f dy %.1f", input.value.x, input.value.y)
	case .Pinch:
		return fmt.tprintf("scale %.3f", input.value.x)
	case .Resize:
		return fmt.tprintf("%.0fx%.0f", input.value.x, input.value.y)
	case .Release, .Right_Click, .Middle_Click:
	}

	return ""
}

@(private = "file")
write_inputs :: proc(session: ^Session) {
	table := strings.builder_make()
	fmt.sbprintln(&table, "t_ms\tvideo_s\tkind\tdetail\tx\ty")

	for input in session.inputs {
		fmt.sbprintfln(
			&table,
			"%.2f\t%.3f\t%v\t%s\t%.0f\t%.0f",
			input.time,
			input.time / 1000,
			input.kind,
			input_text(input),
			input.position.x,
			input.position.y,
		)
	}

	save(session, "inputs.tsv", &table)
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
thread_totals :: proc(session: ^Session) -> []Thread_Total {
	totals: [dynamic]Thread_Total

	find_total :: proc(totals: ^[dynamic]Thread_Total, id: u64) -> int {
		for total, i in totals {
			if total.id == id do return i
		}

		return -1
	}

	for &sample, sample_idx in session.samples {
		for thread_cpu in sample.threads[:sample.thread_count] {
			total_idx := find_total(&totals, thread_cpu.id)
			if total_idx < 0 {
				new_total := Thread_Total {
					id    = thread_cpu.id,
					name  = session.names[thread_cpu.id],
					first = thread_cpu.cpu_ns,
					last  = thread_cpu.cpu_ns,
				}
				append(&totals, new_total)
				total_idx = len(totals) - 1
			}

			total := &totals[total_idx]
			total.last = thread_cpu.cpu_ns

			window_start := sample_idx
			for window_start > 0 {
				earlier := session.samples[window_start - 1].time
				if sample.time - earlier > PEAK_WINDOW_MS do break

				window_start -= 1
			}

			if window_start < sample_idx {
				window_sample := &session.samples[window_start]
				for earlier_cpu in window_sample.threads[:window_sample.thread_count] {
					if earlier_cpu.id == thread_cpu.id {
						cpu_percent :=
							f64(thread_cpu.cpu_ns - earlier_cpu.cpu_ns) /
							1e4 /
							(sample.time - window_sample.time)
						total.peak = max(total.peak, cpu_percent)
					}
				}
			}
		}
	}

	slice.sort_by(totals[:], proc(a, b: Thread_Total) -> bool {
		return a.last - a.first > b.last - b.first
	})

	for &total in totals {
		if total.name == "" {
			total.name = fmt.tprintf("thread %d", total.id)
		}
	}

	return totals[:]
}

@(private = "file")
write_resources :: proc(session: ^Session) {
	table := strings.builder_make()
	fmt.sbprintln(
		&table,
		"t_ms\tfootprint_mb\tcpu_pct\tmetal_mb\tgpu_device_pct\tgpu_renderer_pct\tgpu_tiler_pct\tgpu_system_mem_mb",
	)

	for sample, i in session.samples {
		cpu_percent: f64
		if i > 0 {
			previous := session.samples[i - 1]
			cpu_percent = f64(sample.cpu_us - previous.cpu_us) / 10 / (sample.time - previous.time)
		}

		fmt.sbprintfln(
			&table,
			"%.1f\t%.1f\t%.1f\t%.1f\t%d\t%d\t%d\t%.0f",
			sample.time,
			megabytes(sample.footprint),
			cpu_percent,
			megabytes(sample.metal),
			sample.gpu[0],
			sample.gpu[1],
			sample.gpu[2],
			megabytes(sample.gpu_mem),
		)
	}

	save(session, "resources.tsv", &table)

	totals := thread_totals(session)
	strings.builder_reset(&table)
	strings.write_string(&table, "t_ms")

	busy := make([dynamic]Thread_Total)
	for total in totals {
		if total.last - total.first >= 1_000_000 {
			append(&busy, total)
		}
	}
	totals = busy[:]

	for total in totals {
		fmt.sbprintf(&table, "\t%s", total.name)
	}
	strings.write_byte(&table, '\n')

	for &sample, i in session.samples {
		if i == 0 do continue

		previous := &session.samples[i - 1]
		fmt.sbprintf(&table, "%.1f", sample.time)
		for total in totals {
			before_ns, after_ns: u64
			for thread_cpu in previous.threads[:previous.thread_count] {
				if thread_cpu.id == total.id {
					before_ns = thread_cpu.cpu_ns
				}
			}
			for thread_cpu in sample.threads[:sample.thread_count] {
				if thread_cpu.id == total.id {
					after_ns = thread_cpu.cpu_ns
				}
			}

			cpu_percent: f64 = 0
			if before_ns > 0 && after_ns >= before_ns {
				cpu_percent = f64(after_ns - before_ns) / 1e4 / (sample.time - previous.time)
			}
			fmt.sbprintf(&table, "\t%.1f", cpu_percent)
		}

		strings.write_byte(&table, '\n')
	}

	save(session, "threads.tsv", &table)
}

@(private = "file")
json_str :: proc(builder: ^strings.Builder, text: string) {
	strings.write_byte(builder, '"')
	for char in text {
		switch char {
		case '"':
			strings.write_string(builder, "\\\"")
		case '\\':
			strings.write_string(builder, "\\\\")
		case '\n':
			strings.write_string(builder, "\\n")
		case 0 ..< 0x20:
			fmt.sbprintf(builder, "\\u%04x", int(char))
		case:
			strings.write_rune(builder, char)
		}
	}
	strings.write_byte(builder, '"')
}

@(private = "file")
write_trace :: proc(session: ^Session, zones: []prof.Zones) {
	trace := strings.builder_make()
	strings.write_string(&trace, "{\"displayTimeUnit\":\"ms\",\"traceEvents\":[\n")
	first_event := true

	separate :: proc(trace: ^strings.Builder, first_event: ^bool) {
		if !first_event^ do strings.write_string(trace, ",\n")

		first_event^ = false
	}

	for thread_zones in zones {
		separate(&trace, &first_event)

		thread_name := thread_zones.name
		if thread_name == "" {
			thread_name = session.names[thread_zones.thread_id]
		}
		if thread_name == "" {
			thread_name = fmt.tprintf("thread %d", thread_zones.thread_id)
		}

		fmt.sbprintf(
			&trace,
			"{{\"ph\":\"M\",\"name\":\"thread_name\",\"pid\":1,\"tid\":%d,\"args\":{{\"name\":",
			thread_zones.thread_id,
		)
		json_str(&trace, thread_name)
		strings.write_string(&trace, "}}")

		for event in thread_zones.events {
			if event.start < session.start_ns {
				continue
			}

			separate(&trace, &first_event)
			fmt.sbprintf(&trace, "{{\"ph\":\"X\",\"name\":")
			json_str(&trace, event.name)
			fmt.sbprintf(
				&trace,
				",\"pid\":1,\"tid\":%d,\"ts\":%.3f,\"dur\":%.3f}}",
				thread_zones.thread_id,
				f64(event.start - session.start_ns) / 1000,
				f64(event.duration) / 1000,
			)
		}
	}

	for frame in session.frames {
		separate(&trace, &first_event)
		fmt.sbprintf(
			&trace,
			"{{\"ph\":\"C\",\"name\":\"frame work ms\",\"pid\":1,\"ts\":%.3f,\"args\":{{\"work\":%.3f,\"wait\":%.3f}}}}",
			frame.time * 1000,
			frame_work(frame),
			frame.wait_ms,
		)
	}

	for sample, i in session.samples {
		separate(&trace, &first_event)
		fmt.sbprintf(
			&trace,
			"{{\"ph\":\"C\",\"name\":\"memory MB\",\"pid\":1,\"ts\":%.3f,\"args\":{{\"footprint\":%.1f,\"metal\":%.1f}}}}",
			sample.time * 1000,
			megabytes(sample.footprint),
			megabytes(sample.metal),
		)

		separate(&trace, &first_event)
		fmt.sbprintf(
			&trace,
			"{{\"ph\":\"C\",\"name\":\"gpu %%\",\"pid\":1,\"ts\":%.3f,\"args\":{{\"device\":%d,\"renderer\":%d,\"tiler\":%d}}}}",
			sample.time * 1000,
			sample.gpu[0],
			sample.gpu[1],
			sample.gpu[2],
		)

		if i > 0 {
			previous := session.samples[i - 1]
			cpu_percent :=
				f64(sample.cpu_us - previous.cpu_us) / 10 / (sample.time - previous.time)
			separate(&trace, &first_event)
			fmt.sbprintf(
				&trace,
				"{{\"ph\":\"C\",\"name\":\"process cpu %%\",\"pid\":1,\"ts\":%.3f,\"args\":{{\"cpu\":%.1f}}}}",
				sample.time * 1000,
				cpu_percent,
			)
		}
	}

	for input in session.inputs {
		separate(&trace, &first_event)
		strings.write_string(&trace, "{\"ph\":\"i\",\"s\":\"g\",\"name\":")
		json_str(&trace, fmt.tprintf("%v %s", input.kind, input_text(input)))
		fmt.sbprintf(
			&trace,
			",\"pid\":1,\"tid\":%d,\"ts\":%.3f}}",
			session.main_thread_id,
			input.time * 1000,
		)
	}

	strings.write_string(&trace, "\n]}\n")
	save(session, "trace.json", &trace)
}

@(private = "file")
write_memory :: proc(session: ^Session) {
	table := strings.builder_make()
	fmt.sbprintfln(
		&table,
		"%-9s %-28s %10s %10s %10s %9s",
		"area",
		"what",
		"start MB",
		"end MB",
		"delta MB",
		"count",
	)

	for end_line in session.mem_end {
		start_bytes := 0
		for start_line in session.mem_start {
			if start_line.area == end_line.area && start_line.name == end_line.name {
				start_bytes = start_line.bytes
			}
		}

		delta_sign: f64 = 1
		if end_line.bytes < start_bytes do delta_sign = -1
		delta_mb := megabytes(u64(abs(end_line.bytes - start_bytes))) * delta_sign

		fmt.sbprintfln(
			&table,
			"%-9s %-28s %10.1f %10.1f %+10.1f %9d",
			end_line.area,
			end_line.name,
			megabytes(u64(start_bytes)),
			megabytes(u64(end_line.bytes)),
			delta_mb,
			end_line.count,
		)
	}

	save(session, "memory.txt", &table)
}

@(private = "file")
Zone_Total :: struct {
	thread:    string,
	name:      string,
	count:     int,
	total:     u64,
	max:       u64,
	durations: [dynamic]u64,
}

@(private = "file")
percentile :: proc(sorted_values: []f32, fraction: f64) -> f32 {
	if len(sorted_values) == 0 do return 0

	last := len(sorted_values) - 1
	rank := int(f64(last) * fraction + 0.5)
	return sorted_values[min(rank, last)]
}

@(private = "file")
write_report :: proc(
	session: ^Session,
	zones: []prof.Zones,
	slow: []int,
	stills: []string,
	has_video: bool,
) {
	report := strings.builder_make()
	duration_s := session.end_time / 1000

	build_kind := "optimized"
	if ODIN_DEBUG do build_kind = "debug"

	fmt.sbprintfln(&report, "# Perf trace %s\n", session.stamp)
	fmt.sbprintfln(
		&report,
		"%.1f s recorded in a %.0fx%.0f pt window at %.0fx density, %s build. Times are from the start of the recording; `video.mp4` runs on the same clock (frame k is at k/%d s), give or take a frame.\n",
		duration_s,
		session.size.x,
		session.size.y,
		session.density,
		build_kind,
		REC_FPS,
	)

	fmt.sbprintln(&report, "## Files\n")
	fmt.sbprintln(&report, "- `report.md`: this summary.")
	if has_video {
		fmt.sbprintfln(
			&report,
			"- `video.mp4`: the window at %dx%d, %d fps, %d frames (%d captured). The dot is the mouse, red while pressed. `sheet.png` is 12 frames of it; `slow-*.png` are the slowest frames below.",
			session.video_w,
			session.video_h,
			REC_FPS,
			session.video_frames,
			session.video_captured,
		)
		fmt.sbprintln(
			&report,
			"  A frame at a time: `ffmpeg -ss 12.34 -i video.mp4 -frames:v 1 out.png`.",
		)
	} else {
		fmt.sbprintln(&report, "- No video: ffmpeg was not found, or did not run.")
	}
	fmt.sbprintln(
		&report,
		"- `frames.tsv`: one line per drawn frame: timing, mouse, and the renderer's counters.",
	)
	fmt.sbprintln(
		&report,
		"- `inputs.tsv`: keys, text, clicks, wheel, pinch, resizes and screen changes.",
	)
	fmt.sbprintln(
		&report,
		"- `trace.json`: timing zones per thread, counters and inputs, for https://ui.perfetto.dev or chrome://tracing.",
	)
	fmt.sbprintfln(
		&report,
		"- `resources.tsv`, `threads.tsv`: every %d ms: footprint, process CPU, Metal memory, GPU utilization (system-wide), CPU per thread.",
		REC_SAMPLE_MS,
	)
	fmt.sbprintln(
		&report,
		"- `memory.txt`: the app's memory by what holds it, at the start and the end.",
	)
	fmt.sbprintln(
		&report,
		"- `sample.txt`: macOS `sample` of every thread each 1 ms: a call tree and the functions on top of the stack.\n",
	)

	works := make([]f32, len(session.frames))
	waits := make([]f32, len(session.frames))
	for frame, i in session.frames {
		works[i] = frame_work(frame)
		waits[i] = frame.wait_ms
	}
	slice.sort(works)
	slice.sort(waits)

	busy_frames: f64
	busy_ms: f64
	for i in 1 ..< len(session.frames) {
		gap := session.frames[i].time - session.frames[i - 1].time
		if gap <= BUSY_GAP_MS {
			busy_frames += 1
			busy_ms += gap
		}
	}

	over_60_fps_budget: int
	over_30_fps_budget: int
	for work in works {
		if work > FRAME_BUDGET_60_FPS_MS do over_60_fps_budget += 1
		if work > FRAME_BUDGET_30_FPS_MS do over_30_fps_budget += 1
	}

	busy_fps: f64 = 0
	if busy_ms > 0 {
		busy_fps = busy_frames * 1000 / busy_ms
	}

	fmt.sbprintln(&report, "## Frames\n")
	fmt.sbprintfln(
		&report,
		"%d frames drawn; %.0f fps while busy (frames under 100 ms apart, %.1f s of the %.1f s).\n",
		len(session.frames),
		busy_fps,
		busy_ms / 1000,
		duration_s,
	)
	fmt.sbprintln(
		&report,
		"Work is the main thread's time for a frame without waiting on the GPU or vsync (`step` + `frame` - `wait` in frames.tsv).\n",
	)
	fmt.sbprintln(&report, "| | p50 | p90 | p99 | max |")
	fmt.sbprintln(&report, "|---|---|---|---|---|")
	fmt.sbprintfln(
		&report,
		"| work ms | %.2f | %.2f | %.2f | %.2f |",
		percentile(works, 0.5),
		percentile(works, 0.9),
		percentile(works, 0.99),
		percentile(works, 1),
	)
	fmt.sbprintfln(
		&report,
		"| GPU/vsync wait ms | %.2f | %.2f | %.2f | %.2f |\n",
		percentile(waits, 0.5),
		percentile(waits, 0.9),
		percentile(waits, 0.99),
		percentile(waits, 1),
	)
	fmt.sbprintfln(
		&report,
		"%d frames over 16.7 ms of work, %d over 33.3 ms.\n",
		over_60_fps_budget,
		over_30_fps_budget,
	)

	main_events: []prof.Zone_Event
	for thread_zones in zones {
		if thread_zones.thread_id == session.main_thread_id {
			main_events = thread_zones.events
		}
	}

	fmt.sbprintln(&report, "### Slowest frames\n")
	fmt.sbprintln(
		&report,
		"| t s | video s | work ms | wait ms | nodes | inst | draws | glyph rasters | svg rasters | raster ms | biggest zones |",
	)
	fmt.sbprintln(&report, "|---|---|---|---|---|---|---|---|---|---|---|")
	for slow_idx in slow {
		frame := session.frames[slow_idx]
		stats := frame.stats
		frame_start_ns := session.start_ns + u64(frame.time * 1e6)
		frame_end_ns := frame_start_ns + u64(f64(frame.step_ms + frame.ms) * 1e6)

		frame_events: [dynamic]prof.Zone_Event
		for event in main_events {
			starts_inside := event.start + ZONE_SLACK_NS >= frame_start_ns
			ends_inside := event.start + event.duration <= frame_end_ns + ZONE_SLACK_NS
			is_whole_frame := event.name == "frame"
			if starts_inside && ends_inside && !is_whole_frame {
				append(&frame_events, event)
			}
		}

		slice.sort_by(frame_events[:], proc(a, b: prof.Zone_Event) -> bool {
			return a.duration > b.duration
		})

		biggest_zones := strings.builder_make()
		shown_count := min(len(frame_events), BIGGEST_ZONES_SHOWN)
		for event, i in frame_events[:shown_count] {
			if i > 0 do strings.write_string(&biggest_zones, ", ")
			fmt.sbprintf(&biggest_zones, "%s %.1f", event.name, f64(event.duration) / 1e6)
		}

		fmt.sbprintfln(
			&report,
			"| %.3f | %.2f | %.2f | %.2f | %d | %d | %d | %d | %d | %.1f | %s |",
			frame.time / 1000,
			frame_video_s(frame),
			frame_work(frame),
			frame.wait_ms,
			stats.nodes_visited,
			stats.instances,
			stats.draw_calls,
			stats.glyphs_rastered,
			stats.svgs_rastered,
			f64(stats.raster_us) / 1000,
			strings.to_string(biggest_zones),
		)
	}

	if len(stills) > 0 {
		fmt.sbprintln(&report)
		for name in stills {
			fmt.sbprintfln(&report, "![%s](%s)", name, name)
		}
	}
	fmt.sbprintln(&report)

	fmt.sbprintln(&report, "## Zones\n")
	fmt.sbprintln(
		&report,
		"Hand-placed timers (`prof.zone` in the source), nested: `frame` holds most of the others. `wait for events` is the main loop sleeping, `swapchain wait` is vsync, and `video capture` and `video copy` are this recorder's own cost.\n",
	)

	zone_totals: [dynamic]Zone_Total
	for thread_zones in zones {
		thread_name := thread_zones.name
		if thread_name == "" {
			thread_name = session.names[thread_zones.thread_id]
		}
		if thread_name == "" {
			thread_name = fmt.tprintf("thread %d", thread_zones.thread_id)
		}

		for event in thread_zones.events {
			if event.start < session.start_ns {
				continue
			}

			total_idx := -1
			for zone_total, i in zone_totals {
				if zone_total.thread == thread_name && zone_total.name == event.name {
					total_idx = i
				}
			}

			if total_idx < 0 {
				append(&zone_totals, Zone_Total{thread = thread_name, name = event.name})
				total_idx = len(zone_totals) - 1
			}

			zone_total := &zone_totals[total_idx]
			zone_total.count += 1
			zone_total.total += event.duration
			zone_total.max = max(zone_total.max, event.duration)
			append(&zone_total.durations, event.duration)
		}
	}

	slice.sort_by(zone_totals[:], proc(a, b: Zone_Total) -> bool {
		return a.total > b.total
	})

	fmt.sbprintln(
		&report,
		"| thread | zone | count | total ms | % of time | mean ms | p95 ms | max ms |",
	)
	fmt.sbprintln(&report, "|---|---|---|---|---|---|---|---|")
	for &zone_total in zone_totals {
		slice.sort(zone_total.durations[:])

		last_idx := len(zone_total.durations) - 1
		p95_idx := min(int(f64(last_idx) * 0.95 + 0.5), last_idx)
		total_ms := f64(zone_total.total) / 1e6
		fmt.sbprintfln(
			&report,
			"| %s | %s | %d | %.1f | %.1f | %.3f | %.3f | %.2f |",
			zone_total.thread,
			zone_total.name,
			zone_total.count,
			total_ms,
			total_ms / max(session.end_time, 1) * 100,
			total_ms / f64(zone_total.count),
			f64(zone_total.durations[p95_idx]) / 1e6,
			f64(zone_total.max) / 1e6,
		)
	}
	fmt.sbprintln(&report)

	fmt.sbprintln(&report, "## CPU, memory and GPU\n")
	if len(session.samples) >= 2 {
		first_sample := session.samples[0]
		last_sample := session.samples[len(session.samples) - 1]

		peak_footprint: u64
		peak_metal: u64
		peak_gpu: i32
		gpu_sum: f64
		peak_cpu: f64
		for sample, i in session.samples {
			peak_footprint = max(peak_footprint, sample.footprint)
			peak_metal = max(peak_metal, sample.metal)
			peak_gpu = max(peak_gpu, sample.gpu[0])
			gpu_sum += f64(sample.gpu[0])

			window_start := i
			for window_start > 0 {
				earlier := session.samples[window_start - 1].time
				if sample.time - earlier > PEAK_WINDOW_MS do break

				window_start -= 1
			}

			if window_start < i {
				window_sample := session.samples[window_start]
				cpu_percent :=
					f64(sample.cpu_us - window_sample.cpu_us) /
					10 /
					(sample.time - window_sample.time)
				peak_cpu = max(peak_cpu, cpu_percent)
			}
		}

		fmt.sbprintln(&report, "| | start | end | peak |")
		fmt.sbprintln(&report, "|---|---|---|---|")
		fmt.sbprintfln(
			&report,
			"| footprint MB | %.0f | %.0f | %.0f |",
			megabytes(first_sample.footprint),
			megabytes(last_sample.footprint),
			megabytes(peak_footprint),
		)
		fmt.sbprintfln(
			&report,
			"| Metal allocated MB | %.0f | %.0f | %.0f |\n",
			megabytes(first_sample.metal),
			megabytes(last_sample.metal),
			megabytes(peak_metal),
		)

		recorded_ms := max(last_sample.time - first_sample.time, 1)
		average_cpu := f64(last_sample.cpu_us - first_sample.cpu_us) / 10 / recorded_ms
		fmt.sbprintfln(
			&report,
			"Process CPU: %.0f%% of one core on average, %.0f%% at most over a second (includes the recorder's own threads and `sample`'s pauses).",
			average_cpu,
			peak_cpu,
		)
		fmt.sbprintfln(
			&report,
			"GPU (whole machine, other apps included): %.0f%% busy on average, %d%% at most.\n",
			gpu_sum / f64(len(session.samples)),
			peak_gpu,
		)

		fmt.sbprintln(&report, "| thread | CPU ms | avg % of a core | peak % over 1 s |")
		fmt.sbprintln(&report, "|---|---|---|---|")
		for total in thread_totals(session) {
			cpu_ms := f64(total.last - total.first) / 1e6
			if cpu_ms < 1 do continue

			average_percent := cpu_ms / recorded_ms * 100
			fmt.sbprintfln(
				&report,
				"| %s | %.0f | %.1f | %.0f |",
				total.name,
				cpu_ms,
				average_percent,
				total.peak,
			)
		}
		fmt.sbprintln(&report)
	}

	fmt.sbprintln(&report, "### Memory by what holds it (memory.txt)\n")
	fmt.sbprintln(&report, "| area | what | start MB | end MB |")
	fmt.sbprintln(&report, "|---|---|---|---|")
	for end_line in session.mem_end {
		start_bytes := 0
		for start_line in session.mem_start {
			if start_line.area == end_line.area && start_line.name == end_line.name {
				start_bytes = start_line.bytes
			}
		}

		if max(start_bytes, end_line.bytes) < MEMORY_REPORT_MIN_BYTES {
			continue
		}

		fmt.sbprintfln(
			&report,
			"| %s | %s | %.1f | %.1f |",
			end_line.area,
			end_line.name,
			megabytes(u64(start_bytes)),
			megabytes(u64(end_line.bytes)),
		)
	}
	fmt.sbprintln(&report)

	fmt.sbprintln(&report, "## Inputs\n")
	if len(session.inputs) == 0 do fmt.sbprintln(&report, "None.")

	shown := 0
	for input in session.inputs {
		if input.kind == .Wheel || input.kind == .Pinch {
			continue
		}

		if shown == INPUTS_SHOWN {
			fmt.sbprintln(&report, "- … the rest is in inputs.tsv")
			break
		}

		fmt.sbprintfln(
			&report,
			"- %.2f s: %v %s at %.0f,%.0f",
			input.time / 1000,
			input.kind,
			input_text(input),
			input.position.x,
			input.position.y,
		)
		shown += 1
	}

	wheels: int
	pinches: int
	for input in session.inputs {
		if input.kind == .Wheel do wheels += 1
		if input.kind == .Pinch do pinches += 1
	}

	if wheels + pinches > 0 {
		fmt.sbprintfln(
			&report,
			"\n%d frames with wheel input and %d with pinches; inputs.tsv has each.",
			wheels,
			pinches,
		)
	}
	fmt.sbprintln(&report)

	fmt.sbprintln(&report, "## Where the CPU went (sample.txt)\n")
	sample_path := fmt.tprintf("%s/sample.txt", session.dir)
	data, err := os.read_entire_file(sample_path, context.allocator)
	if err != nil {
		fmt.sbprintln(&report, "`sample` did not write its report.")
	} else {
		text := string(data)
		if top_of_stack_at := strings.index(text, "Sort by top of stack"); top_of_stack_at >= 0 {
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
				&report,
				"Functions on top of the stack, in samples (1 ms each), all threads, without threads sleeping in the kernel:\n",
			)
			fmt.sbprintln(&report, "```")

			listed := 0
			top_lines := strings.split_lines(text[top_of_stack_at:])
			next_line: for line in top_lines[1:] {
				if strings.trim_space(line) == "" {
					break
				}

				for idle_function in IDLE {
					if strings.contains(line, idle_function) {
						continue next_line
					}
				}

				fmt.sbprintln(&report, line)
				listed += 1
				if listed == TOP_FUNCTIONS_SHOWN {
					break
				}
			}

			fmt.sbprintln(&report, "```")
		}

		if !ODIN_DEBUG {
			fmt.sbprintln(
				&report,
				"\nThe optimized build has no frame pointers, so the call tree in sample.txt stops at the first Odin function; the dev build (`mise dev`) has whole stacks.",
			)
		}
	}

	save(session, "report.md", &report)
}
