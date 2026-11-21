package designobo

import ar "arena"
import "core:c/libc"
import "core:fmt"
import "core:image"
import "core:image/png"
import "core:mem/virtual"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import r "render"
import "theme"
import "ui"
import sdl "vendor:sdl3"

// Driving the app without a person, for checking it end to end: $DESIGNOBO_DO holds steps,
// ; apart, or `designobo ctl` sends them to a running app. Each step takes at least a frame, and
// input arrives as real input would (a click is a press one frame and a release the next).
//
//   snapshot                 list what's on screen to aim at: e1 button "Comments" 1392,28
//   shot:path.png            save the next frame (path.tif: uncompressed RGBA, much quicker)
//   record:path.mp4  stop    record a video, and a contact sheet beside it (see record_start)
//   caption:text             show text over the recording (caption: clears it)
//   note:text  log:text      put a line in the recording's log; a note shows on the video too
//   ticker:off|on            the last steps, shown small at the bottom of recordings (on)
//   size:WxH                 resize the window
//   home  open:name  page:name  select:id,id  tool:move|frame|rect|text|hand  fit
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
// A point P is x,y or @T, a target from the snapshot: @e12 (its ref), @Comments (a label, exact,
// then its start, then anywhere in it), @layer:Headline (a role too), @Nav item#2 (the second).
// A step aiming at a target waits for the screen to settle first, and fails when nothing matches:
// it says "error: ..." and drops the steps after it. While recording, the pointer travels to a
// target before clicking and text is typed a key at a time, as a person would; and every step
// and what it said goes to path.log beside the video, at its time in the video.

Script :: struct {
	steps:       [dynamic]string,
	steps_arena: virtual.Arena,
	at:          int,
	pending:     [dynamic]string,
	on:          bool,
	wait_until:  f64,
	idle_since:  f64,
	hold_until:  f64,
	shot:        string,
	shot_mem:    Swap,
	record:      ^libc.FILE,
	record_w:    u32,
	record_h:    u32,
	record_n:    int,
	record_real: f64, // real ms when the last frame was taken
	record_path: string,
	record_mem:  Swap,
	tail:        int, // frames still to record after the last thing that happened
	caption:     string, // shown over recordings
	caption_mem: Swap,
	gen:         [dynamic]string, // steps the running step adds, to run next
	refs:        [dynamic]Ref, // the last snapshot's, e1 first
	refs_mem:    Swap,
	settled:     bool, // the screen settled for the step about to aim at a target
	idle_max:    f64,
	failed:      bool,
	log:         ^libc.FILE, // the recording's
	ticker:      [3]string, // the last steps, newest last
	ticker_mem:  Swap,
	no_ticker:   bool,
}

script: Script

Ref :: struct {
	id:    u64,
	role:  string,
	label: string,
}

RECORD_FPS :: 30
RECORD_TAIL :: 15

script_load :: proc(s: string) {
	a := ar.reset(&script.steps_arena)
	clear(&script.steps)
	clear(&script.pending)
	clear(&script.gen)

	for part in strings.split(s, ";", context.temp_allocator) {
		p := strings.trim_space(part)
		if p != "" do append(&script.steps, strings.clone(p, a))
	}

	script.at = 0
	script.on = true
	script.failed = false
}

script_init :: proc() {
	s := os.get_env("DESIGNOBO_DO", context.temp_allocator)
	if strings.has_prefix(s, "@") {
		bytes, err := os.read_entire_file(s[1:], context.temp_allocator)
		if err != nil do die("DESIGNOBO_DO file")
		s = string(bytes)
	}
	if s != "" do script_load(s)
}

@(private = "file")
nums :: proc(s: string) -> [dynamic]f32 {
	out := make([dynamic]f32, frame_alloc())
	for p in strings.split(s, ",", frame_alloc()) {
		v, _ := strconv.parse_f32(strings.trim_space(p))
		append(&out, v)
	}
	return out
}

key_named :: proc(s: string) -> (sdl.Keycode, Mods) {
	m: Mods
	name := s
	for {
		i := strings.index_byte(name, '+')
		if i <= 0 do break
		switch name[:i] {
		case "cmd":
			m += {.Cmd}
		case "shift":
			m += {.Shift}
		case "alt":
			m += {.Alt}
		case "ctrl":
			m += {.Ctrl}
		}
		name = name[i + 1:]
	}

	switch name {
	case "enter":
		return sdl.K_RETURN, m
	case "esc":
		return sdl.K_ESCAPE, m
	case "tab":
		return sdl.K_TAB, m
	case "backspace":
		return sdl.K_BACKSPACE, m
	case "delete":
		return sdl.K_DELETE, m
	case "left":
		return sdl.K_LEFT, m
	case "right":
		return sdl.K_RIGHT, m
	case "up":
		return sdl.K_UP, m
	case "down":
		return sdl.K_DOWN, m
	case "space":
		return sdl.K_SPACE, m
	}

	if len(name) == 1 {
		ch := name[0]
		if ch >= 'A' && ch <= 'Z' do ch += 'a' - 'A'
		return sdl.Keycode(ch), m
	}

	return 0, m
}

script_running :: proc() -> bool {
	return script.on
}

// Feeds this frame's part of the current step.
script_step :: proc() {
	if !script.on do return

	if script.wait_until > 0 {
		if now() < script.wait_until {
			// A wait passes a frame at a time on the app's clock instead of sleeping.
			if !r.clock.virtual do r.clock.offset += 1000.0 / RECORD_FPS
			return
		}
		script.wait_until = 0
	}

	if script.hold_until > 0 {
		if r.real_ms() < script.hold_until do return
		script.hold_until = 0
	}

	if script.idle_since > 0 {
		settled :=
			r.pending_loads() == 0 &&
			!r.st.more_frames &&
			!ui.busy &&
			len(r.host.image_requests) == 0 &&
			len(r.host.font_requests) == 0 &&
			!fonts_pending()
		if !settled && now() - script.idle_since < script.idle_max do return

		if !settled && script.idle_max >= 15 {
			say(
				"idle: gave up after %.0f s: %d loads pending, more frames %v, ui busy %v, %d images and %d fonts asked",
				script.idle_max,
				r.pending_loads(),
				r.st.more_frames,
				ui.busy,
				len(r.host.image_requests),
				len(r.host.font_requests),
			)
		}

		script.idle_since = 0
	}

	if len(script.pending) > 0 {
		run(pop_front(&script.pending))
	} else if script.at >= len(script.steps) {
		if control.on do control_done()
		else do plat.quit = true
		return
	} else {
		s := script.steps[script.at]
		script.at += 1
		trace_step(script.at, s)
		log_step(s)
		run(s)
	}

	inject_at(&script.pending, 0, ..script.gen[:])
	clear(&script.gen)
}

// Queues a step to run right after the current one, before anything already queued.
later :: proc(format: string, args: ..any) {
	append(&script.gen, fmt.aprintf(format, ..args, allocator = virtual.arena_allocator(&script.steps_arena)))
}

// Writes a line to the recording's log, stamped with its time in the video.
log_line :: proc(format: string, args: ..any) {
	if script.log == nil do return
	t := f64(script.record_n) / RECORD_FPS
	line := fmt.tprintf(format, ..args)
	stamp := fmt.tprintf("[%02d:%04.1f] %s\n", int(t) / 60, t - f64(int(t) / 60 * 60), line)
	libc.fwrite(raw_data(stamp), 1, uint(len(stamp)), script.log)
	libc.fflush(script.log)
}

@(private = "file")
log_step :: proc(s: string) {
	log_line("> %s", s)

	cmd := s
	if i := strings.index_byte(s, ':'); i >= 0 do cmd = s[:i]

	switch cmd {
	case "wait", "idle", "caption", "ticker", "record", "stop", "log", "snapshot", "state", "memory", "layers", "shot":
		return
	}

	text := strings.has_prefix(s, "note:") ? s[5:] : s
	a := swap(&script.ticker_mem)
	t := &script.ticker
	t[0], t[1], t[2] = strings.clone(t[1], a), strings.clone(t[2], a), strings.clone(text, a)
}

// Stops the script: the steps after this one don't run.
fail :: proc(format: string, args: ..any) {
	say("error: %s", fmt.tprintf(format, ..args))
	script.failed = true
	clear(&script.pending)
	clear(&script.gen)
	script.at = len(script.steps)
}

settle :: proc(max_s: f64 = 15) {
	script.idle_since = now()
	script.idle_max = max_s
}

@(private = "file")
run :: proc(s: string) {
	i := strings.index_byte(s, ':')
	cmd, arg := s, ""
	if i >= 0 do cmd, arg = s[:i], s[i + 1:]

	plat.input = true

	switch cmd {
	case "click", "dbl", "rclick", "hover", "move", "glide", "drag", "down", "up", "expect":
		// Aim at what the screen shows once it has settled after the step before.
		if strings.contains(arg, "@") && !script.settled {
			script.settled = true
			later("%s", s)
			settle(2)
			return
		}

		script.settled = false
	}

	switch cmd {
	case "shot":
		script.shot = swap_clone(&script.shot_mem, arg)
	case "record":
		record_start(arg)
	case "stop":
		record_stop()

	case "size":
		parts := strings.split(arg, "x", frame_alloc())
		if len(parts) == 2 {
			w, _ := strconv.parse_int(parts[0])
			h, _ := strconv.parse_int(parts[1])
			_ = sdl.SetWindowSize(plat.window, i32(w), i32(h))
			_ = sdl.SyncWindow(plat.window)
		}

	case "bare":
		// bare:ID[=state] draws frame ID alone, filling the window, for `designobo screenshot`.
		ref, state := arg, ""
		if k := strings.index_byte(arg, '='); k >= 0 do ref, state = arg[:k], arg[k + 1:]
		id, _ := strconv.parse_i64(ref)
		if !open_bare(id, state) do say("no frame %q", ref)
	case "board":
		id, _ := strconv.parse_i64(arg)
		if !open_board(id) do say("no page %q", arg)
	case "boardfit":
		board_fit(arg)
	case "boxes":
		if !board_boxes(arg) do say("can't write %s", arg)
	case "issues":
		if !board_issues(arg) do say("can't write %s", arg)
	case "home":
		open_dashboard()

	case "open":
		found := false

		for p in app.projects {
			if strings.contains(strings.to_lower(p.name, frame_alloc()), strings.to_lower(arg, frame_alloc())) {
				open_project(p.id)
				found = true
				break
			}
		}

		if !found {
			if app.screen != .Dashboard do open_dashboard()
			for p in app.projects {
				if strings.contains(strings.to_lower(p.name, frame_alloc()), strings.to_lower(arg, frame_alloc())) {
					open_project(p.id)
					found = true
					break
				}
			}
		}
		if !found do say("no project %q", arg)
		if found do settle(60)

	case "page", "visit":
		found := false
		for p in app.pages do if strings.contains(strings.to_lower(p.name, frame_alloc()), strings.to_lower(arg, frame_alloc())) {
			open_page(p.id)
			found = true
			break
		}
		if !found do say("no page %q", arg)
		if found && cmd == "page" do settle(60)
	case "cam", "camfit":
		n := nums(arg)
		if len(n) == 3 do camera_on_page(n[0], n[1], n[2], cmd == "camfit")
	case "camon":
		n := nums(arg)
		if len(n) != 2 || len(app.frames) == 0 do break
		f := app.frames[clamp(int(n[0]), 0, len(app.frames) - 1)]
		b, ok := r.node_world_rect(frame_key(f.id))
		if !ok do break
		c := canvas_rect()
		zoom := f64(n[1])
		r.camera_set_view(
			b[0] + b[2] / 2 - f64(c.x + c.w / 2) / zoom,
			b[1] + b[3] / 2 - f64(c.y + c.h / 2) / zoom,
			zoom,
		)
		cam_glide.on = false
		cam_smooth = {}
	case "select":
		select_only(..strings.split(arg, ",", frame_alloc()))

	case "tool":
		switch arg {
		case "move":
			app.tool = .Move
		case "frame":
			app.tool = .Frame
		case "rect":
			app.tool = .Rect
		case "text":
			app.tool = .Text
		case "hand":
			app.tool = .Hand
		case "comment":
			app.tool = .Comment
		}
	case "focus":
		set_focus(arg != "off")
	case "comments":
		app.comments_open = arg != "off"

	case "frame":
		// Selects the page's first frame whose name contains arg; frame:Name=state also shows a state.
		name, state := arg, ""
		if k := strings.index_byte(arg, '='); k >= 0 do name, state = arg[:k], arg[k + 1:]
		found := false

		for f in app.frames do if strings.contains(strings.to_lower(f.name, frame_alloc()), strings.to_lower(name, frame_alloc())) {
			select_only(frame_key(f.id))
			if k := strings.index_byte(arg, '='); k >= 0 do show_state(f.id, state)
			found = true
			break
		}
		if !found do say("no frame %q", name)
	case "fit":
		fit_view()
	case "snapshot":
		say_snapshot()

	case "expect":
		absent := strings.has_prefix(arg, "!")
		spec := strings.trim_prefix(strings.trim_prefix(arg, "!"), "@")
		t, found := find_target(spec)
		if absent && found do fail("%s %q is on screen", t.role, t.label)
		else if !absent && !found do fail("nothing on screen matches %q", spec)

	case "move", "hover":
		ps, _ := points(arg, 1) or_break
		if cmd == "hover" && script.record != nil do later("glide:%v,%v", ps[0].x, ps[0].y)
		else do plat.mouse = ps[0]

	case "glide":
		// glide:P[,ms] moves the pointer there smoothly, as a person would.
		ps, rest := points(arg, 1) or_break
		to := ps[0]
		from := plat.mouse
		ms := travel_ms(from, to)
		if len(rest) > 0 do ms = rest[0]

		steps := max(int(ms / 1000 * RECORD_FPS), 1)

		for k in 1 ..= steps {
			t := f32(k) / f32(steps)
			e := t * t * (3 - 2 * t)
			later("move:%v,%v", from.x + (to.x - from.x) * e, from.y + (to.y - from.y) * e)
		}
	case "note", "log":
	// Logged as steps (log_step).
	case "ticker":
		script.no_ticker = arg == "off"
	case "caption":
		script.caption = swap_clone(&script.caption_mem, arg)

	case "down", "up":
		// down:P, glides, then up:P drag by hand, looking at the screen between the steps.
		ps, _ := points(arg, 1) or_break
		if travel(cmd, ps[0]) do break
		plat.mouse = ps[0]
		if cmd == "down" do plat.down, plat.pressed, plat.clicks = true, true, 1
		else do plat.down, plat.released = false, true

	case "press":
		n := nums(arg)
		plat.mouse = {n[0], n[1]}
		plat.down, plat.pressed, plat.clicks = true, true, int(n[2])

	case "click", "dbl":
		ps, _ := points(arg, 1) or_break
		p := ps[0]
		if travel(cmd, p) do break
		plat.mouse = p
		times := cmd == "click" ? 1 : 2

		for k in 1 ..= times {
			later("press:%v,%v,%d", p.x, p.y, k)
			later("up:%v,%v", p.x, p.y)
		}
	case "back":
		plat.nav = -1
	case "forward":
		plat.nav = 1

	case "rclick":
		ps, _ := points(arg, 1) or_break
		if travel(cmd, ps[0]) do break
		plat.mouse = ps[0]
		plat.rpressed = true

	case "drag":
		ps, rest := points(arg, 2) or_break
		a, b := ps[0], ps[1]
		if travel("drag", a, tprintf(",%v,%v%s", b.x, b.y, len(rest) > 0 ? tprintf(",%v", rest[0]) : "")) do break

		ms: f32 = len(rest) > 0 ? rest[0] : 300
		steps := max(int(ms / 1000 * RECORD_FPS), 2)
		later("down:%v,%v", a.x, a.y)

		for k in 1 ..= steps {
			t := f32(k) / f32(steps)
			e := t * t * (3 - 2 * t)
			later("move:%v,%v", a.x + (b.x - a.x) * e, a.y + (b.y - a.y) * e)
		}

		later("up:%v,%v", b.x, b.y)

	case "type":
		if script.record != nil && strings.rune_count(arg) > 1 {
			for ch in arg {
				later("type:%c", ch)
				later("wait:45")
			}
			break
		}

		append(&plat.events, Input_Event{kind = .Text, text = strings.clone(arg, frame_alloc())})

	case "drop":
		parts := strings.split_n(arg, ",", 3, frame_alloc())
		if len(parts) == 3 {
			x, _ := strconv.parse_f32(parts[0])
			y, _ := strconv.parse_f32(parts[1])
			append(&plat.drops, strings.clone(parts[2]))
			plat.drop_at, plat.mouse = {x, y}, {x, y}
		}

	case "key":
		k, m := key_named(arg)
		append(&plat.events, Input_Event{kind = .Key, key = k, mods = m})
		plat.mods = m

	case "wheel":
		n := nums(arg)
		plat.wheel = {n[0], len(n) > 1 ? n[1] : 0}
		plat.wheel_px = {f64(plat.wheel.x), f64(plat.wheel.y)}
		plat.wheel_mods = {}
		if len(n) >= 4 do plat.mouse = {n[2], n[3]}

	case "notch":
		n := nums(arg)
		plat.wheel = {0, n[0] * 10}
		plat.wheel_px = {0, f64(n[0]) * 40}
		plat.wheel_step = true
		plat.wheel_mods = len(n) > 3 && n[3] != 0 ? {.Cmd} : {}
		if len(n) >= 3 do plat.mouse = {n[1], n[2]}

	case "zoom":
		n := nums(arg)
		plat.wheel = {0, n[0]}
		plat.wheel_px = {0, f64(n[0])}
		plat.wheel_mods = {.Cmd}
		if len(n) >= 3 do plat.mouse = {n[1], n[2]}

	case "pinch":
		n := nums(arg)
		plat.pinch = n[0]
		if len(n) >= 3 do plat.mouse = {n[1], n[2]}

	case "pan":
		n := nums(arg)
		ms: f32 = len(n) > 2 ? n[2] : 400
		steps := max(int(ms / 1000 * RECORD_FPS), 1)
		for _ in 0 ..< steps do later("wheel:%v,%v", n[0] / f32(steps), n[1] / f32(steps))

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
		script.hold_until = r.real_ms() + ms
	case "state":
		say_state()
	case "memory":
		say_memory()
	case "layers":
		for f in app.frames {
			say("%s %q at %.0f,%.0f", frame_key(f.id), f.name, f.x, f.y)
			if n := r.layer_rows(frame_key(f.id)); n > 0 {
				for line in strings.split_lines(strings.clone(string(r.st.ed.out[:]), frame_alloc()), frame_alloc()) {
					parts := strings.split(line, "\t", frame_alloc())
					depth, _ := strconv.parse_int(parts[3])
					say("%s%s %q (%s)", strings.repeat("  ", depth, frame_alloc()), parts[0], parts[1], parts[2])
				}
			}
		}

	case "quit":
		control.quit = true
		if !control.on do plat.quit = true
	case:
		say("unknown step %q", s)
	}
}

@(private = "file")
camera_on_page :: proc(u, v, z: f32, of_fit: bool) {
	if len(r.st.frames) == 0 do return
	fit_view(glide = false)
	zoom := of_fit ? r.st.cam.zoom * f64(z) : f64(z)

	x0, y0 := max(f64), max(f64)
	x1, y1 := min(f64), min(f64)
	for &fr in r.st.frames {
		b := fr.nodes[0].box
		x0, y0 = min(x0, fr.x + f64(b.x)), min(y0, fr.y + f64(b.y))
		x1, y1 = max(x1, fr.x + f64(b.x + b.w)), max(y1, fr.y + f64(b.y + b.h))
	}

	c := canvas_rect()
	wx, wy := x0 + (x1 - x0) * f64(u), y0 + (y1 - y0) * f64(v)
	r.camera_set_view(wx - f64(c.x + c.w / 2) / zoom, wy - f64(c.y + c.h / 2) / zoom, zoom)
	cam_glide.on = false
	cam_smooth = {}
}

say_memory :: proc() {
	lines: [dynamic]r.Mem_Line
	memory_lines(&lines, frame_alloc())

	say("memory %-9s %-24s %10s %9s", "area", "what", "MB", "count")
	for l in lines do say("memory %-9s %-24s %10.1f %9d", l.area, l.name, f64(l.bytes) / (1 << 20), l.count)
}

say_state :: proc() {
	say("cursor %v", plat.cursor)
	switch app.screen {
	case .Dashboard:
		say("at dashboard, %d projects", len(app.projects))
		for p in app.projects do say("  project %d %q, %d frames", p.id, p.name, p.frames)

		favs := make([dynamic]string, frame_alloc())
		for p in dash.favorites do append(&favs, p.name)
		say("favorites: %s", strings.join(favs[:], ", ", frame_alloc()))

	case .Welcome:
		say("at welcome, step %v", onboard.step)

	case .Editor:
		pg := ""
		for p in app.pages do if p.id == app.page do pg = p.name

		say(
			"at project %q, page %q (%d pages), %d frames, tool %v",
			app.project.name,
			pg,
			len(app.pages),
			len(app.frames),
			app.tool,
		)

		say("camera %.1f,%.1f zoom %.3f", r.st.cam.x, r.st.cam.y, r.st.cam.zoom)
		say("selection: %s", strings.join(app.selection[:], ", ", frame_alloc()))
		for id in app.selection {
			if b, ok := r.node_world_rect(id); ok do say("  %s at %.0f,%.0f size %.0fx%.0f", id, b[0], b[1], b[2], b[3])
		}

		if r.st.te.active {
			n := r.text_edit_state()
			out := string(r.st.ed.out[:n])
			say("editing text of %s: %q", string(r.st.te.id[:]), out[strings.last_index_byte(out, '\n') + 1:])
		}

		say("undo %d, redo %d", len(app.undo), len(app.redo))
		open := 0
		for c in app.comments do if c.resolved_at == 0 do open += 1

		say(
			"focus %v, comments %d open of %d, panel %v, %d frames with states",
			app.focus,
			open,
			len(app.comments),
			app.comments_open,
			len(app.states),
		)

		for fid, st in app.shown do say("  %s shows state %q", frame_key(fid), st)
	}

	say("history: %d back, %d forward", len(nav.back), len(nav.fwd))

	say(
		"window %.0fx%.0f points at %.1fx; pending loads %d; last frame %d instances, %d draws",
		plat.w,
		plat.h,
		plat.density,
		r.pending_loads(),
		r.st.stats.instances,
		r.st.stats.draw_calls,
	)

	if app.toast != "" && now() - app.toast_t < 3 do say("toast %q", app.toast)
}

// --- Targets: what a script aims at, the way a person reads the screen rather than coordinates.

// Everything on screen to aim at now: the chrome's named controls not covered by what's drawn
// over them, the page's frames, and the layers of the frames holding the selection.
screen_targets :: proc() -> [dynamic]Target {
	out := make([dynamic]Target, frame_alloc())
	for t in ui.targets() {
		if ui.reachable(t) do append(&out, t)
	}

	if app.screen != .Editor || app.bare do return out
	view := canvas_rect()

	for f in app.frames {
		key := frame_key(f.id)
		if a, ok := on_canvas(view, key); ok do append(&out, Target{ui.id(key), a, "frame", f.name, 0})
	}

	seen := make(map[i64]bool, allocator = frame_alloc())
	for sel in app.selection {
		fid := frame_of_node(sel)
		if fid == 0 || seen[fid] do continue
		seen[fid] = true
		key := frame_key(fid)
		if r.layer_rows(key) == 0 do continue

		rows := strings.clone(string(r.st.ed.out[:]), frame_alloc())
		for line in strings.split_lines(rows, frame_alloc()) {
			parts := strings.split(line, "\t", frame_alloc())
			if len(parts) < 3 || parts[0] == key do continue
			label := parts[1] != "" ? parts[1] : parts[2]
			if a, ok := on_canvas(view, parts[0]); ok do append(&out, Target{ui.id(parts[0]), a, "node", label, 0})
		}
	}

	return out
}

@(private = "file")
covered :: proc(a: Rect) -> bool {
	return ui.covered(center(a))
}

@(private = "file")
center :: proc(a: Rect) -> [2]f32 {
	return {a.x + a.w / 2, a.y + a.h / 2}
}

// Node id's part of the canvas that shows, in window points.
@(private = "file")
on_canvas :: proc(view: Rect, id: string) -> (Rect, bool) {
	b, ok := r.node_world_rect(id)
	if !ok do return {}, false

	p := screen_of(b[0], b[1])
	z := f32(r.st.cam.zoom)
	x0, y0 := max(p.x, view.x), max(p.y, view.y)
	x1, y1 := min(p.x + f32(b[2]) * z, view.x + view.w), min(p.y + f32(b[3]) * z, view.y + view.h)

	a := Rect{x0, y0, x1 - x0, y1 - y0}

	if a.w < 2 || a.h < 2 || covered(a) do return {}, false
	return a, true
}

find_target :: proc(spec: string) -> (Target, bool) {
	ts := screen_targets()

	if len(spec) > 1 && spec[0] == 'e' {
		if n, ok := strconv.parse_int(spec[1:]); ok {
			if n < 1 || n > len(script.refs) do return {}, false
			ref := script.refs[n - 1]
			for t in ts do if t.id == ref.id do return t, true
			for t in ts do if t.role == ref.role && t.label == ref.label do return t, true
			return {}, false
		}
	}

	want, role := spec, ""
	nth := 1

	if k := strings.last_index_byte(want, '#'); k > 0 {
		if n, ok := strconv.parse_int(want[k + 1:]); ok && n > 0 do want, nth = want[:k], n
	}

	if k := strings.index_byte(want, ':'); k > 0 {
		for t in ts do if t.role == want[:k] {
			role, want = want[:k], want[k + 1:]
			break
		}
	}

	want = strings.to_lower(strings.trim_space(want), frame_alloc())

	// Exact labels first, then labels starting with it, then labels holding it.
	for rank in 0 ..< 3 {
		seen := 0

		for t in ts {
			if role != "" && t.role != role do continue
			l := strings.to_lower(t.label, frame_alloc())
			hit := rank == 0 ? l == want : rank == 1 ? strings.has_prefix(l, want) : strings.contains(l, want)
			if !hit do continue
			seen += 1
			if seen == nth do return t, true
		}
	}

	return {}, false
}

// Reads n points (x,y or @target) from s, then any numbers after them.
@(private = "file")
points :: proc(s: string, n: int) -> (ps: [dynamic][2]f32, rest: [dynamic]f32, ok: bool) {
	ps = make([dynamic][2]f32, frame_alloc())
	rest = make([dynamic]f32, frame_alloc())
	parts := strings.split(s, ",", frame_alloc())
	i := 0

	for len(ps) < n {
		if i >= len(parts) {
			fail("%q needs %d points", s, n)
			return
		}
		p := strings.trim_space(parts[i])

		if strings.has_prefix(p, "@") {
			t, found := find_target(p[1:])
			if !found {
				fail("nothing on screen matches %q", p)
				return
			}
			append(&ps, center(t.a))
			i += 1
		} else {
			if i + 1 >= len(parts) {
				fail("%q needs %d points", s, n)
				return
			}
			x, _ := strconv.parse_f32(p)
			y, _ := strconv.parse_f32(strings.trim_space(parts[i + 1]))
			append(&ps, [2]f32{x, y})
			i += 2
		}
	}

	for ; i < len(parts); i += 1 {
		v, _ := strconv.parse_f32(strings.trim_space(parts[i]))
		append(&rest, v)
	}

	return ps, rest, true
}

@(private = "file")
travel_ms :: proc(from, to: [2]f32) -> f32 {
	d := to - from
	return clamp(250 + 0.45 * f32(abs(d.x) + abs(d.y)), 250, 800)
}

// While recording, the pointer first travels to p and rests a moment; then the step runs again
// with coordinates. False when it's there already, or not recording.
@(private = "file")
travel :: proc(cmd: string, p: [2]f32, rest := "") -> bool {
	if script.record == nil do return false

	d := p - plat.mouse
	if abs(d.x) + abs(d.y) < 3 do return false

	later("glide:%v,%v", p.x, p.y)
	later("wait:140")
	later("%s:%v,%v%s", cmd, p.x, p.y, rest)
	return true
}

say_snapshot :: proc() {
	switch app.screen {
	case .Dashboard:
		say("dashboard, %d projects", len(app.projects))
	case .Welcome:
		say("welcome, step %v", onboard.step)
	case .Editor:
		pg := ""
		for p in app.pages do if p.id == app.page do pg = p.name
		say(
			"project %q, page %q, tool %v, selection: %s",
			app.project.name,
			pg,
			app.tool,
			strings.join(app.selection[:], ", ", frame_alloc()),
		)
	}

	ts := screen_targets()
	clear(&script.refs)

	a := swap(&script.refs_mem)
	for t in ts {
		append(&script.refs, Ref{t.id, strings.clone(t.role, a), strings.clone(t.label, a)})

		c := center(t.a)
		label := t.label
		if len(label) > 60 do label = tprintf("%s…", strings.trim_space(label[:60]))
		focused := t.id == ui.focus ? " (typing)" : ""
		say("e%d %s %q %.0f,%.0f%s", len(script.refs), t.role, label, c.x, c.y, focused)
	}
}

// Before a frame: ask the host for its pixels when a shot wants them.
script_before_frame :: proc() {
	if script.shot != "" do r.host.capture = true
}

script_after_frame :: proc() {
	if script.record != nil {
		if r.host.frame_w != script.record_w || r.host.frame_h != script.record_h {
			say("recording stopped: the window changed size")
			record_stop()
		} else if r.video_frame() {
			script.record_n += 1
			r.clock.ms += 1000.0 / RECORD_FPS
			// Loads run in real time: while a step waits for them, frames keep the video's pace.
			if script.idle_since > 0 {
				left := script.record_real + 1000.0 / RECORD_FPS - r.real_ms()
				if left > 0 do sdl.Delay(u32(left))
			}
			script.record_real = r.real_ms()
		}
	}

	if r.host.pixels == nil do return

	w, h := r.host.pixels_w, r.host.pixels_h

	if script.shot != "" {
		if strings.has_suffix(script.shot, ".tif") {
			save_tiff(script.shot, r.host.pixels, w, h)
		} else {
			save_png(script.shot, r.host.pixels, w, h)
		}
		say("shot %s (%dx%d)", script.shot, w, h)
		script.shot = ""
	}

	r.host.pixels = nil
}

@(private = "file")
record_sink :: proc(px: []u8, at: u64, mouse: [3]f32) {
	if script.record != nil do libc.fwrite(raw_data(px), 1, uint(len(px)), script.record)
}

save_png :: proc(path: string, px: []u8, w, h: u32) {
	if dir, _ := os.split_path(path); dir != "" do _ = os.make_directory_all(dir)

	img := image.Image {
		width    = int(w),
		height   = int(h),
		channels = 4,
		depth    = 8,
	}

	img.pixels = make([dynamic]u8, len(px), frame_alloc())
	copy(img.pixels[:], px)

	for i := 3; i < len(px); i += 4 do img.pixels[i] = 255
	if err := png.save_to_file(path, &img, level = .Fastest); err != nil do say("can't save %s: %v", path, err)
}

save_tiff :: proc(path: string, px: []u8, w, h: u32) {
	if dir, _ := os.split_path(path); dir != "" do _ = os.make_directory_all(dir)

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

	data := u32le(size_of(Header))
	head := Header {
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
			{273, 4, 1, data},
			{277, 3, 1, 4},
			{278, 4, 1, u32le(h)},
			{279, 4, 1, u32le(len(px))},
			{338, 3, 1, 2},
		},
		bits    = {8, 8, 8, 8},
	}

	buf := make([]u8, size_of(Header) + len(px), frame_alloc())
	copy(buf, (cast([^]u8)&head)[:size_of(Header)])
	copy(buf[size_of(Header):], px)

	for i := size_of(Header) + 3; i < len(buf); i += 4 do buf[i] = 255
	if err := os.write_entire_file(path, buf); err != nil do say("can't save %s: %v", path, err)
}

record_start :: proc(path: string) {
	if script.record != nil do record_stop()
	if r.video.on {
		say("can't record: the perf recorder is on")
		return
	}
	if dir, _ := os.split_path(path); dir != "" do _ = os.make_directory_all(dir)

	w, h, bgra := r.video_start(max(u32), record_sink)

	cmd := fmt.ctprintf(
		"ffmpeg -loglevel error -y -f rawvideo -pix_fmt %s -s %dx%d -framerate %d -i - -c:v libx264 -preset ultrafast -pix_fmt yuv420p %s",
		bgra ? "bgra" : "rgba",
		w,
		h,
		RECORD_FPS,
		sh_quote(path),
	)

	// A failed ffmpeg must stop the recording, not kill the app on the next write.
	posix.signal(.SIGPIPE, auto_cast posix.SIG_IGN)
	script.record = (^libc.FILE)(posix.popen(cmd, "w"))
	script.record_w, script.record_h = r.host.frame_w, r.host.frame_h
	script.record_n = 0

	if script.record == nil {
		r.video_stop()
		say("can't start ffmpeg")
		return
	}

	script.record_path = swap_clone(&script.record_mem, path)
	script.log = libc.fopen(fmt.ctprintf("%s.log", strings.trim_suffix(path, ".mp4")), "w")
	script.ticker = {}
	r.clock_start()
	say("recording %s", path)
}

// Ends the video, and saves a contact sheet of 12 frames from it beside it (path-sheet.png), to
// look the video over without watching it.
record_stop :: proc() {
	if script.record == nil do return

	r.video_stop()
	posix.pclose((^posix.FILE)(script.record))
	script.record = nil
	r.clock_stop()
	say("recorded %d frames (%.1f s)", script.record_n, f64(script.record_n) / RECORD_FPS)

	if script.log != nil {
		libc.fclose(script.log)
		script.log = nil
	}

	if script.record_n == 0 do return

	base := strings.trim_suffix(script.record_path, ".mp4")
	sheet := tprintf("%s-sheet.png", base)

	cmd := fmt.ctprintf(
		"ffmpeg -loglevel error -y -i %s -vf \"select=not(mod(n\\,%d)),scale=480:-2,tile=4x3\" -frames:v 1 -fps_mode vfr %s",
		sh_quote(script.record_path),
		max(script.record_n / 12, 1),
		sh_quote(sheet),
	)

	if libc.system(cmd) == 0 do say("sheet %s", sheet)
}

sh_quote :: proc(s: string) -> string {
	escaped, _ := strings.replace_all(s, "'", `'\''`, context.temp_allocator)
	return strings.concatenate({"'", escaped, "'"}, context.temp_allocator)
}

// Recordings show where the pointer is (a touch-style dot, bigger while pressed) and a caption.
script_overlay :: proc() {
	if script.record == nil do return

	if script.caption != "" {
		if ui.open(
			{
				float = {to = .Window, on = .Top, self = .Top, offset = {0, 24}, z = 400},
				height = ui.fixed(44),
				padding = {x = 20},
				justify = .Center,
				radius = 22,
				fill = ui.shade(theme.HUD, 235),
				line = theme.LINE,
				shadow = {{0, 8}, 24, ui.shade(theme.BLACK, 120)},
				passive = true,
			},
		) {
			ui.label(script.caption, {weight = .Medium})
		}
	}

	if !script.no_ticker {
		if ui.open(
			{
				float = {to = .Window, on = .Bottom_Left, self = .Bottom_Left, offset = {16, -16}, z = 400},
				gap = 4,
				passive = true,
			},
		) {
			for t, i in script.ticker {
				if t == "" do continue
				last := i == len(script.ticker) - 1
				if ui.open(
					{
						height = ui.fixed(24),
						padding = {x = 8},
						justify = .Center,
						radius = 6,
						fill = ui.shade(theme.BLACK, last ? 200 : 120),
						passive = true,
					},
				) {
					ui.label(t, {variant = .Label, tone = last ? .Warning : .Secondary, width = ui.fit(0, plat.w / 2)})
				}
			}
		}
	}

	d: f32 = plat.down ? 30 : 22
	p := plat.mouse
	dot := Rect{p.x - d / 2, p.y - d / 2, d, d}
	ui.paint_rect(dot, ui.shade(theme.WHITE, plat.down ? 150 : 110), d / 2)
	ui.paint_stroke(dot, ui.shade(theme.BLACK, 140), d / 2, 2)
}
