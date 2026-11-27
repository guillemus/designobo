package designobo

import "app:arena"
import "app:look"
import "app:platform"
import "app:render"
import "app:theme"
import "core:c/libc"
import "core:fmt"
import "core:hash"
import "core:image"
import "core:image/png"
import "core:mem/virtual"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:time"
import "libs:dui"
import sdl "libs:dui/libs/sdl3"

// Driving the app without a person, for checking it end to end: $DESIGNOBO_DO holds steps,
// ; apart, or `designobo ctl` sends them to a running app. Each step takes at least a frame, and
// input arrives as real input would (a click is a press one frame and a release the next).
//
//   snapshot                 list what's on screen to aim at: e1 button "Focus" 1392,28
//   shot:path.png            save the next frame (path.tif: uncompressed RGBA, much quicker)
//   record:path.mp4  stop    record a video, and a contact sheet beside it (see record_start)
//   record:path.mp4,real     every frame as it happened, in real time, each one in path.log
//   caption:text             show text over the recording (caption: clears it)
//   note:text  log:text      put a line in the recording's log; a note shows on the video too
//   ticker:off|on            the last steps, shown small at the bottom of recordings (on)
//   size:WxH                 resize the window
//   home  open:name  page:name  select:id,id  tool:move|hand  fit
//   click:P  dbl:P  rclick:P  hover:P  move:P  glide:P[,ms]  down:P  up:P
//   drag:P,P[,ms]            press, move there over ms (default 300), release
//   back  forward            the mouse's side buttons
//   drop:x,y,path            drop a file on the window, as from Finder
//   type:text  key:cmd+z|shift+1|enter|esc|backspace|delete|tab|left|...|a-z|0-9|=|-
//   notch:n[,x,y[,1]]        a mouse wheel's n notches (down when negative); 1: with cmd, to zoom
//   wheel:dx,dy[,x,y]  zoom:dy,x,y (cmd+wheel)  pinch:scale,x,y  pan:dx,dy,ms (a glide)
//   expect:@T  expect:!@T    fail unless T is on screen (or isn't)
//   wait[:ms]  idle[:max_s] (until images and fonts are in and nothing moves)
//   hold:ms                  wait real time, frames keep running, the app's clock untouched
//   visit:name               page:name without waiting for it to settle
//   cam:u,v,zoom             centre the canvas on a point of the page's bounds (0..1), at a zoom
//   camfit:u,v,k             the same at k times the zoom that fits the page
//   camon:n,zoom             centre the canvas on the page's nth screen, at a zoom
//   board:PAGE  boardfit[:IDS]  boxes:path  issues:path   the page alone, fitted, for the CLI
//   state  layers  quit
//
// A point P is x,y or @T, a target from the snapshot: @e12 (its ref), @Focus (a label, exact,
// then its start, then anywhere in it), @layer:Headline (a role too), @Nav item#2 (the second).
// A step aiming at a target waits for the screen to settle first, and fails when nothing matches:
// it says "error: ..." and drops the steps after it. While recording, the pointer travels to a
// target before clicking and text is typed a key at a time, as a person would; and every step
// and what it said goes to path.log beside the video, at its time in the video.

Script :: struct {
	steps:             [dynamic]string,
	steps_arena:       virtual.Arena,
	next_step:         int,
	pending:           [dynamic]string,
	running:           bool,
	wait_until:        f64,
	idle_since:        f64,
	hold_until:        f64,
	shot:              string,
	shot_mem:          Swap,
	shot_size:         [2]u32,
	record:            ^libc.FILE,
	record_w:          u32,
	record_h:          u32,
	record_frames:     int,
	record_real:       bool,
	record_sunk:       int,
	record_start_ms:   f64,
	record_wall_ms:    f64,
	record_last_ms:    f64, // real ms when the last frame was taken
	record_path:       string,
	record_mem:        Swap,
	tail_frames:       int, // frames still to record after the last thing that happened
	caption:           string, // shown over recordings
	caption_mem:       Swap,
	added_steps:       [dynamic]string, // steps the running step adds, to run next
	snapshot_refs:     [dynamic]Ref, // the last snapshot's, e1 first
	snapshot_refs_mem: Swap,
	settled:           bool, // the screen settled for the step about to aim at a target
	idle_max:          f64,
	failed:            bool,
	record_log:        ^libc.FILE, // the recording's
	ticker:            [3]string, // the last steps, newest last
	ticker_mem:        Swap,
	no_ticker:         bool,
}

script: Script

Ref :: struct {
	id:    u64,
	role:  string,
	label: string,
}

RECORD_FPS :: 30
RECORD_TAIL :: 15

@(private = "file")
RECORD_FRAME_MS :: 1000.0 / RECORD_FPS

@(private = "file")
SETTLE_MAX_S :: 15

@(private = "file")
OPEN_SETTLE_MAX_S :: 60

@(private = "file")
NOTCH_WHEEL :: 10

@(private = "file")
NOTCH_PX :: 40

@(private = "file")
GLIDE_MIN_MS :: 250

@(private = "file")
GLIDE_MAX_MS :: 800

@(private = "file")
GLIDE_MS_PER_POINT :: 0.45

@(private = "file")
TRAVEL_MIN_DISTANCE :: 3

@(private = "file")
SNAPSHOT_LABEL_MAX :: 60

script_load :: proc(steps_text: string) {
	allocator := arena.reset(&script.steps_arena)
	clear(&script.steps)
	clear(&script.pending)
	clear(&script.added_steps)

	for part in strings.split(steps_text, ";", context.temp_allocator) {
		step := strings.trim_space(part)
		if step != "" {
			append(&script.steps, strings.clone(step, allocator))
		}
	}

	script.next_step = 0
	script.running = true
	script.failed = false
}

script_init :: proc() {
	steps_text := os.get_env("DESIGNOBO_DO", context.temp_allocator)
	if strings.has_prefix(steps_text, "@") {
		file_bytes, err := os.read_entire_file(steps_text[1:], context.temp_allocator)
		if err != nil {
			die("DESIGNOBO_DO file")
		}

		steps_text = string(file_bytes)
	}

	if steps_text != "" {
		script_load(steps_text)
	}
}

@(private = "file")
parse_numbers :: proc(text: string) -> [dynamic]f32 {
	out := make([dynamic]f32, tick_alloc())
	for part in strings.split(text, ",", tick_alloc()) {
		number, _ := strconv.parse_f32(strings.trim_space(part))
		append(&out, number)
	}

	return out
}

// Scripted input goes the way the OS's does, through platform_event, so dui's Window takes it too.
feed_move :: proc(at: [2]f32) {
	event: sdl.Event
	event.type = .MOUSE_MOTION
	event.motion.x = at.x
	event.motion.y = at.y
	platform.platform_event(&event)
}

feed_button :: proc(button: u8, down: bool, at: [2]f32, clicks := 1) {
	event: sdl.Event
	event.type = down ? .MOUSE_BUTTON_DOWN : .MOUSE_BUTTON_UP
	event.button.button = button
	event.button.down = down
	event.button.clicks = u8(clicks)
	event.button.x = at.x
	event.button.y = at.y
	platform.platform_event(&event)
}

// A key goes down and up in the same tick, as a tap.
feed_key :: proc(key: sdl.Keycode, mods: Mods) {
	keymod: sdl.Keymod
	if .Shift in mods {
		keymod += {.LSHIFT}
	}
	if .Ctrl in mods {
		keymod += {.LCTRL}
	}
	if .Alt in mods {
		keymod += {.LALT}
	}
	if .Cmd in mods {
		keymod += {.LGUI}
	}

	event: sdl.Event
	event.type = .KEY_DOWN
	event.key.key = key
	event.key.mod = keymod
	event.key.down = true
	platform.platform_event(&event)
	event.type = .KEY_UP
	event.key.down = false
	platform.platform_event(&event)
}

key_named :: proc(spec: string) -> (sdl.Keycode, Mods) {
	mods: Mods
	name := spec
	for {
		plus_at := strings.index_byte(name, '+')
		if plus_at <= 0 {
			break
		}

		switch name[:plus_at] {
		case "cmd":
			mods += {.Cmd}
		case "shift":
			mods += {.Shift}
		case "alt":
			mods += {.Alt}
		case "ctrl":
			mods += {.Ctrl}
		}

		name = name[plus_at + 1:]
	}

	switch name {
	case "enter":
		return sdl.K_RETURN, mods
	case "esc":
		return sdl.K_ESCAPE, mods
	case "tab":
		return sdl.K_TAB, mods
	case "backspace":
		return sdl.K_BACKSPACE, mods
	case "delete":
		return sdl.K_DELETE, mods
	case "left":
		return sdl.K_LEFT, mods
	case "right":
		return sdl.K_RIGHT, mods
	case "up":
		return sdl.K_UP, mods
	case "down":
		return sdl.K_DOWN, mods
	case "space":
		return sdl.K_SPACE, mods
	}

	if len(name) == 1 {
		key_char := name[0]
		if key_char >= 'A' && key_char <= 'Z' {
			key_char += 'a' - 'A'
		}

		return sdl.Keycode(key_char), mods
	}

	return 0, mods
}

// Feeds this frame's part of the current step.
script_step :: proc() {
	if !script.running {
		return
	}

	if script.wait_until > 0 {
		if now() < script.wait_until {
			// A wait passes a frame at a time on the app's clock instead of sleeping.
			if !render.clock.virtual {
				render.clock.offset += RECORD_FRAME_MS
			}
			return
		}

		script.wait_until = 0
	}

	if script.hold_until > 0 {
		if render.real_ms() < script.hold_until {
			return
		}

		script.hold_until = 0
	}

	if script.idle_since > 0 {
		settled :=
			render.pending_loads() == 0 &&
			!render.state.more_frames &&
			!clock.busy &&
			len(render.host.image_requests) == 0 &&
			len(render.host.font_requests) == 0 &&
			!fonts_pending()
		if !settled && now() - script.idle_since < script.idle_max {
			return
		}

		if !settled && script.idle_max >= SETTLE_MAX_S {
			say(
				"idle: gave up after %.0f s: %d loads pending, more frames %v, ui busy %v, %d images and %d fonts asked",
				script.idle_max,
				render.pending_loads(),
				render.state.more_frames,
				clock.busy,
				len(render.host.image_requests),
				len(render.host.font_requests),
			)
		}

		script.idle_since = 0
	}

	if len(script.pending) > 0 {
		run(pop_front(&script.pending))
	} else if script.next_step >= len(script.steps) {
		if control.enabled {
			control_done()
		} else {
			platform.state.quit = true
		}
		return
	} else {
		step := script.steps[script.next_step]
		script.next_step += 1
		trace_step(script.next_step, step)
		log_step(step)
		run(step)
	}

	inject_at(&script.pending, 0, ..script.added_steps[:])
	clear(&script.added_steps)
}

// Queues a step to run right after the current one, before anything already queued.
later :: proc(format: string, args: ..any) {
	allocator := virtual.arena_allocator(&script.steps_arena)
	append(&script.added_steps, fmt.aprintf(format, ..args, allocator = allocator))
}

// Writes a line to the recording's log, stamped with its time in the video.
log_line :: proc(format: string, args: ..any) {
	if script.record_log == nil {
		return
	}

	line := fmt.tprintf(format, ..args)
	stamp: string
	if script.record_real {
		seconds := record_seconds()
		minutes := int(seconds) / 60
		stamp = fmt.tprintf("[%02d:%06.3f] %s\n", minutes, seconds - f64(minutes * 60), line)
	} else {
		seconds := f64(script.record_frames) / RECORD_FPS
		minutes := int(seconds) / 60
		stamp = fmt.tprintf("[%02d:%04.1f] %s\n", minutes, seconds - f64(minutes * 60), line)
	}

	libc.fwrite(raw_data(stamp), 1, uint(len(stamp)), script.record_log)
	libc.fflush(script.record_log)
}

@(private = "file")
log_step :: proc(step: string) {
	log_line("> %s", step)

	command := step
	if colon_at := strings.index_byte(step, ':'); colon_at >= 0 {
		command = step[:colon_at]
	}

	switch command {
	case "wait",
	     "idle",
	     "caption",
	     "ticker",
	     "record",
	     "stop",
	     "log",
	     "snapshot",
	     "state",
	     "memory",
	     "layers",
	     "shot",
	     "shotsize":
		return
	}

	text := step
	if strings.has_prefix(step, "note:") {
		text = step[5:]
	}

	allocator := swap(&script.ticker_mem)
	ticker := &script.ticker
	ticker[0] = strings.clone(ticker[1], allocator)
	ticker[1] = strings.clone(ticker[2], allocator)
	ticker[2] = strings.clone(text, allocator)
}

// Stops the script: the steps after this one don't run.
fail :: proc(format: string, args: ..any) {
	say("error: %s", fmt.tprintf(format, ..args))
	script.failed = true
	clear(&script.pending)
	clear(&script.added_steps)
	script.next_step = len(script.steps)
}

settle :: proc(max_s: f64 = SETTLE_MAX_S) {
	script.idle_since = now()
	script.idle_max = max_s
}

@(private = "file")
run :: proc(step: string) {
	colon_at := strings.index_byte(step, ':')
	command := step
	arg := ""
	if colon_at >= 0 {
		command = step[:colon_at]
		arg = step[colon_at + 1:]
	}

	platform.state.got_input = true

	switch command {
	case "click", "dbl", "rclick", "hover", "move", "glide", "drag", "down", "up", "expect":
		// Aim at what the screen shows once it has settled after the step before.
		if strings.contains(arg, "@") && !script.settled {
			script.settled = true
			later("%s", step)
			settle(2)
			return
		}

		script.settled = false
	}

	switch command {
	case "shot":
		script.shot = swap_clone(&script.shot_mem, arg)
	case "shotsize":
		parts := strings.split(arg, "x", tick_alloc())
		if len(parts) == 2 {
			w, _ := strconv.parse_int(parts[0])
			h, _ := strconv.parse_int(parts[1])
			script.shot_size = {u32(max(w, 1)), u32(max(h, 1))}
		}
	case "record":
		path, real := arg, false
		if strings.has_suffix(arg, ",real") {
			path, real = strings.trim_suffix(arg, ",real"), true
		}
		record_start(path, real)
	case "stop":
		record_stop()

	case "size":
		parts := strings.split(arg, "x", tick_alloc())
		if len(parts) == 2 {
			w, _ := strconv.parse_int(parts[0])
			h, _ := strconv.parse_int(parts[1])
			_ = sdl.SetWindowSize(platform.state.window, i32(w), i32(h))
			_ = sdl.SyncWindow(platform.state.window)
		}

	case "bare":
		// bare:ID[,X,Y,W,H] draws frame ID alone, or that part of it, filling the window, for
		// `designobo screenshot`.
		parts := strings.split(arg, ",", tick_alloc())
		id, _ := strconv.parse_i64(parts[0])
		crop: Maybe([4]f64)
		if len(parts) == 5 {
			box: [4]f64
			for i in 0 ..< 4 {
				box[i], _ = strconv.parse_f64(parts[i + 1])
			}
			crop = box
		}
		if !open_bare(id, crop) {
			say("no frame %q", arg)
		}
	case "board":
		id, _ := strconv.parse_i64(arg)
		if !open_board(id) {
			say("no page %q", arg)
		}
	case "boardfit":
		board_fit(arg)
	case "boxes":
		if !board_boxes(arg) {
			say("can't write %s", arg)
		}
	case "issues":
		if !board_issues(arg) {
			say("can't write %s", arg)
		}
	case "rects":
		if !board_rects(arg) {
			say("can't write %s", arg)
		}
	case "home":
		open_dashboard()

	case "open":
		index := find_named(app.projects[:], arg)
		if index < 0 {
			if app.screen != .Dashboard {
				open_dashboard()
			}
			index = find_named(app.projects[:], arg)
		}

		if index < 0 {
			say("no project %q", arg)
		} else {
			open_project(app.projects[index].id)
			settle(OPEN_SETTLE_MAX_S)
		}

	case "page", "visit":
		index := find_named(app.pages[:], arg)
		if index < 0 {
			say("no page %q", arg)
		} else {
			open_page(app.pages[index].id)
			if command == "page" {
				settle(OPEN_SETTLE_MAX_S)
			}
		}
	case "cam", "camfit":
		numbers := parse_numbers(arg)
		if len(numbers) == 3 {
			camera_on_page(numbers[0], numbers[1], numbers[2], command == "camfit")
		}
	case "camon":
		numbers := parse_numbers(arg)
		if len(numbers) != 2 || len(app.frames) == 0 {
			break
		}

		screen_index := clamp(int(numbers[0]), 0, len(app.frames) - 1)
		screen_frame := app.frames[screen_index]
		frame_box := render.node_world_rect(frame_key(screen_frame.id)) or_break

		canvas := canvas_rect()
		zoom := f64(numbers[1])
		center_x := frame_box[0] + frame_box[2] / 2 - f64(canvas.x + canvas.w / 2) / zoom
		center_y := frame_box[1] + frame_box[3] / 2 - f64(canvas.y + canvas.h / 2) / zoom
		render.camera_set_view(center_x, center_y, zoom)

		camera_glide.active = false
		camera_smooth = {}
	case "select":
		select_only(..strings.split(arg, ",", tick_alloc()))

	case "tool":
		switch arg {
		case "move":
			app.tool = .Move
		case "hand":
			app.tool = .Hand
		}
	case "focus":
		set_focus(arg != "off")

	case "frame":
		// Selects the page's first frame whose name contains arg.
		index := find_named(app.frames[:], arg)
		if index < 0 {
			say("no frame %q", arg)
		} else {
			select_only(frame_key(app.frames[index].id))
		}
	case "fit":
		fit_view()
	case "snapshot":
		say_snapshot()

	case "expect":
		absent := strings.has_prefix(arg, "!")
		spec := strings.trim_prefix(strings.trim_prefix(arg, "!"), "@")
		target, found := find_target(spec)
		if absent && found {
			fail("%s %q is on screen", target.role, target.label)
		} else if !absent && !found {
			fail("nothing on screen matches %q", spec)
		}

	case "move", "hover":
		positions, _ := points(arg, 1) or_break
		if command == "hover" && record_demo() {
			later("glide:%v,%v", positions[0].x, positions[0].y)
		} else {
			feed_move(positions[0])
		}

	case "glide":
		// glide:P[,ms] moves the pointer there smoothly, as a person would.
		positions, rest := points(arg, 1) or_break
		to := positions[0]
		from := platform.state.mouse
		ms := travel_ms(from, to)
		if len(rest) > 0 {
			ms = rest[0]
		}

		steps := max(int(ms / 1000 * RECORD_FPS), 1)

		for k in 1 ..= steps {
			t := f32(k) / f32(steps)
			eased := t * t * (3 - 2 * t)
			later("move:%v,%v", from.x + (to.x - from.x) * eased, from.y + (to.y - from.y) * eased)
		}
	case "note", "log":
	// Logged as steps (log_step).
	case "ticker":
		script.no_ticker = arg == "off"
	case "caption":
		script.caption = swap_clone(&script.caption_mem, arg)

	case "down", "up":
		// down:P, glides, then up:P drag by hand, looking at the screen between the steps.
		positions, _ := points(arg, 1) or_break
		if travel(command, positions[0]) {
			break
		}

		feed_move(positions[0])
		feed_button(sdl.BUTTON_LEFT, command == "down", positions[0])

	case "press":
		numbers := parse_numbers(arg)
		at := [2]f32{numbers[0], numbers[1]}
		feed_move(at)
		feed_button(sdl.BUTTON_LEFT, true, at, int(numbers[2]))

	case "click", "dbl":
		positions, _ := points(arg, 1) or_break
		point := positions[0]
		if travel(command, point) {
			break
		}

		feed_move(point)

		times := 2
		if command == "click" {
			times = 1
		}

		for k in 1 ..= times {
			later("press:%v,%v,%d", point.x, point.y, k)
			later("up:%v,%v", point.x, point.y)
		}
	case "back":
		platform.state.nav_button = -1
	case "forward":
		platform.state.nav_button = 1

	case "rclick":
		positions, _ := points(arg, 1) or_break
		if travel(command, positions[0]) {
			break
		}

		feed_move(positions[0])
		feed_button(sdl.BUTTON_RIGHT, true, positions[0])
		feed_button(sdl.BUTTON_RIGHT, false, positions[0])

	case "drag":
		positions, rest := points(arg, 2) or_break
		from := positions[0]
		to := positions[1]

		duration_arg := ""
		if len(rest) > 0 {
			duration_arg = tprintf(",%v", rest[0])
		}
		travel_rest := tprintf(",%v,%v%s", to.x, to.y, duration_arg)
		if travel("drag", from, travel_rest) {
			break
		}

		ms: f32 = 300
		if len(rest) > 0 {
			ms = rest[0]
		}

		steps := max(int(ms / 1000 * RECORD_FPS), 2)
		later("down:%v,%v", from.x, from.y)

		for k in 1 ..= steps {
			t := f32(k) / f32(steps)
			eased := t * t * (3 - 2 * t)
			later("move:%v,%v", from.x + (to.x - from.x) * eased, from.y + (to.y - from.y) * eased)
		}

		later("up:%v,%v", to.x, to.y)

	case "type":
		if record_demo() && strings.rune_count(arg) > 1 {
			for typed_char in arg {
				later("type:%c", typed_char)
				later("wait:45")
			}
			break
		}

		event: sdl.Event
		event.type = .TEXT_INPUT
		event.text.text = strings.clone_to_cstring(arg, tick_alloc())
		platform.platform_event(&event)

	case "drop":
		parts := strings.split_n(arg, ",", 3, tick_alloc())
		if len(parts) == 3 {
			x, _ := strconv.parse_f32(parts[0])
			y, _ := strconv.parse_f32(parts[1])
			append(&platform.state.drops, strings.clone(parts[2]))
			platform.state.drop_at = {x, y}
			feed_move({x, y})
		}

	case "key":
		key, mods := key_named(arg)
		feed_key(key, mods)
		platform.state.mods = mods

	case "wheel":
		numbers := parse_numbers(arg)
		wheel_y: f32 = 0
		if len(numbers) > 1 {
			wheel_y = numbers[1]
		}

		platform.state.wheel = {numbers[0], wheel_y}
		platform.state.wheel_px = {f64(platform.state.wheel.x), f64(platform.state.wheel.y)}
		platform.state.wheel_mods = {}
		if len(numbers) >= 4 {
			feed_move({numbers[2], numbers[3]})
		}

	case "notch":
		numbers := parse_numbers(arg)
		platform.state.wheel = {0, numbers[0] * NOTCH_WHEEL}
		platform.state.wheel_px = {0, f64(numbers[0]) * NOTCH_PX}
		platform.state.wheel_step = true

		notch_mods: Mods
		if len(numbers) > 3 && numbers[3] != 0 {
			notch_mods = {.Cmd}
		}
		platform.state.wheel_mods = notch_mods

		if len(numbers) >= 3 {
			feed_move({numbers[1], numbers[2]})
		}

	case "zoom":
		numbers := parse_numbers(arg)
		platform.state.wheel = {0, numbers[0]}
		platform.state.wheel_px = {0, f64(numbers[0])}
		platform.state.wheel_mods = {.Cmd}
		if len(numbers) >= 3 {
			feed_move({numbers[1], numbers[2]})
		}

	case "pinch":
		numbers := parse_numbers(arg)
		platform.state.pinch = numbers[0]
		if len(numbers) >= 3 {
			feed_move({numbers[1], numbers[2]})
		}

	case "pan":
		numbers := parse_numbers(arg)
		ms: f32 = 400
		if len(numbers) > 2 {
			ms = numbers[2]
		}

		steps := max(int(ms / 1000 * RECORD_FPS), 1)
		for _ in 0 ..< steps {
			later("wheel:%v,%v", numbers[0] / f32(steps), numbers[1] / f32(steps))
		}

	case "wait":
		if arg != "" {
			ms, _ := strconv.parse_f64(arg)
			script.wait_until = now() + ms / 1000
		}
	case "idle":
		if arg == "" {
			settle()
		} else {
			max_s, _ := strconv.parse_f64(arg)
			settle(max_s)
		}
	case "hold":
		ms, _ := strconv.parse_f64(arg)
		script.hold_until = render.real_ms() + ms
	case "state":
		say_state()
	case "memory":
		say_memory()
	case "layers":
		for listed_frame in app.frames {
			key := frame_key(listed_frame.id)
			say("%s %q at %.0f,%.0f", key, listed_frame.name, listed_frame.x, listed_frame.y)

			if row_count := render.layer_rows(key); row_count > 0 {
				rows := strings.clone(string(render.state.editor.out[:]), tick_alloc())
				for line in strings.split_lines(rows, tick_alloc()) {
					parts := strings.split(line, "\t", tick_alloc())
					depth, _ := strconv.parse_int(parts[3])
					indent := strings.repeat("  ", depth, tick_alloc())
					say("%s%s %q (%s)", indent, parts[0], parts[1], parts[2])
				}
			}
		}

	case "quit":
		control.quit = true
		if !control.enabled {
			platform.state.quit = true
		}
	case:
		say("unknown step %q", step)
	}
}

@(private = "file")
camera_on_page :: proc(u, v, zoom_value: f32, of_fit: bool) {
	if len(render.state.frames) == 0 {
		return
	}

	fit_view(glide = false)

	zoom := f64(zoom_value)
	if of_fit {
		zoom = render.state.camera.zoom * f64(zoom_value)
	}

	min_x := max(f64)
	min_y := max(f64)
	max_x := min(f64)
	max_y := min(f64)
	for &drawn_frame in render.state.frames {
		root_box := drawn_frame.nodes[0].box
		min_x = min(min_x, drawn_frame.x + f64(root_box.x))
		min_y = min(min_y, drawn_frame.y + f64(root_box.y))
		max_x = max(max_x, drawn_frame.x + f64(root_box.x + root_box.w))
		max_y = max(max_y, drawn_frame.y + f64(root_box.y + root_box.h))
	}

	canvas := canvas_rect()
	world_x := min_x + (max_x - min_x) * f64(u)
	world_y := min_y + (max_y - min_y) * f64(v)
	camera_x := world_x - f64(canvas.x + canvas.w / 2) / zoom
	camera_y := world_y - f64(canvas.y + canvas.h / 2) / zoom
	render.camera_set_view(camera_x, camera_y, zoom)

	camera_glide.active = false
	camera_smooth = {}
}

say_memory :: proc() {
	lines: [dynamic]render.Mem_Line
	memory_lines(&lines, tick_alloc())

	say("memory %-9s %-24s %10s %9s", "area", "what", "MB", "count")
	for line in lines {
		say("memory %-9s %-24s %10.1f %9d", line.area, line.name, f64(line.bytes) / (1 << 20), line.count)
	}
}

@(private = "file")
open_page_name :: proc() -> string {
	page_name := ""
	for page in app.pages {
		if page.id == app.page {
			page_name = page.name
		}
	}

	return page_name
}

say_state :: proc() {
	say("cursor %v", platform.state.cursor)
	license := license_ui.license
	say("license %v, machine %q, name %q", license_status(license), license.machine, license.name)

	switch app.screen {
	case .Dashboard:
		say("at dashboard, %d projects", len(app.projects))
		for project in app.projects {
			say("  project %d %q, %d frames", project.id, project.name, project.frames)
		}

		favorite_names := make([dynamic]string, tick_alloc())
		for favorite in dashboard_state.favorites {
			append(&favorite_names, favorite.name)
		}
		say("favorites: %s", strings.join(favorite_names[:], ", ", tick_alloc()))

		theme_names := make([dynamic]string, tick_alloc())
		for favorite in dashboard_state.theme_favorites {
			append(&theme_names, favorite.name)
		}
		say("theme favorites: %s", strings.join(theme_names[:], ", ", tick_alloc()))

	case .Welcome:
		say("at welcome, step %v", onboarding.step)

	case .Editor:
		say(
			"at project %q, page %q (%d pages), %d frames, tool %v",
			app.project.name,
			open_page_name(),
			len(app.pages),
			len(app.frames),
			app.tool,
		)

		say("camera %.1f,%.1f zoom %.3f", render.state.camera.x, render.state.camera.y, render.state.camera.zoom)
		say("selection: %s", strings.join(app.selection[:], ", ", tick_alloc()))
		for id in app.selection {
			box := render.node_world_rect(id) or_continue
			say("  %s at %.0f,%.0f size %.0fx%.0f", id, box[0], box[1], box[2], box[3])
		}

		if render.state.text_edit.active {
			text_len := render.text_edit_state()
			edited_text := string(render.state.editor.out[:text_len])
			last_line_start := strings.last_index_byte(edited_text, '\n') + 1
			say("editing text of %s: %q", string(render.state.text_edit.id[:]), edited_text[last_line_start:])
		}

		say("undo %d, redo %d", len(app.undo), len(app.redo))
		say("focus %v", app.focus)
	}

	say("history: %d back, %d forward", len(nav.back), len(nav.forward))

	say(
		"window %.0fx%.0f points at %.1fx; pending loads %d; last frame %d instances, %d draws",
		platform.state.w,
		platform.state.h,
		platform.state.density,
		render.pending_loads(),
		render.state.stats.instances,
		render.state.stats.draw_calls,
	)

	if app.toast != "" && now() - app.toast_shown_at < 3 {
		say("toast %q", app.toast)
	}
}

// --- Targets: what a script aims at, the way a person reads the screen rather than coordinates.

Target :: struct {
	id:    u64,
	rect:  Rect,
	role:  string,
	label: string,
}

// Everything on screen to aim at now: the chrome's named controls, the page's frames, and the
// layers of the frames holding the selection, where no chrome covers them.
screen_targets :: proc() -> [dynamic]Target {
	out := make([dynamic]Target, tick_alloc())
	dui_targets(&out)
	if dui_modal() {
		return out
	}

	if app.screen != .Editor || app.bare {
		return out
	}

	view := canvas_rect()

	for listed_frame in app.frames {
		key := frame_key(listed_frame.id)
		visible := on_canvas(view, key) or_continue
		frame_target := Target {
			id    = target_id(key),
			rect  = visible,
			role  = "frame",
			label = listed_frame.name,
		}
		append(&out, frame_target)
	}

	seen := make(map[i64]bool, allocator = tick_alloc())
	for selected_id in app.selection {
		frame_id := frame_of_node(selected_id)
		if frame_id == 0 || seen[frame_id] {
			continue
		}

		seen[frame_id] = true
		key := frame_key(frame_id)
		if render.layer_rows(key) == 0 {
			continue
		}

		rows := strings.clone(string(render.state.editor.out[:]), tick_alloc())
		for line in strings.split_lines(rows, tick_alloc()) {
			parts := strings.split(line, "\t", tick_alloc())
			if len(parts) < 3 || parts[0] == key {
				continue
			}

			label := parts[2]
			if parts[1] != "" {
				label = parts[1]
			}

			visible := on_canvas(view, parts[0]) or_continue
			node_target := Target {
				id    = target_id(parts[0]),
				rect  = visible,
				role  = "node",
				label = label,
			}
			append(&out, node_target)
		}
	}

	return out
}

@(private = "file")
target_id :: proc(key: string) -> u64 {
	return hash.fnv64a(transmute([]u8)key) | 1
}

@(private = "file")
center :: proc(rect: Rect) -> [2]f32 {
	return {rect.x + rect.w / 2, rect.y + rect.h / 2}
}

// Node id's part of the canvas that shows, in window points.
@(private = "file")
on_canvas :: proc(view: Rect, id: string) -> (Rect, bool) {
	world_box, ok := render.node_world_rect(id)
	if !ok {
		return {}, false
	}

	top_left := screen_of(world_box[0], world_box[1])
	zoom := f32(render.state.camera.zoom)
	left := max(top_left.x, view.x)
	top := max(top_left.y, view.y)
	right := min(top_left.x + f32(world_box[2]) * zoom, view.x + view.w)
	bottom := min(top_left.y + f32(world_box[3]) * zoom, view.y + view.h)

	visible := Rect{left, top, right - left, bottom - top}

	too_small := visible.w < 2 || visible.h < 2
	if too_small || dui_covers(visible) {
		return {}, false
	}

	return visible, true
}

find_target :: proc(spec: string) -> (Target, bool) {
	targets := screen_targets()

	if len(spec) > 1 && spec[0] == 'e' {
		if ref_number, ok := strconv.parse_int(spec[1:]); ok {
			if ref_number < 1 || ref_number > len(script.snapshot_refs) {
				return {}, false
			}

			ref := script.snapshot_refs[ref_number - 1]
			for target in targets {
				if target.id == ref.id {
					return target, true
				}
			}

			for target in targets {
				if target.role == ref.role && target.label == ref.label {
					return target, true
				}
			}

			return {}, false
		}
	}

	want := spec
	role := ""
	nth := 1

	if hash_at := strings.last_index_byte(want, '#'); hash_at > 0 {
		wanted_nth, ok := strconv.parse_int(want[hash_at + 1:])
		if ok && wanted_nth > 0 {
			want = want[:hash_at]
			nth = wanted_nth
		}
	}

	if colon_at := strings.index_byte(want, ':'); colon_at > 0 {
		for target in targets {
			if target.role == want[:colon_at] {
				role = want[:colon_at]
				want = want[colon_at + 1:]
				break
			}
		}
	}

	want = strings.to_lower(strings.trim_space(want), tick_alloc())

	// Exact labels first, then labels starting with it, then labels holding it.
	for rank in 0 ..< 3 {
		match_count := 0

		for target in targets {
			if role != "" && target.role != role {
				continue
			}

			lower_label := strings.to_lower(target.label, tick_alloc())
			hit: bool
			switch rank {
			case 0:
				hit = lower_label == want
			case 1:
				hit = strings.has_prefix(lower_label, want)
			case:
				hit = strings.contains(lower_label, want)
			}

			if !hit {
				continue
			}

			match_count += 1
			if match_count == nth {
				return target, true
			}
		}
	}

	return {}, false
}

// Reads count points (x,y or @target) from text, then any numbers after them.
@(private = "file")
points :: proc(text: string, count: int) -> ([dynamic][2]f32, [dynamic]f32, bool) {
	positions := make([dynamic][2]f32, tick_alloc())
	rest := make([dynamic]f32, tick_alloc())
	parts := strings.split(text, ",", tick_alloc())
	part_index := 0

	for len(positions) < count {
		if part_index >= len(parts) {
			fail("%q needs %d points", text, count)
			return positions, rest, false
		}

		part := strings.trim_space(parts[part_index])

		if strings.has_prefix(part, "@") {
			target, found := find_target(part[1:])
			if !found {
				fail("nothing on screen matches %q", part)
				return positions, rest, false
			}

			append(&positions, center(target.rect))
			part_index += 1
		} else {
			if part_index + 1 >= len(parts) {
				fail("%q needs %d points", text, count)
				return positions, rest, false
			}

			x, _ := strconv.parse_f32(part)
			y, _ := strconv.parse_f32(strings.trim_space(parts[part_index + 1]))
			append(&positions, [2]f32{x, y})
			part_index += 2
		}
	}

	for ; part_index < len(parts); part_index += 1 {
		number, _ := strconv.parse_f32(strings.trim_space(parts[part_index]))
		append(&rest, number)
	}

	return positions, rest, true
}

@(private = "file")
travel_ms :: proc(from, to: [2]f32) -> f32 {
	delta := to - from
	distance := f32(abs(delta.x) + abs(delta.y))
	return clamp(GLIDE_MIN_MS + GLIDE_MS_PER_POINT * distance, GLIDE_MIN_MS, GLIDE_MAX_MS)
}

// While recording, the pointer first travels to point and rests a moment; then the step runs
// again with coordinates. False when it's there already, or not recording.
@(private = "file")
travel :: proc(command: string, point: [2]f32, rest := "") -> bool {
	if !record_demo() {
		return false
	}

	delta := point - platform.state.mouse
	if abs(delta.x) + abs(delta.y) < TRAVEL_MIN_DISTANCE {
		return false
	}

	later("glide:%v,%v", point.x, point.y)
	later("wait:140")
	later("%s:%v,%v%s", command, point.x, point.y, rest)
	return true
}

say_snapshot :: proc() {
	switch app.screen {
	case .Dashboard:
		say("dashboard, %d projects", len(app.projects))
	case .Welcome:
		say("welcome, step %v", onboarding.step)
	case .Editor:
		say(
			"project %q, page %q, tool %v, selection: %s",
			app.project.name,
			open_page_name(),
			app.tool,
			strings.join(app.selection[:], ", ", tick_alloc()),
		)
	}

	targets := screen_targets()
	clear(&script.snapshot_refs)

	allocator := swap(&script.snapshot_refs_mem)
	for target in targets {
		ref := Ref{target.id, strings.clone(target.role, allocator), strings.clone(target.label, allocator)}
		append(&script.snapshot_refs, ref)

		target_center := center(target.rect)
		label := target.label
		if len(label) > SNAPSHOT_LABEL_MAX {
			label = tprintf("%s…", strings.trim_space(label[:SNAPSHOT_LABEL_MAX]))
		}

		focused := ""
		if dui.Id(target.id) == dui_host.ctx.focus {
			focused = " (typing)"
		}

		ref_number := len(script.snapshot_refs)
		say("e%d %s %q %.0f,%.0f%s", ref_number, target.role, label, target_center.x, target_center.y, focused)
	}
}

// Before a frame: ask the host for its pixels when a shot wants them.
script_before_tick :: proc() {
	if script.shot != "" {
		render.host.capture = true
	}
}

script_after_tick :: proc() {
	if script.record != nil {
		size_changed := render.host.frame_w != script.record_w || render.host.frame_h != script.record_h
		if size_changed {
			say("recording stopped: the window changed size")
			record_stop()
		} else if script.record_real {
			if render.video_frame() {
				script.record_frames += 1
			}
		} else if render.video_frame() {
			script.record_frames += 1
			render.clock.ms += RECORD_FRAME_MS

			// Loads run in real time: while a step waits for them, frames keep the video's pace.
			if script.idle_since > 0 {
				wait_ms := script.record_last_ms + RECORD_FRAME_MS - render.real_ms()
				if wait_ms > 0 {
					sdl.Delay(u32(wait_ms))
					render.sched_waited(wait_ms)
				}
			}

			script.record_last_ms = render.real_ms()
		}
	}

	if render.host.pixels == nil {
		return
	}

	w := render.host.pixels_w
	h := render.host.pixels_h

	if script.shot != "" {
		pixels := render.host.pixels
		if script.shot_size != {} && script.shot_size != {w, h} {
			pixels = resample(pixels, w, h, script.shot_size.x, script.shot_size.y)
			w, h = script.shot_size.x, script.shot_size.y
		}
		script.shot_size = {}

		if strings.has_suffix(script.shot, ".tif") {
			save_tiff(script.shot, pixels, w, h)
		} else {
			save_png(script.shot, pixels, w, h)
		}

		say("shot %s (%dx%d)", script.shot, w, h)
		script.shot = ""
	}

	render.host.pixels = nil
}

@(private = "file")
record_sink :: proc(pixels: []u8, at: u64, mouse: [3]f32) {
	if script.record == nil {
		return
	}

	libc.fwrite(raw_data(pixels), 1, uint(len(pixels)), script.record)
	if script.record_real {
		log_line("frame %d at %.3f", script.record_sunk, f64(at) / 1e6 + script.record_wall_ms)
		script.record_sunk += 1
	}
}

record_demo :: proc() -> bool {
	return script.record != nil && !script.record_real
}

resample :: proc(pixels: []u8, from_w, from_h, w, h: u32) -> []u8 {
	scaled := make([]u8, int(w) * int(h) * 4, tick_alloc())
	step_x := f32(from_w) / f32(w)
	step_y := f32(from_h) / f32(h)
	taps_x := max(int(step_x), 1)
	taps_y := max(int(step_y), 1)

	for y in 0 ..< int(h) {
		for x in 0 ..< int(w) {
			sum: [4]f32
			for tap_y in 0 ..< taps_y {
				for tap_x in 0 ..< taps_x {
					source_x := (f32(x) + (f32(tap_x) + 0.5) / f32(taps_x)) * step_x - 0.5
					source_y := (f32(y) + (f32(tap_y) + 0.5) / f32(taps_y)) * step_y - 0.5
					x0 := clamp(int(source_x), 0, int(from_w) - 1)
					y0 := clamp(int(source_y), 0, int(from_h) - 1)
					x1 := min(x0 + 1, int(from_w) - 1)
					y1 := min(y0 + 1, int(from_h) - 1)
					fx := clamp(source_x - f32(x0), 0, 1)
					fy := clamp(source_y - f32(y0), 0, 1)
					for channel in 0 ..< 4 {
						top_left := f32(pixels[(y0 * int(from_w) + x0) * 4 + channel])
						top_right := f32(pixels[(y0 * int(from_w) + x1) * 4 + channel])
						bottom_left := f32(pixels[(y1 * int(from_w) + x0) * 4 + channel])
						bottom_right := f32(pixels[(y1 * int(from_w) + x1) * 4 + channel])
						top := top_left + (top_right - top_left) * fx
						bottom := bottom_left + (bottom_right - bottom_left) * fx
						sum[channel] += top + (bottom - top) * fy
					}
				}
			}

			taps := f32(taps_x * taps_y)
			for channel in 0 ..< 4 {
				scaled[(y * int(w) + x) * 4 + channel] = u8(clamp(sum[channel] / taps + 0.5, 0, 255))
			}
		}
	}

	return scaled
}

save_png :: proc(path: string, pixels: []u8, w, h: u32) {
	if dir, _ := os.split_path(path); dir != "" {
		_ = os.make_directory_all(dir)
	}

	png_image := image.Image {
		width    = int(w),
		height   = int(h),
		channels = 4,
		depth    = 8,
	}

	png_image.pixels = make([dynamic]u8, len(pixels), tick_alloc())
	copy(png_image.pixels[:], pixels)

	for alpha_at := 3; alpha_at < len(pixels); alpha_at += 4 {
		png_image.pixels[alpha_at] = 255
	}

	if err := png.save_to_file(path, &png_image, level = .Fastest); err != nil {
		say("can't save %s: %v", path, err)
	}
}

save_tiff :: proc(path: string, pixels: []u8, w, h: u32) {
	if dir, _ := os.split_path(path); dir != "" {
		_ = os.make_directory_all(dir)
	}

	Entry :: struct #packed {
		tag, kind:    u16le,
		count, value: u32le,
	}
	Header :: struct #packed {
		order:   [2]u8,
		magic:   u16le,
		ifd:     u32le,
		count:   u16le,
		entries: [10]Entry,
		next:    u32le,
		bits:    [4]u16le,
	}

	pixels_offset := u32le(size_of(Header))
	header := Header {
		order   = {'I', 'I'},
		magic   = 42,
		ifd     = 8,
		count   = 10,
		entries = {
			{256, 4, 1, u32le(w)},
			{257, 4, 1, u32le(h)},
			{258, 3, 4, u32le(offset_of(Header, bits))},
			{259, 3, 1, 1},
			{262, 3, 1, 2},
			{273, 4, 1, pixels_offset},
			{277, 3, 1, 4},
			{278, 4, 1, u32le(h)},
			{279, 4, 1, u32le(len(pixels))},
			{338, 3, 1, 2},
		},
		bits    = {8, 8, 8, 8},
	}

	file_bytes := make([]u8, size_of(Header) + len(pixels), tick_alloc())
	header_bytes := (cast([^]u8)&header)[:size_of(Header)]
	copy(file_bytes, header_bytes)
	copy(file_bytes[size_of(Header):], pixels)

	for alpha_at := size_of(Header) + 3; alpha_at < len(file_bytes); alpha_at += 4 {
		file_bytes[alpha_at] = 255
	}

	if err := os.write_entire_file(path, file_bytes); err != nil {
		say("can't save %s: %v", path, err)
	}
}

record_start :: proc(path: string, real := false) {
	if script.record != nil {
		record_stop()
	}

	if render.video.on {
		say("can't record: the perf recorder is on")
		return
	}

	if dir, _ := os.split_path(path); dir != "" {
		_ = os.make_directory_all(dir)
	}

	script.record_real = real
	script.record_sunk = 0
	script.record_start_ms = render.real_ms()
	script.record_wall_ms = f64(time.to_unix_nanoseconds(time.now())) / 1e6 - render.real_ms()
	fps := RECORD_FPS
	if real {
		fps = int(1000 / render.scheduler.period + 0.5)
	}

	video_w, video_h, bgra := render.video_start(max(u32), record_sink)

	pixel_format := "rgba"
	if bgra {
		pixel_format = "bgra"
	}

	ffmpeg_command := fmt.ctprintf(
		"ffmpeg -loglevel error -y -f rawvideo -pix_fmt %s -s %dx%d -framerate %d -i - -c:v libx264 -preset ultrafast -pix_fmt yuv420p %s",
		pixel_format,
		video_w,
		video_h,
		fps,
		sh_quote(path),
	)

	// A failed ffmpeg must stop the recording, not kill the app on the next write.
	posix.signal(.SIGPIPE, auto_cast posix.SIG_IGN)
	script.record = (^libc.FILE)(posix.popen(ffmpeg_command, "w"))
	script.record_w = render.host.frame_w
	script.record_h = render.host.frame_h
	script.record_frames = 0

	if script.record == nil {
		render.video_stop()
		say("can't start ffmpeg")
		return
	}

	script.record_path = swap_clone(&script.record_mem, path)
	log_path := fmt.ctprintf("%s.log", strings.trim_suffix(path, ".mp4"))
	script.record_log = libc.fopen(log_path, "w")
	script.ticker = {}
	if !real {
		render.clock_start()
	}
	say("recording %s", path)
}

// Ends the video, and saves a contact sheet of 12 frames from it beside it (path-sheet.png), to
// look the video over without watching it.
record_stop :: proc() {
	if script.record == nil {
		return
	}

	render.video_stop()
	posix.pclose((^posix.FILE)(script.record))
	script.record = nil
	render.clock_stop()
	seconds := f64(script.record_frames) / RECORD_FPS
	if script.record_real {
		seconds = record_seconds()
	}
	say("recorded %d frames (%.1f s)", script.record_frames, seconds)

	if script.record_log != nil {
		libc.fclose(script.record_log)
		script.record_log = nil
	}

	if script.record_frames == 0 {
		return
	}

	base := strings.trim_suffix(script.record_path, ".mp4")
	sheet := tprintf("%s-sheet.png", base)

	sheet_command := fmt.ctprintf(
		"ffmpeg -loglevel error -y -i %s -vf \"select=not(mod(n\\,%d)),scale=480:-2,tile=4x3\" -frames:v 1 -fps_mode vfr %s",
		sh_quote(script.record_path),
		max(script.record_frames / 12, 1),
		sh_quote(sheet),
	)

	if libc.system(sheet_command) == 0 {
		say("sheet %s", sheet)
	}
}

@(private = "file")
record_seconds :: proc() -> f64 {
	return (render.real_ms() - script.record_start_ms) / 1000
}

sh_quote :: proc(text: string) -> string {
	escaped, _ := strings.replace_all(text, "'", `'\''`, context.temp_allocator)
	return strings.concatenate({"'", escaped, "'"}, context.temp_allocator)
}

// Recordings show where the pointer is (a touch-style dot, bigger while pressed) and a caption.
script_overlay :: proc() {
	if !record_demo() {
		return
	}

	ctx := &dui_host.ctx
	if script.caption != "" {
		pill := dui.Box {
			position = .Absolute,
			anchor = {0.5, 0},
			pivot = {0.5, 0},
			offset = {0, 24},
			height = dui.fixed(44),
			padding = dui.pad(20, 0),
			justify = .Center,
			radius = 22,
			fill = look.shade(theme.HUD, 235),
			border = theme.LINE,
			border_width = 1,
			shadow = {color = look.shade(theme.BLACK, 120), offset = {0, 8}, blur = 24},
		}
		if dui.column(ctx, pill) {
			_ = dk_label(script.caption, {weight = .Medium})
		}
	}

	if !script.no_ticker {
		ticker := dui.Box {
			position = .Absolute,
			anchor   = {0, 1},
			pivot    = {0, 1},
			offset   = {16, -16},
			gap      = 4,
		}
		if dui.column(ctx, ticker) {
			for ticker_step, i in script.ticker {
				if ticker_step == "" {
					continue
				}

				is_newest := i == len(script.ticker) - 1
				fill_alpha: u8 = 120
				tone := look.Tone.Secondary
				if is_newest {
					fill_alpha = 200
					tone = .Warning
				}

				step_box := dui.Box {
					height  = dui.fixed(24),
					padding = dui.pad(8, 0),
					justify = .Center,
					radius  = 6,
					fill    = look.shade(theme.BLACK, fill_alpha),
					key     = u64(i),
				}
				if dui.column(ctx, step_box) {
					_ = dk_label(
						ticker_step,
						{variant = .Label, tone = tone, width = dui.fit(0, platform.state.w / 2)},
					)
				}
			}
		}
	}

	dot_size: f32 = 22
	dot_alpha: u8 = 110
	if platform.state.down {
		dot_size = 30
		dot_alpha = 150
	}

	mouse := platform.state.mouse
	dot := dui.Box {
		position     = .Absolute,
		offset       = {mouse.x - dot_size / 2, mouse.y - dot_size / 2},
		width        = dui.fixed(dot_size),
		height       = dui.fixed(dot_size),
		radius       = dot_size / 2,
		fill         = look.shade(theme.WHITE, dot_alpha),
		border       = look.shade(theme.BLACK, 140),
		border_width = 2,
	}
	_ = dui.leaf(ctx, dot)
}

find_named :: proc(items: []$T, wanted: string) -> int {
	wanted_lower := strings.to_lower(wanted, tick_alloc())
	for item, index in items {
		if strings.contains(strings.to_lower(item.name, tick_alloc()), wanted_lower) {
			return index
		}
	}
	return -1
}
