package motion_viewer

import m "../../src/motion"
import r "../../src/render"
import "core:fmt"
import "core:image"
import "core:image/png"
import "core:math"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import "core:unicode/utf8"
import sdl "vendor:sdl3"

HERE :: #directory
ROOT :: HERE + "/../.."
ANIMATIONS :: ROOT + "/animations"
OUT :: ROOT + "/build/animations"
STATE :: OUT + "/state"
RESTART :: 75

FONTS :: [4][]u8 {
	#load("../../assets/fonts/InterVariable.ttf"),
	#load("../../assets/fonts/InterVariable-Italic.ttf"),
	#load("../../assets/fonts/NotoColorEmoji-COLRv1.ttf"),
	#load("../../assets/fonts/FunnelDisplay-Variable.ttf"),
}

USAGE :: `usage:
  motion                                        open the viewer
  motion render NAME [-every S] [-at S] [-from S] [-to S] [-scale N]
                                                write frames and a contact sheet to build/animations/NAME;
                                                NAME is a scene, a group (all its variants) or "all"`

SIDEBAR :: 260
KNOBS :: 280
BAR :: 84
HOLD :: 0.8
ROW :: 30

WINDOW_BG :: 0x111214
SIDE :: 0x18191c
LINE :: 0x2a2c31
HOVER :: 0x1f2125
PICKED :: 0x26282d
TEXT :: 0xe8e6e1
MUTED :: 0x8d9099
FAINT :: 0x5d616b
ACCENT :: 0x2f7cf6

Doc :: struct {
	tunes:     m.Tunes,
	tune_seen: time.Time,
}

Change :: struct {
	scene:         int,
	name:          string,
	before, after: f32,
}

Drag :: enum {
	None,
	Scrub,
	Knob,
}

Viewer :: struct {
	window:     ^sdl.Window,
	w, h, dpr:  f32,
	scene:      int,
	t:          f32,
	playing:    bool,
	looping:    bool,
	speed:      f32,
	compare:    bool,
	knobs_open: bool,
	help:       bool,
	mouse:      [2]f32,
	clicked:    bool,
	released:   bool,
	held:       bool,
	wheel:      f32,
	drag:       Drag,
	drag_from:  [2]f32,
	drag_value: f32,
	drag_index: int,
	drag_moved: bool,
	knob:       int,
	scroll:     f32,
	undo:       [dynamic]Change,
	redo:       [dynamic]Change,
	docs:       [len(m.scenes)]Doc,
	pointer:    sdl.SystemCursor,
	cursors:    [sdl.SystemCursor]^sdl.Cursor,
	checked:    f64,
	quit:       bool,
	code:       int,
}

v: Viewer

main :: proc() {
	args := os.args[1:]
	if len(args) > 0 && args[0] == "render" do os.exit(render_main(args[1:]))
	if len(args) > 0 {
		fmt.eprintln(USAGE)
		os.exit(2)
	}
	view_main()
}

die :: proc(what: string) -> ! {
	fmt.eprintfln("motion: %s failed: %s", what, sdl.GetError())
	os.exit(1)
}

gpu_init :: proc(w, h: i32, hidden: bool, dpr: f32 = 0) -> ^sdl.Window {
	if !sdl.Init({.VIDEO}) do die("SDL_Init")
	flags: sdl.WindowFlags = {.HIGH_PIXEL_DENSITY, .RESIZABLE}
	if hidden do flags += {.HIDDEN}
	window := sdl.CreateWindow("Motion", w, h, flags)
	if window == nil do die("SDL_CreateWindow")
	dev := sdl.CreateGPUDevice({.MSL}, false, nil)
	if dev == nil do die("SDL_CreateGPUDevice")
	if !sdl.ClaimWindowForGPUDevice(dev, window) do die("SDL_ClaimWindowForGPUDevice")
	if !hidden do _ = sdl.SetGPUSwapchainParameters(dev, window, .SDR, .VSYNC)
	r.host_init(dev, window, sdl.GetGPUSwapchainTextureFormat(dev, window), FONTS)
	r.host.hidden = hidden
	density := dpr
	if density <= 0 do density = max(sdl.GetWindowPixelDensity(window), 1)
	if !r.renderer_init(f32(w), f32(h), density) {
		fmt.eprintln("motion: the renderer failed to start")
		os.exit(1)
	}
	return window
}

scene :: proc() -> ^m.Scene {
	return &m.scenes[v.scene]
}

doc :: proc() -> ^Doc {
	return &v.docs[v.scene]
}

scene_file :: proc(i: int, name: string) -> string {
	return fmt.tprintf("%s/%s/%s", ANIMATIONS, m.scenes[i].name, name)
}

use :: proc(i: int) {
	m.use_tunes(&v.docs[i].tunes)
}

duration :: proc(i: int) -> f32 {
	use(i)
	return m.tune("duration", m.scenes[i].duration)
}

group :: proc(allocator := context.temp_allocator) -> []int {
	out := make([dynamic]int, allocator)
	for s, i in m.scenes do if s.group == scene().group do append(&out, i)
	return out[:]
}

total :: proc() -> f32 {
	if !v.compare do return duration(v.scene)
	longest: f32
	for i in group() do longest = max(longest, duration(i))
	return longest
}

view_main :: proc() {
	_ = sdl.SetHint(sdl.HINT_MOUSE_FOCUS_CLICKTHROUGH, "1")
	v.window = gpu_init(1480, 900, false)
	_ = sdl.SetWindowMinimumSize(v.window, 1100, 640)
	for c in sdl.SystemCursor do v.cursors[c] = sdl.CreateSystemCursor(c)
	v.speed, v.looping, v.playing, v.knobs_open = 1, true, true, true
	v.knob = -1
	for _, i in m.scenes do load(i)
	state_load()

	last := time.tick_now()
	for !v.quit {
		now := time.tick_now()
		dt := min(f32(time.duration_seconds(time.tick_diff(last, now))), 0.1)
		last = now
		events()
		step(dt)
		watch()
		frame()
		free_all(context.temp_allocator)
	}
	state_save()
	os.exit(v.code)
}

load :: proc(i: int) {
	v.docs[i].tune_seen = tune_read(i)
}

open_scene :: proc(i: int, keep_time := false) {
	if i == v.scene && keep_time do return
	v.scene = i
	v.knob, v.scroll = -1, 0
	if !keep_time {
		v.t = 0
		v.playing = true
	}
}

events :: proc() {
	v.clicked, v.released, v.wheel = false, false, 0
	e: sdl.Event
	for sdl.PollEvent(&e) {
		#partial switch e.type {
		case .QUIT, .WINDOW_CLOSE_REQUESTED:
			v.quit = true
		case .MOUSE_MOTION:
			v.mouse = {e.motion.x, e.motion.y}
		case .MOUSE_BUTTON_DOWN:
			if e.button.button == 1 {
				v.mouse = {e.button.x, e.button.y}
				v.clicked, v.held = true, true
			}
		case .MOUSE_BUTTON_UP:
			if e.button.button == 1 do v.held, v.released = false, true
		case .MOUSE_WHEEL:
			v.wheel += e.wheel.y
		case .KEY_DOWN:
			key(e.key.key, e.key.mod)
		}
	}
}

take_click :: proc(a: m.Rect) -> bool {
	if v.clicked && inside(a) {
		v.clicked = false
		return true
	}
	return false
}

key :: proc(k: sdl.Keycode, mod: sdl.Keymod) {
	cmd := mod & sdl.KMOD_GUI != {}
	shift := mod & sdl.KMOD_SHIFT != {}

	if cmd {
		switch k {
		case sdl.K_R:
			v.code = RESTART
			v.quit = true
		case sdl.K_Q, sdl.K_W:
			v.quit = true
		case sdl.K_Z:
			if shift do redo()
			else do undo()
		}
		return
	}

	if v.knob >= 0 {
		knobs := &doc().tunes.order
		if v.knob >= len(knobs) do v.knob = -1
		else {
			kn := knobs[v.knob]
			switch k {
			case sdl.K_LEFT, sdl.K_RIGHT:
				dir: f32 = k == sdl.K_LEFT ? -1 : 1
				value, _ := m.tune_value(&doc().tunes, kn.name)
				knob_commit(v.scene, kn.name, value, snap(kn, value + dir * knob_step(kn) * (shift ? 10 : 1)))
				return
			case sdl.K_UP:
				v.knob = max(v.knob - 1, 0)
				return
			case sdl.K_DOWN:
				v.knob = min(v.knob + 1, len(knobs) - 1)
				return
			case sdl.K_BACKSPACE, sdl.K_DELETE:
				value, _ := m.tune_value(&doc().tunes, kn.name)
				knob_commit(v.scene, kn.name, value, kn.default)
				return
			case sdl.K_ESCAPE:
				v.knob = -1
				return
			}
		}
	}

	frame_step: f32 = shift ? 0.5 : 1.0 / 60
	switch k {
	case sdl.K_SPACE:
		if !v.playing && v.t >= total() do v.t = 0
		v.playing = !v.playing
	case sdl.K_R:
		v.t = 0
		v.playing = true
	case sdl.K_LEFT:
		v.playing = false
		v.t = max(min(v.t, total()) - frame_step, 0)
	case sdl.K_RIGHT:
		v.playing = false
		v.t = min(v.t + frame_step, total())
	case sdl.K_UP:
		open_scene((v.scene + len(m.scenes) - 1) % len(m.scenes), v.compare)
	case sdl.K_DOWN:
		open_scene((v.scene + 1) % len(m.scenes), v.compare)
	case sdl.K_1:
		v.speed = 1
	case sdl.K_2:
		v.speed = 0.5
	case sdl.K_3:
		v.speed = 0.25
	case sdl.K_L:
		v.looping = !v.looping
	case sdl.K_C:
		v.compare = !v.compare
	case sdl.K_K:
		v.knobs_open = !v.knobs_open
		if !v.knobs_open do v.knob = -1
	case sdl.K_SLASH:
		v.help = !v.help
	case sdl.K_ESCAPE:
		if v.help do v.help = false
		else if v.compare do v.compare = false
	}
}

step :: proc(dt: f32) {
	if !v.playing || v.drag == .Scrub do return
	end := total()
	v.t += dt * v.speed
	if v.t < end do return
	if !v.looping {
		v.t = end
		v.playing = false
	} else if v.t >= end + HOLD {
		v.t = 0
	}
}

watch :: proc() {
	now := f64(sdl.GetTicks()) / 1000
	if now - v.checked < 0.25 do return
	v.checked = now
	for _, i in m.scenes {
		d := &v.docs[i]
		if mt, err := os.modification_time_by_path(scene_file(i, "tune.txt")); err == nil && mt != d.tune_seen {
			d.tune_seen = tune_read(i)
		}
	}
}

tune_read :: proc(i: int) -> time.Time {
	path := scene_file(i, "tune.txt")
	data, err := os.read_entire_file(path, context.temp_allocator)
	m.tune_parse(&v.docs[i].tunes, err == nil ? string(data) : "")
	mt, _ := os.modification_time_by_path(path)
	return mt
}

tune_header :: proc(i: int) -> string {
	return fmt.tprintf(
		"# %s %s: times in seconds; \".after\" counts from the beat before.\n# Save and the viewer replays with the new values.\n\n",
		m.scenes[i].group,
		m.scenes[i].title,
	)
}

tune_write_missing :: proc(i: int) {
	missing := m.tune_missing(&v.docs[i].tunes)
	if missing == "" do return
	path := scene_file(i, "tune.txt")
	old, err := os.read_entire_file(path, context.temp_allocator)
	head := err == nil ? string(old) : tune_header(i)
	if head != "" && !strings.has_suffix(head, "\n") do head = fmt.tprintf("%s\n", head)
	tune_write(i, fmt.tprintf("%s%s", head, missing))
}

tune_write :: proc(i: int, text: string) {
	_ = os.make_directory_all(fmt.tprintf("%s/%s", ANIMATIONS, m.scenes[i].name))
	if os.write_entire_file(scene_file(i, "tune.txt"), text) != nil do return
	v.docs[i].tune_seen = tune_read(i)
}

tune_store :: proc(i: int, name: string, value: f32) {
	m.tune_set(&v.docs[i].tunes, name, value)
	path := scene_file(i, "tune.txt")
	old, err := os.read_entire_file(path, context.temp_allocator)
	b := strings.builder_make(context.temp_allocator)
	found := false
	line_for := fmt.tprintf("%-20s = %s", name, m.number(value))
	if err != nil do strings.write_string(&b, tune_header(i))
	rest := err == nil ? string(old) : ""
	for line in strings.split_lines_iterator(&rest) {
		l := strings.trim_space(line)
		end := strings.index_any(l, "= \t#")
		if !found && end > 0 && l[:end] == name {
			strings.write_string(&b, line_for)
			found = true
		} else {
			strings.write_string(&b, line)
		}
		strings.write_byte(&b, '\n')
	}
	if !found do fmt.sbprintln(&b, line_for)
	tune_write(i, strings.to_string(b))
}

knob_step :: proc(k: m.Knob) -> f32 {
	return abs(k.default) >= 10 ? 1 : 0.05
}

snap :: proc(k: m.Knob, value: f32) -> f32 {
	unit: f32 = abs(k.default) >= 10 ? 0.5 : 0.01
	out := math.round(value / unit) * unit
	if k.default >= 0 && !strings.has_suffix(k.name, "bounce") do out = max(out, 0)
	return out
}

knob_commit :: proc(i: int, name: string, before, after: f32) {
	if before == after do return
	append(&v.undo, Change{scene = i, name = name, before = before, after = after})
	clear(&v.redo)
	tune_store(i, name, after)
}

change_apply :: proc(c: Change, back: bool) {
	tune_store(c.scene, c.name, back ? c.before : c.after)
	open_scene(c.scene, true)
}

undo :: proc() {
	if len(v.undo) == 0 do return
	c := pop(&v.undo)
	change_apply(c, true)
	append(&v.redo, c)
}

redo :: proc() {
	if len(v.redo) == 0 do return
	c := pop(&v.redo)
	change_apply(c, false)
	append(&v.undo, c)
}

state_load :: proc() {
	data, err := os.read_entire_file(STATE, context.temp_allocator)
	if err != nil do return
	fields := strings.fields(string(data), context.temp_allocator)
	if len(fields) < 2 do return
	i := m.find_scene(fields[0])
	if i < 0 do return
	v.scene = i
	v.t, _ = strconv.parse_f32(fields[1])
	if len(fields) >= 3 do v.speed, _ = strconv.parse_f32(fields[2])
	if v.speed <= 0 do v.speed = 1
	if len(fields) >= 4 do v.compare = fields[3] == "compare"
	if len(fields) >= 5 do v.knobs_open = fields[4] != "noknobs"
}

state_save :: proc() {
	_ = os.make_directory_all(OUT)
	_ = os.write_entire_file(
		STATE,
		fmt.tprintf(
			"%s %.3f %.2f %s %s\n",
			scene().name,
			v.t,
			v.speed,
			v.compare ? "compare" : "single",
			v.knobs_open ? "knobs" : "noknobs",
		),
	)
}

inside :: proc(a: m.Rect) -> bool {
	return v.mouse.x >= a.x && v.mouse.x < a.x + a.w && v.mouse.y >= a.y && v.mouse.y < a.y + a.h
}

fit :: proc(s: string, size: f32, max_w: f32, weight := m.Weight.Regular) -> string {
	if m.measure(s, size, .Sans, weight) <= max_w do return s
	cut := s
	for len(cut) > 0 {
		_, n := utf8.decode_last_rune_in_string(cut)
		cut = cut[:len(cut) - n]
		out := fmt.tprintf("%s…", strings.trim_right_space(cut))
		if m.measure(out, size, .Sans, weight) <= max_w do return out
	}
	return "…"
}

chip :: proc(x, y: f32, label: string, tint: u32) -> (width: f32, hit: bool) {
	w := m.measure(label, 12, .Sans, .Medium) + 18
	b := m.Rect{x, y, w, 24}
	hover := inside(b)
	m.rrect(b, 7, m.rgb(tint, hover ? 0.28 : 0.16))
	m.text(x + 9, y + 16.5, label, 12, m.rgb(tint), .Sans, .Medium)
	if hover do v.pointer = .POINTER
	return w, take_click(b)
}

frame :: proc() {
	ww, hh: i32
	_ = sdl.GetWindowSize(v.window, &ww, &hh)
	v.w, v.h, v.dpr = f32(ww), f32(hh), max(sdl.GetWindowPixelDensity(v.window), 1)
	r.st.css_w, r.st.css_h, r.st.dpr = v.w, v.h, v.dpr
	r.st.background = {17, 18, 20, 255}
	v.pointer = .DEFAULT
	v.t = min(v.t, total() + HOLD)

	r.host_poll()
	r.render_begin(false)
	m.set_view(0, 0, 1, v.dpr, v.w, v.h)
	timeline()
	knobs()
	sidebar()
	stage()
	if v.help do help()
	r.render_end()

	if v.released {
		if v.drag == .Knob {
			d := doc()
			if v.drag_index < len(d.tunes.order) {
				kn := d.tunes.order[v.drag_index]
				if v.drag_moved {
					now, _ := m.tune_value(&d.tunes, kn.name)
					m.tune_set(&d.tunes, kn.name, v.drag_value)
					knob_commit(v.scene, kn.name, v.drag_value, now)
				} else {
					v.knob = v.drag_index
				}
			}
		}
		v.drag = .None
	}
	if v.drag == .Knob && v.drag_moved do v.pointer = .EW_RESIZE
	_ = sdl.SetCursor(v.cursors[v.pointer])

	for i in shown() do tune_write_missing(i)
}

shown :: proc() -> []int {
	if v.compare do return group()
	out := make([]int, 1, context.temp_allocator)
	out[0] = v.scene
	return out
}

stage_area :: proc() -> m.Rect {
	right := v.knobs_open ? f32(KNOBS) : 0
	return {SIDEBAR, 0, v.w - SIDEBAR - right, v.h - BAR}
}

stage :: proc() {
	area := stage_area()
	if !v.compare {
		s := scene()
		scale := min((area.w - 40) / s.w, (area.h - 40) / s.h)
		x := area.x + (area.w - s.w * scale) / 2
		y := area.y + (area.h - s.h * scale) / 2
		draw_tile(v.scene, x, y, scale, duration(v.scene))
		return
	}

	ids := group()
	cols := len(ids) <= 1 ? 1 : 2
	rows := (len(ids) + cols - 1) / cols
	PAD :: 28
	LABEL_H :: 26
	cell_w := (area.w - PAD * f32(cols + 1)) / f32(cols)
	cell_h := (area.h - PAD * f32(rows + 1)) / f32(rows)
	for i, n in ids {
		s := &m.scenes[i]
		scale := min(cell_w / s.w, (cell_h - LABEL_H) / s.h)
		cx := area.x + PAD + f32(n % cols) * (cell_w + PAD)
		cy := area.y + PAD + f32(n / cols) * (cell_h + PAD)
		x := cx + (cell_w - s.w * scale) / 2
		y := cy + LABEL_H + (cell_h - LABEL_H - s.h * scale) / 2
		box := m.Rect{x, y, s.w * scale, s.h * scale}
		m.set_view(0, 0, 1, v.dpr, v.w, v.h)
		hover := inside(box)
		m.text(x, y - 10, s.title, 13, m.rgb(i == v.scene ? TEXT : MUTED), .Sans, .Medium)
		draw_tile(i, x, y, scale, duration(i))
		m.set_view(0, 0, 1, v.dpr, v.w, v.h)
		if i == v.scene do m.stroke({x - 3, y - 3, box.w + 6, box.h + 6}, 12, 2, m.rgb(ACCENT))
		else if hover do m.stroke({x - 3, y - 3, box.w + 6, box.h + 6}, 12, 1.5, m.rgb(0x4a4f59))
		if hover do v.pointer = .POINTER
		if take_click(box) {
			if i == v.scene do v.compare = false
			else do open_scene(i, true)
		}
	}
}

draw_tile :: proc(i: int, x, y, scale, end: f32) {
	s := &m.scenes[i]
	m.set_view(0, 0, 1, v.dpr, v.w, v.h)
	m.shadow({x, y, s.w * scale, s.h * scale}, 0, {0, 10}, 40, m.rgb(0x000000, 0.5))
	use(i)
	m.draw_scene(s, min(v.t, end), x, y, scale, v.dpr)
	m.set_view(0, 0, 1, v.dpr, v.w, v.h)
}

sidebar :: proc() {
	m.set_view(0, 0, 1, v.dpr, v.w, v.h)
	m.rrect({0, 0, SIDEBAR, v.h}, 0, m.rgb(SIDE))
	m.rrect({SIDEBAR - 1, 0, 1, v.h}, 0, m.rgb(LINE))

	y: f32 = 22
	last := ""
	for sc, i in m.scenes {
		if sc.group != last {
			last = sc.group
			m.text(20, y + 12, sc.group, 12, m.rgb(MUTED), .Sans, .Semibold)
			cw := m.measure(v.compare ? "Single" : "Compare all", 12, .Sans, .Medium) + 18
			if sc.group == scene().group {
				_, hit := chip(SIDEBAR - 14 - cw, y - 3, v.compare ? "Single" : "Compare all", ACCENT)
				if hit do v.compare = !v.compare
			}
			y += 26
		}
		row := m.Rect{10, y, SIDEBAR - 20, 32}
		hover := inside(row)
		if i == v.scene {
			m.rrect(row, 7, m.rgb(PICKED))
		} else if hover {
			m.rrect(row, 7, m.rgb(HOVER))
		}
		m.text(22, y + 21, fit(sc.title, 14, SIDEBAR - 44, .Medium), 14, m.rgb(TEXT), .Sans, .Medium)
		if hover do v.pointer = .POINTER
		if take_click(row) do open_scene(i, true)
		y += 34
	}

	m.text(20, v.h - 16, "? keys", 12, m.rgb(FAINT))
}

knobs :: proc() {
	if !v.knobs_open do return
	x0 := v.w - KNOBS
	bottom := v.h - BAR
	m.set_view(0, 0, 1, v.dpr, v.w, v.h)
	m.rrect({x0, 0, KNOBS, bottom}, 0, m.rgb(SIDE))
	m.rrect({x0, 0, 1, bottom}, 0, m.rgb(LINE))
	m.text(x0 + 20, 34, "Tuning", 12, m.rgb(MUTED), .Sans, .Semibold)
	m.text(x0 + 20 + m.measure("Tuning", 12, .Sans, .Semibold) + 8, 34, fit(scene().title, 12, KNOBS - 110), 12, m.rgb(FAINT))
	hint := "K hides"
	m.text(v.w - 18 - m.measure(hint, 12), 34, hint, 12, m.rgb(FAINT))

	d := doc()
	list := m.Rect{x0, 50, KNOBS, bottom - 50 - 62}
	if inside(list) && v.wheel != 0 do v.scroll -= v.wheel * 24
	max_scroll := max(f32(len(d.tunes.order)) * ROW - list.h, 0)
	if v.knob >= 0 {
		ky := f32(v.knob) * ROW
		if ky - v.scroll < 0 do v.scroll = ky
		if ky + ROW - v.scroll > list.h do v.scroll = ky + ROW - list.h
	}
	v.scroll = clamp(v.scroll, 0, max_scroll)

	m.push_clip(list)
	for k, i in d.tunes.order {
		y := list.y + f32(i) * ROW - v.scroll
		if y + ROW < list.y || y > list.y + list.h do continue
		row := m.Rect{x0 + 8, y, KNOBS - 16, ROW - 2}
		value, _ := m.tune_value(&d.tunes, k.name)
		changed := abs(value - k.default) > 1e-4
		hover := inside(row) && inside(list)
		dragging := v.drag == .Knob && v.drag_index == i
		if i == v.knob {
			m.rrect(row, 7, m.rgb(ACCENT, 0.18))
			m.stroke(row, 7, 1, m.rgb(ACCENT, 0.7))
		} else if hover || dragging {
			m.rrect(row, 7, m.rgb(HOVER))
		}
		if changed do m.circle(x0 + 18, y + ROW / 2 - 1, 3, m.rgb(ACCENT))
		m.text(x0 + 28, y + 19, k.name, 13, m.rgb(changed ? TEXT : 0xb9bec8))
		num := m.number(value)
		nw := m.measure(num, 13, .Sans, .Medium)
		vx := x0 + KNOBS - 22 - nw
		if changed {
			reset := m.Rect{x0 + KNOBS - 40, y + 4, 22, 20}
			vx -= 24
			over := inside(reset) && inside(list)
			m.text_mid(reset.x + 11, reset.y + 15, "↺", 13, m.rgb(over ? TEXT : MUTED))
			if over {
				v.pointer = .POINTER
				if take_click(reset) do knob_commit(v.scene, k.name, value, k.default)
			}
		}
		m.text(vx, y + 19, num, 13, m.rgb(changed ? TEXT : MUTED), .Sans, .Medium)
		if hover do v.pointer = .EW_RESIZE
		if hover && take_click(row) {
			v.drag, v.drag_index, v.drag_from, v.drag_value, v.drag_moved = .Knob, i, v.mouse, value, false
		}
	}
	m.pop_clip()

	if v.drag == .Knob && v.held && v.drag_index < len(d.tunes.order) {
		k := d.tunes.order[v.drag_index]
		dx := v.mouse.x - v.drag_from.x
		if abs(dx) > 3 do v.drag_moved = true
		if v.drag_moved {
			fine: f32 = abs(k.default) >= 10 ? 0.25 : 0.005
			m.tune_set(&d.tunes, k.name, snap(k, v.drag_value + dx * fine))
		}
	}

	y := bottom - 52
	m.rrect({x0, y, KNOBS, 1}, 0, m.rgb(LINE))
	lines := [2]string{"Drag a value, or click it and use ← →", "⇧ steps ×10 · ⌫ resets · ⌘Z undoes"}
	if v.knob < 0 do lines[1] = "↺ resets · ⌘Z undoes · saved to tune.txt"
	m.text(x0 + 20, y + 22, lines[0], 12, m.rgb(FAINT))
	m.text(x0 + 20, y + 40, lines[1], 12, m.rgb(FAINT))
}

timeline :: proc() {
	x0, y0 := f32(SIDEBAR), v.h - BAR
	m.set_view(0, 0, 1, v.dpr, v.w, v.h)
	m.rrect({x0, y0, v.w - x0, BAR}, 0, m.rgb(SIDE))
	m.rrect({x0, y0, v.w - x0, 1}, 0, m.rgb(LINE))

	end := total()
	t := min(v.t, end)
	title := v.compare ? fmt.tprintf("%s · all variants", scene().group) : scene().title
	tw := m.text(x0 + 20, y0 + 28, title, 13, m.rgb(TEXT), .Sans, .Semibold)
	m.text(x0 + 32 + tw, y0 + 28, fmt.tprintf("%.2f / %.2fs", t, end), 13, m.rgb(MUTED), .Sans, .Medium)
	speed := v.speed == 1 ? "1×" : v.speed == 0.5 ? "½×" : v.speed == 0.25 ? "¼×" : fmt.tprintf("%.2f×", v.speed)
	info := fmt.tprintf("%s   %s   loop %s", v.playing ? "playing" : "paused", speed, v.looping ? "on" : "off")
	m.text(v.w - 20 - m.measure(info, 12), y0 + 28, info, 12, m.rgb(MUTED))

	track := m.Rect{x0 + 20, y0 + 56, v.w - x0 - 40, 4}
	k := end > 0 ? t / end : 0
	m.rrect(track, 2, m.rgb(LINE))
	if v.compare {
		for i in group() {
			d := duration(i)
			if d < end do m.rrect({track.x + track.w * d / end - 1, track.y - 3, 2, 10}, 1, m.rgb(FAINT))
		}
	}
	m.rrect({track.x, track.y, track.w * k, track.h}, 2, m.rgb(ACCENT))
	m.circle(track.x + track.w * k, track.y + 2, 7, m.rgb(0xffffff))

	hit := m.Rect{track.x - 8, track.y - 6, track.w + 16, 24}
	if take_click(hit) do v.drag = .Scrub
	if v.drag == .Scrub && v.held {
		v.t = clamp((v.mouse.x - track.x) / track.w, 0, 1) * end
		v.playing = false
	}
}

help :: proc() {
	KEYS :: [?][2]string {
		{"Space", "play / pause"},
		{"R", "restart"},
		{"← →", "step a frame, ⇧ half a second"},
		{"↑ ↓", "previous / next variant"},
		{"C", "compare all variants side by side"},
		{"1 2 3", "speed 1× ½× ¼×"},
		{"L", "loop"},
		{"⌫", "reset the picked knob"},
		{"K", "show / hide tuning"},
		{"⌘Z  ⇧⌘Z", "undo / redo tuning"},
		{"⌘R", "rebuild and reopen"},
		{"Esc", "leave compare"},
	}
	m.set_view(0, 0, 1, v.dpr, v.w, v.h)
	m.rrect({0, 0, v.w, v.h}, 0, m.rgb(0x000000, 0.45))
	h := f32(len(KEYS)) * 24 + 64
	b := m.Rect{v.w / 2 - 230, v.h / 2 - h / 2, 460, h}
	m.shadow(b, 14, {0, 16}, 50, m.rgb(0x000000, 0.6))
	m.rrect(b, 14, m.rgb(0x1f2125))
	m.stroke(b, 14, 1, m.rgb(LINE))
	m.text(b.x + 24, b.y + 36, "Keys", 14, m.rgb(TEXT), .Sans, .Semibold)
	y := b.y + 64
	for k in KEYS {
		m.text(b.x + 24, y, k[0], 13, m.rgb(TEXT), .Sans, .Medium)
		m.text(b.x + 130, y, k[1], 13, m.rgb(MUTED))
		y += 24
	}
	if v.clicked {
		v.clicked = false
		v.help = false
	}
}

LABEL :: 28

Shot :: struct {
	px:   []u8,
	w, h: int,
}

pick_scenes :: proc(name: string) -> []int {
	picked := make([dynamic]int)
	for s, i in m.scenes do if name == "all" || s.name == name || strings.to_lower(s.group, context.temp_allocator) == strings.to_lower(name, context.temp_allocator) do append(&picked, i)
	if len(picked) == 0 {
		fmt.eprintfln("motion: no scene or group %q. Scenes:", name)
		for s in m.scenes do fmt.eprintfln("  %s (%s)", s.name, s.group)
	}
	return picked[:]
}

render_main :: proc(args: []string) -> int {
	if len(args) == 0 {
		fmt.eprintln(USAGE)
		return 2
	}
	picked := pick_scenes(args[0])
	if len(picked) == 0 do return 2
	every, at, from, to, scale: f32 = 0.25, -1, 0, -1, 1
	for i := 1; i < len(args); i += 1 {
		if i + 1 >= len(args) {
			fmt.eprintln(USAGE)
			return 2
		}
		value, ok := strconv.parse_f32(args[i + 1])
		if !ok {
			fmt.eprintln(USAGE)
			return 2
		}
		switch args[i] {
		case "-every":
			every = max(value, 0.02)
		case "-at":
			at = value
		case "-from":
			from = max(value, 0)
		case "-to":
			to = value
		case "-scale":
			scale = clamp(value, 0.25, 4)
		case:
			fmt.eprintln(USAGE)
			return 2
		}
		i += 1
	}

	gpu_init(64, 64, true, scale)
	for idx in picked {
		load(idx)
		s := &m.scenes[idx]
		end := duration(idx)

		dir, _ := filepath.clean(fmt.tprintf("%s/%s", OUT, s.name), context.allocator)
		_ = os.remove_all(dir)
		if err := os.make_directory_all(dir); err != nil {
			fmt.eprintfln("motion: can't make %s: %v", dir, err)
			return 1
		}

		times := make([dynamic]f32)
		if at >= 0 {
			append(&times, min(at, end))
		} else {
			last := to >= 0 ? min(to, end) : end
			for t := from; t < last + 1e-3; t += every do append(&times, min(t, last))
		}

		shots := make([dynamic]Shot)
		for t in times {
			shot := shoot(idx, t, scale)
			save_png(fmt.tprintf("%s/%06.3f.png", dir, t), shot)
			append(&shots, shot)
		}
		if len(shots) > 1 {
			path := fmt.tprintf("%s/sheet.png", dir)
			save_sheet(path, shots[:])
			fmt.println(path)
		} else if len(shots) == 1 {
			fmt.println(fmt.tprintf("%s/%06.3f.png", dir, times[0]))
		}
		fmt.printfln("%s: %d frames in %s", s.name, len(shots), dir)
		tune_write_missing(idx)
		for sh in shots do delete(sh.px)
		delete(shots)
		delete(times)
		delete(dir)
	}
	return 0
}

shoot :: proc(idx: int, t, scale: f32) -> Shot {
	s := &m.scenes[idx]
	r.st.css_w, r.st.css_h, r.st.dpr = s.w, s.h + LABEL, scale
	r.st.background = {17, 18, 20, 255}
	draw :: proc(idx: int, t, scale: f32) {
		s := &m.scenes[idx]
		use(idx)
		m.draw_scene(s, t, 0, 0, 1, scale)
		m.set_view(0, 0, 1, scale, s.w, s.h + LABEL)
		m.rrect({0, s.h, s.w, LABEL}, 0, m.rgb(WINDOW_BG))
		m.text(12, s.h + 19, fmt.tprintf("%s  %.2fs", s.name, t), 13, m.rgb(TEXT), .Sans, .Medium)
	}
	for i in 0 ..< 300 {
		r.host_poll()
		m.waiting = false
		r.render_begin(false)
		draw(idx, t, scale)
		more := r.render_end()
		busy :=
			more ||
			m.waiting ||
			r.pending_loads() > 0 ||
			len(r.host.font_requests) > 0 ||
			len(r.host.file_requests) > 0
		if i >= 1 && !busy do break
		time.sleep(2 * time.Millisecond)
	}
	r.host.capture = true
	r.render_begin(false)
	draw(idx, t, scale)
	r.render_end()
	r.host.capture = false
	shot := Shot{slice.clone(r.host.pixels), int(r.host.pixels_w), int(r.host.pixels_h)}
	for i := 3; i < len(shot.px); i += 4 do shot.px[i] = 255
	free_all(context.temp_allocator)
	return shot
}

save_png :: proc(path: string, s: Shot) {
	img := image.Image {
		width    = s.w,
		height   = s.h,
		channels = 4,
		depth    = 8,
	}
	resize(&img.pixels, len(s.px))
	copy(img.pixels[:], s.px)
	if err := png.save_to_file(path, &img); err != nil do fmt.eprintfln("motion: can't save %s: %v", path, err)
	delete(img.pixels)
}

save_sheet :: proc(path: string, shots: []Shot) {
	COLS :: 4
	GAP :: 8
	tw, th := shots[0].w / 2, shots[0].h / 2
	rows := (len(shots) + COLS - 1) / COLS
	w, h := COLS * tw + (COLS + 1) * GAP, rows * th + (rows + 1) * GAP
	sheet := Shot{make([]u8, w * h * 4), w, h}
	for i := 0; i < len(sheet.px); i += 4 do sheet.px[i], sheet.px[i + 1], sheet.px[i + 2], sheet.px[i + 3] = 40, 41, 46, 255
	for s, n in shots {
		ox, oy := GAP + (n % COLS) * (tw + GAP), GAP + (n / COLS) * (th + GAP)
		for y in 0 ..< th {
			for x in 0 ..< tw {
				for c in 0 ..< 4 {
					sum := 0
					for dy in 0 ..< 2 do for dx in 0 ..< 2 do sum += int(s.px[((y * 2 + dy) * s.w + x * 2 + dx) * 4 + c])
					sheet.px[((oy + y) * w + ox + x) * 4 + c] = u8(sum / 4)
				}
			}
		}
	}
	save_png(path, sheet)
	delete(sheet.px)
}
