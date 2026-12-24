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

// A frame more than this many refreshes after the one before was late enough to see.
@(private = "file")
LATE_REFRESHES :: 2

@(private = "file")
LONG_GAP_MS :: 50

@(private = "file")
GPU_CLIENTS_MAX :: 64

@(private = "file")
GPU_PROCESSES_SHOWN :: 8

@(private = "file")
GPU_BUSY_PERCENT :: 80

@(private = "file")
WORK_FRAMES_SHOWN :: 5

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
	// Input arrived or the camera moved: the user was waiting on this frame.
	active:  bool,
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
	gpu_clients:  []prof.Gpu_Client,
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
	pid:              i32,
	period_ms:        f64,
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
	gpu_names:        map[i32]string,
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
	session.pid = i32(posix.getpid())
	session.period_ms = 1000.0 / 60
	if render.host.gpu != nil {
		session.period_ms = dui.frame_timing(render.host.gpu).period_ms
	}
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

rec_frame :: proc(step_start, step_ms, frame_ms: f64, active: bool) {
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
		active  = active,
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

	return render.video_tick()
}

rec_idle :: proc() {
	when !DESIGNOBO_DEV {
		return
	}
	if recorder.state != .On do return

	if wait := render.video_tick(); wait >= 0 do wake_in(wait)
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
	session.gpu_names = make(map[i32]string)
	gpu_reader := prof.gpu_stats_open()
	gpu_clients: [GPU_CLIENTS_MAX]prof.Gpu_Client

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
		client_count := prof.gpu_clients(&gpu_reader, gpu_clients[:], &session.gpu_names)
		sample.gpu_clients = slice.clone(gpu_clients[:client_count])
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

	late := late_frames(session)
	still_frames := make([dynamic]int)
	for late_frame in late[:min(len(late), REC_STILLS)] {
		append(&still_frames, late_frame.index)
	}
	if len(still_frames) == 0 {
		append(&still_frames, ..slowest(session)[:])
	}

	stills: [dynamic]string
	if has_video {
		sheet_every := max(session.video_frames / SHEET_FRAMES, 1)
		sheet_command := fmt.ctprintf(
			"'%s' -nostdin -loglevel error -y -i '%s' -vf \"select=not(mod(n\\,%d)),scale=640:-2,tile=4x3\" -frames:v 1 -fps_mode vfr '%s/sheet.png'",
			session.ffmpeg_path,
			video_path,
			sheet_every,
			session.dir,
		)
		libc.system(sheet_command)

		for i in 0 ..< min(len(still_frames), REC_STILLS) {
			frame := session.frames[still_frames[i]]
			video_at := frame_video_s(frame)
			still_name := fmt.tprintf("late-%d-%.2fs.png", i + 1, video_at)

			last_frame_at := max(f64(session.video_frames) / REC_FPS - 0.04, 0)
			still_command := fmt.ctprintf(
				"'%s' -nostdin -loglevel error -y -ss %.3f -i '%s' -frames:v 1 '%s/%s'",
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

	write_report(session, zones, late, stills[:], has_video)

	latest: cstring = REC_ROOT + "/latest"
	posix.unlink(latest)
	posix.symlink(strings.clone_to_cstring(session.stamp), latest)

	intrinsics.atomic_store(&session.finished, true)
	wake := sdl.Event {
		type = .USER,
	}
	_ = sdl.PushEvent(&wake)
}

// When the frame went to the screen, in ms since the start.
@(private = "file")
frame_shown :: proc(frame: Rec_Frame) -> f64 {
	return frame.time + f64(frame.step_ms) + f64(frame.ms)
}

@(private = "file")
frame_video_s :: proc(frame: Rec_Frame) -> f64 {
	return frame_shown(frame) / 1000
}

@(private = "file")
Late_Frame :: struct {
	index:    int,
	interval: f64,
}

// Frames in a run of input or camera motion, by how long after the frame before they reached the
// screen, longest first. An interaction's run ends with settle frames that aren't active, so the
// pause before the next one isn't counted.
@(private = "file")
late_frames :: proc(session: ^Session) -> []Late_Frame {
	found := make([dynamic]Late_Frame)
	for i in 1 ..< len(session.frames) {
		frame := session.frames[i]
		previous := session.frames[i - 1]
		if !frame.active || !previous.active do continue

		append(&found, Late_Frame{i, frame_shown(frame) - frame_shown(previous)})
	}

	slice.sort_by(found[:], proc(a, b: Late_Frame) -> bool {
		return a.interval > b.interval
	})
	return found[:]
}

@(private = "file")
Gpu_Window :: struct {
	ms:       f64,
	own_ms:   f64,
	other_ms: f64,
	by_pid:   map[i32]f64,
}

// The GPU time each process used in the samples overlapping from_ms..to_ms.
@(private = "file")
gpu_window :: proc(session: ^Session, from_ms, to_ms: f64) -> Gpu_Window {
	window := Gpu_Window {
		by_pid = make(map[i32]f64),
	}

	for i in 1 ..< len(session.samples) {
		previous := session.samples[i - 1]
		sample := session.samples[i]
		if sample.time <= from_ms || previous.time >= to_ms do continue

		window.ms += sample.time - previous.time
		for client in sample.gpu_clients {
			for before in previous.gpu_clients {
				if before.pid != client.pid || client.gpu_ns < before.gpu_ns do continue

				used_ms := f64(client.gpu_ns - before.gpu_ns) / 1e6
				window.by_pid[client.pid] += used_ms
				if client.pid == session.pid {
					window.own_ms += used_ms
				} else {
					window.other_ms += used_ms
				}
			}
		}
	}

	return window
}

@(private = "file")
busiest_other :: proc(session: ^Session, window: Gpu_Window) -> (name: string, ms: f64) {
	pid: i32 = -1
	for client_pid, used_ms in window.by_pid {
		if client_pid != session.pid && used_ms > ms {
			pid, ms = client_pid, used_ms
		}
	}
	if pid < 0 do return "", 0

	return gpu_name(session, pid), ms
}

@(private = "file")
gpu_name :: proc(session: ^Session, pid: i32) -> string {
	if pid == session.pid do return "Designobo (this app)"

	name := session.gpu_names[pid]
	if name == "" do name = "?"
	return fmt.tprintf("%s (%d)", name, pid)
}

@(private = "file")
percent_of :: proc(part, whole: f64) -> f64 {
	if whole <= 0 do return 0
	return part / whole * 100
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
		"t_ms\tvideo_s\tinterval_ms\tactive\tstep_ms\tframe_ms\twork_ms\twait_ms\tscreen\tmouse_x\tmouse_y\tdown\tnodes_visited\tinstances\tdraw_calls\tglyphs_drawn\tglyphs_vector\tglyphs_rastered\tsvgs_rastered\traster_px\traster_us\tflush_us\tframes\tnodes\ttext_nodes\tscene_mb\tcache_mb\timage_mb\timages_evicted\tatlas_pages\tsvg_pages",
	)

	for frame, i in session.frames {
		stats := frame.stats
		interval: f64
		if i > 0 do interval = frame_shown(frame) - frame_shown(session.frames[i - 1])

		fmt.sbprintfln(
			&table,
			"%.2f\t%.3f\t%.2f\t%d\t%.3f\t%.3f\t%.3f\t%.3f\t%v\t%.0f\t%.0f\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%d\t%.1f\t%.1f\t%.1f\t%d\t%d\t%d",
			frame.time,
			frame_video_s(frame),
			interval,
			int(frame.active),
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
		"t_ms\tfootprint_mb\tcpu_pct\tmetal_mb\tgpu_device_pct\tgpu_renderer_pct\tgpu_tiler_pct\tgpu_system_mem_mb\tdesignobo_gpu_ms\tother_gpu_ms\tbusiest_other\tbusiest_other_gpu_ms",
	)

	for sample, i in session.samples {
		cpu_percent: f64
		window: Gpu_Window
		if i > 0 {
			previous := session.samples[i - 1]
			cpu_percent = f64(sample.cpu_us - previous.cpu_us) / 10 / (sample.time - previous.time)
			window = gpu_window(session, previous.time + 0.001, sample.time)
		}
		other_name, other_ms := busiest_other(session, window)

		fmt.sbprintfln(
			&table,
			"%.1f\t%.1f\t%.1f\t%.1f\t%d\t%d\t%d\t%.0f\t%.2f\t%.2f\t%s\t%.2f",
			sample.time,
			megabytes(sample.footprint),
			cpu_percent,
			megabytes(sample.metal),
			sample.gpu[0],
			sample.gpu[1],
			sample.gpu[2],
			megabytes(sample.gpu_mem),
			window.own_ms,
			window.other_ms,
			other_name,
			other_ms,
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
			window := gpu_window(session, previous.time + 0.001, sample.time)
			separate(&trace, &first_event)
			fmt.sbprintf(
				&trace,
				"{{\"ph\":\"C\",\"name\":\"gpu ms by process\",\"pid\":1,\"ts\":%.3f,\"args\":{{\"designobo\":%.2f,\"others\":%.2f}}}}",
				sample.time * 1000,
				window.own_ms,
				window.other_ms,
			)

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
Late_Cause :: enum u8 {
	Main_Between,
	Main_Work,
	Gpu_Self,
	Gpu_Others,
	Gpu_Wait,
}

@(private = "file")
LATE_CAUSE_TEXT := [Late_Cause]string {
	.Main_Between = "the main thread was busy or asleep between frames (see the zones)",
	.Main_Work    = "the main thread's work in the frame",
	.Gpu_Self     = "waiting on the GPU, busy with this app's own drawing",
	.Gpu_Others   = "waiting on the GPU, busy with other processes",
	.Gpu_Wait     = "waiting on the GPU or vsync, with the GPU not busy",
}

@(private = "file")
Late_Found :: struct {
	cause: Late_Cause,
	gpu:   Gpu_Window,
}

// The biggest of the interval's parts, and for a wait whether the GPU was full and with whom.
@(private = "file")
late_cause :: proc(session: ^Session, late_frame: Late_Frame) -> Late_Found {
	frame := session.frames[late_frame.index]
	previous := session.frames[late_frame.index - 1]
	shown_before := frame_shown(previous)
	found := Late_Found {
		gpu = gpu_window(session, shown_before, frame_shown(frame)),
	}

	between := frame.time - shown_before
	work := f64(frame_work(frame))
	wait := f64(frame.wait_ms)

	switch {
	case between >= work && between >= wait:
		found.cause = .Main_Between
	case work >= wait:
		found.cause = .Main_Work
	case percent_of(found.gpu.own_ms + found.gpu.other_ms, found.gpu.ms) < GPU_BUSY_PERCENT:
		found.cause = .Gpu_Wait
	case found.gpu.other_ms > found.gpu.own_ms:
		found.cause = .Gpu_Others
	case:
		found.cause = .Gpu_Self
	}

	return found
}

// The main thread's longest zones within from_ms..to_ms, without the frame zone that holds them.
@(private = "file")
biggest_zones :: proc(
	session: ^Session,
	main_events: []prof.Zone_Event,
	from_ms, to_ms: f64,
) -> string {
	from_ns := session.start_ns + u64(max(from_ms, 0) * 1e6)
	to_ns := session.start_ns + u64(max(to_ms, 0) * 1e6)

	inside: [dynamic]prof.Zone_Event
	for event in main_events {
		starts_inside := event.start + ZONE_SLACK_NS >= from_ns
		ends_inside := event.start + event.duration <= to_ns + ZONE_SLACK_NS
		if starts_inside && ends_inside && event.name != "frame" {
			append(&inside, event)
		}
	}

	slice.sort_by(inside[:], proc(a, b: prof.Zone_Event) -> bool {
		return a.duration > b.duration
	})

	zones_text := strings.builder_make()
	for event, i in inside[:min(len(inside), BIGGEST_ZONES_SHOWN)] {
		if i > 0 do strings.write_string(&zones_text, ", ")
		fmt.sbprintf(&zones_text, "%s %.1f", event.name, f64(event.duration) / 1e6)
	}

	return strings.to_string(zones_text)
}

@(private = "file")
write_gpu_processes :: proc(report: ^strings.Builder, session: ^Session, recording: Gpu_Window) {
	fmt.sbprintln(report, "## GPU by process\n")
	if len(session.gpu_names) == 0 || recording.ms <= 0 {
		fmt.sbprintln(report, "The GPU driver gave no per-process times on this Mac.\n")
		return
	}

	fmt.sbprintln(
		report,
		"GPU time each process used while recording, from the GPU driver's per-process counters (Activity Monitor's GPU column). Percent is of the recording's time; processes' GPU work can overlap.\n",
	)

	Used :: struct {
		pid: i32,
		ms:  f64,
	}
	used := make([dynamic]Used)
	for pid, ms in recording.by_pid {
		append(&used, Used{pid, ms})
	}
	slice.sort_by(used[:], proc(a, b: Used) -> bool {
		return a.ms > b.ms
	})

	fmt.sbprintln(report, "| process | GPU ms | % of the time |")
	fmt.sbprintln(report, "|---|---|---|")
	for process, i in used {
		if i >= GPU_PROCESSES_SHOWN && process.pid != session.pid do continue

		fmt.sbprintfln(
			report,
			"| %s | %.1f | %.1f |",
			gpu_name(session, process.pid),
			process.ms,
			percent_of(process.ms, recording.ms),
		)
	}

	if len(session.frames) > 0 {
		fmt.sbprintfln(
			report,
			"\nThis app: %.2f ms of GPU per drawn frame on average, the recorder's video copies included.",
			recording.own_ms / f64(len(session.frames)),
		)
	}
	fmt.sbprintln(report)
}

@(private = "file")
write_report :: proc(
	session: ^Session,
	zones: []prof.Zones,
	late: []Late_Frame,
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
			"- `video.mp4`: the window at %dx%d, %d fps, %d frames (%d captured). The dot is the mouse, red while pressed. `sheet.png` is 12 frames of it; `late-*.png` are the latest frames below.",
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
		"- `resources.tsv`, `threads.tsv`: every %d ms: footprint, process CPU, Metal memory, GPU utilization (system-wide), GPU ms used by this app and by others, CPU per thread.",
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

	main_events: []prof.Zone_Event
	for thread_zones in zones {
		if thread_zones.thread_id == session.main_thread_id {
			main_events = thread_zones.events
		}
	}

	late_ms := max(session.period_ms * LATE_REFRESHES, 1)
	late_count, long_count: int
	for late_frame in late {
		if late_frame.interval > late_ms do late_count += 1
		if late_frame.interval > LONG_GAP_MS do long_count += 1
	}

	recording := gpu_window(session, 0, session.end_time)

	fmt.sbprintln(&report, "## Summary\n")
	if len(late) == 0 {
		fmt.sbprintln(
			&report,
			"No input or camera motion while recording, so no frame counts as late.\n",
		)
	} else {
		fmt.sbprintfln(
			&report,
			"While you were doing something, %d of %d frames came over %d refreshes (%.0f ms) after the one before, %d over %d ms.",
			late_count,
			len(late),
			LATE_REFRESHES,
			late_ms,
			long_count,
			LONG_GAP_MS,
		)

		causes: [Late_Cause]int
		for late_frame in late {
			if late_frame.interval <= late_ms do continue

			causes[late_cause(session, late_frame).cause] += 1
		}
		for count, cause in causes {
			if count == 0 do continue

			fmt.sbprintfln(&report, "- %d late frames: %s", count, LATE_CAUSE_TEXT[cause])
		}
		fmt.sbprintln(&report)
	}

	if len(session.gpu_names) > 0 && recording.ms > 0 {
		other_name, other_ms := busiest_other(session, recording)
		fmt.sbprintfln(
			&report,
			"GPU: this app used it %.0f%% of the time, other processes %.0f%% (most: %s, %.0f%%). See GPU by process.\n",
			percent_of(recording.own_ms, recording.ms),
			percent_of(recording.other_ms, recording.ms),
			other_name,
			percent_of(other_ms, recording.ms),
		)
	}

	works := make([]f32, len(session.frames))
	waits := make([]f32, len(session.frames))
	for frame, i in session.frames {
		works[i] = frame_work(frame)
		waits[i] = frame.wait_ms
	}
	slice.sort(works)
	slice.sort(waits)

	intervals := make([]f32, len(late))
	for late_frame, i in late {
		intervals[i] = f32(late_frame.interval)
	}
	slice.sort(intervals)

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
		"%d frames drawn; %.0f fps while busy (frames under 100 ms apart, %.1f s of the %.1f s). The display refreshes every %.1f ms.\n",
		len(session.frames),
		busy_fps,
		busy_ms / 1000,
		duration_s,
		session.period_ms,
	)
	fmt.sbprintln(
		&report,
		"Interval is the time from one frame reaching the screen to the next, for frames drawn while input arrived or the camera moved: what you feel. Work is the main thread's time for a frame without waiting on the GPU or vsync (`step` + `frame` - `wait` in frames.tsv).\n",
	)
	fmt.sbprintln(&report, "| | p50 | p90 | p99 | max |")
	fmt.sbprintln(&report, "|---|---|---|---|---|")
	if len(intervals) > 0 {
		fmt.sbprintfln(
			&report,
			"| interval ms, while active | %.2f | %.2f | %.2f | %.2f |",
			percentile(intervals, 0.5),
			percentile(intervals, 0.9),
			percentile(intervals, 0.99),
			percentile(intervals, 1),
		)
	}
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

	fmt.sbprintln(&report, "### Latest frames\n")
	fmt.sbprintln(
		&report,
		"The longest intervals while active, split into the main thread's time between frames (`before`: the loop sleeping, or work outside the frame such as `load frames` and `outside changes`), its work in the frame and its wait on the GPU and vsync. GPU columns are the share of the GPU's time each used in the samples around the interval. Zones are the main thread's over the whole interval.\n",
	)
	if len(late) == 0 {
		fmt.sbprintln(&report, "None.\n")
	} else {
		fmt.sbprintln(
			&report,
			"| t s | video s | interval ms | before ms | work ms | wait ms | GPU this app | GPU others | busiest other | likely cause | biggest zones |",
		)
		fmt.sbprintln(&report, "|---|---|---|---|---|---|---|---|---|---|---|")
		for late_frame in late[:min(len(late), REC_SLOW)] {
			frame := session.frames[late_frame.index]
			previous := session.frames[late_frame.index - 1]
			found := late_cause(session, late_frame)
			other_name, other_ms := busiest_other(session, found.gpu)
			fmt.sbprintfln(
				&report,
				"| %.3f | %.2f | %.1f | %.1f | %.2f | %.2f | %.0f%% | %.0f%% | %s %.0f%% | %v | %s |",
				frame.time / 1000,
				frame_video_s(frame),
				late_frame.interval,
				frame.time - frame_shown(previous),
				frame_work(frame),
				frame.wait_ms,
				percent_of(found.gpu.own_ms, found.gpu.ms),
				percent_of(found.gpu.other_ms, found.gpu.ms),
				other_name,
				percent_of(other_ms, found.gpu.ms),
				found.cause,
				biggest_zones(session, main_events, frame_shown(previous), frame_shown(frame)),
			)
		}
	}

	if len(stills) > 0 {
		fmt.sbprintln(&report)
		for name in stills {
			fmt.sbprintfln(&report, "![%s](%s)", name, name)
		}
	}
	fmt.sbprintln(&report)

	fmt.sbprintln(&report, "### Most main-thread work\n")
	fmt.sbprintln(
		&report,
		"| t s | video s | work ms | wait ms | nodes | inst | draws | glyph rasters | svg rasters | raster ms | biggest zones |",
	)
	fmt.sbprintln(&report, "|---|---|---|---|---|---|---|---|---|---|---|")
	for slow_idx in slowest(session)[:min(len(session.frames), WORK_FRAMES_SHOWN)] {
		frame := session.frames[slow_idx]
		stats := frame.stats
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
			biggest_zones(session, main_events, frame.time, frame_shown(frame)),
		)
	}
	fmt.sbprintln(&report)

	write_gpu_processes(&report, session, recording)

	fmt.sbprintln(&report, "## Zones\n")
	fmt.sbprintln(
		&report,
		"Hand-placed timers (`prof.zone` in the source), nested: `frame` holds most of the others. `wait for events` is the main loop sleeping, `swapchain wait` is vsync, and `video capture` and `video copy` are this recorder's own cost (it never waits on the GPU).\n",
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
