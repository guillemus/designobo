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
  motion render NAME [-every S] [-at S] [-scale N]
                                                write frames and a contact sheet to build/animations/NAME;
                                                NAME is a scene, a group (all its variants) or "all"
  motion notes NAME [-scale N]                  list open notes and write each one's frame, with its
                                                drawing, to build/animations/NAME-notes`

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
NOTE :: 0xf2b84b
DONE :: 0x45c27a
INK :: 0xff3b5c
INK_EDGE :: 0xffffff
INK_WIDTH :: 3.5
INK_EDGE_WIDTH :: 6.5
INK_MIN_SIZE :: 3
INK_TOLERANCE :: 0.8
INK_HIT :: 7
INK_HOT_WIDTH :: 9
INK_NOTE :: "Drawing"

Stroke :: [][2]f32

Note :: struct {
	id:    int,
	t:     f32,
	text:  string,
	done:  bool,
	reply: string,
	ink:   []Stroke,
}

Doc :: struct {
	tunes:      m.Tunes,
	tune_seen:  time.Time,
	notes:      [dynamic]Note,
	head:       string,
	notes_seen: time.Time,
}

Change :: struct {
	scene:         int,
	name:          string,
	before, after: f32,
	note:          int,
	ink_before:    []Stroke,
	ink_after:     []Stroke,
	created:       bool,
	t:             f32,
}

Drag :: enum {
	None,
	Scrub,
	Note,
	Knob,
	Ink,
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
	writing:    bool,
	editing:    int,
	ignore:     bool,
	draft:      [dynamic]u8,
	selected:   int,
	knob:       int,
	scroll:     f32,
	notes_top:  f32,
	note_ids:   int,
	live:       [dynamic][2]f32,
	frame_box:  m.Rect,
	frame_zoom: f32,
	stroke:     int,
	hot_stroke: int,
	ink_resume: bool,
	copied:     int,
	copied_at:  f64,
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
	if len(args) > 0 && args[0] == "notes" do os.exit(notes_main(args[1:]))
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
	v.selected, v.knob, v.editing, v.stroke, v.hot_stroke = -1, -1, -1, -1, -1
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
	v.docs[i].notes_seen = notes_read(i)
}

open_scene :: proc(i: int, keep_time := false) {
	if i == v.scene && keep_time do return
	v.scene = i
	v.selected, v.knob, v.scroll = -1, -1, 0
	if !keep_time {
		v.t = 0
		v.playing = true
	}
}

events :: proc() {
	v.clicked, v.released, v.ignore, v.wheel = false, false, false, 0
	e: sdl.Event
	for sdl.PollEvent(&e) {
		#partial switch e.type {
		case .QUIT, .WINDOW_CLOSE_REQUESTED:
			v.quit = true
		case .MOUSE_MOTION:
			v.mouse = {e.motion.x, e.motion.y}
			if v.drag == .Ink do ink_point()
		case .MOUSE_BUTTON_DOWN:
			if e.button.button == 1 {
				v.mouse = {e.button.x, e.button.y}
				v.clicked, v.held = true, true
			}
		case .MOUSE_BUTTON_UP:
			if e.button.button == 1 do v.held, v.released = false, true
		case .MOUSE_WHEEL:
			v.wheel += e.wheel.y
		case .TEXT_INPUT:
			if v.writing && !v.ignore do append(&v.draft, string(e.text.text))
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
	if v.drag == .Ink do return
	cmd := mod & sdl.KMOD_GUI != {}
	shift := mod & sdl.KMOD_SHIFT != {}
	alt := mod & sdl.KMOD_ALT != {}

	if v.writing {
		switch k {
		case sdl.K_RETURN, sdl.K_KP_ENTER:
			note_commit()
			writing(false)
		case sdl.K_ESCAPE:
			writing(false)
		case sdl.K_BACKSPACE:
			if cmd {
				clear(&v.draft)
			} else if alt {
				s := strings.trim_right_space(string(v.draft[:]))
				cut := strings.last_index_byte(s, ' ')
				resize(&v.draft, max(cut + 1, 0))
			} else {
				_, n := utf8.decode_last_rune(v.draft[:])
				resize(&v.draft, max(len(v.draft) - n, 0))
			}
		case sdl.K_V:
			if cmd {
				clip := sdl.GetClipboardText()
				if clip != nil {
					s, _ := strings.replace_all(string(cstring(clip)), "\n", " ", context.temp_allocator)
					append(&v.draft, s)
					sdl.free(clip)
				}
			}
		}
		return
	}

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

	if v.selected >= 0 && v.selected < len(doc().notes) {
		switch k {
		case sdl.K_RETURN, sdl.K_E:
			edit(v.selected)
			return
		case sdl.K_D:
			n := &doc().notes[v.selected]
			n.done = !n.done
			notes_write(v.scene)
			return
		case sdl.K_BACKSPACE, sdl.K_DELETE:
			ink := doc().notes[v.selected].ink
			if v.stroke >= 0 && v.stroke < len(ink) do ink_remove(v.selected, v.stroke)
			else if len(ink) > 0 do ink_clear(v.selected)
			else do note_delete(v.selected)
			return
		case sdl.K_ESCAPE:
			if v.stroke >= 0 do v.stroke = -1
			else do v.selected = -1
			return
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
	case sdl.K_LEFTBRACKET, sdl.K_RIGHTBRACKET:
		jump_note(k == sdl.K_LEFTBRACKET ? -1 : 1)
	case sdl.K_1:
		v.speed = 1
	case sdl.K_2:
		v.speed = 0.5
	case sdl.K_3:
		v.speed = 0.25
	case sdl.K_L:
		v.looping = !v.looping
	case sdl.K_N:
		v.editing = -1
		writing(true)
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

jump_note :: proc(dir: int) {
	notes := doc().notes[:]
	best := -1
	for n, i in notes {
		if n.done do continue
		ahead := dir > 0 ? n.t > v.t + 1e-3 : n.t < v.t - 1e-3
		if !ahead do continue
		if best < 0 || (dir > 0 ? n.t < notes[best].t : n.t > notes[best].t) do best = i
	}
	if best >= 0 do pick_note(best)
}

pick_note :: proc(i: int) {
	v.selected = i
	v.stroke = -1
	v.t = doc().notes[i].t
	v.playing = false
}

writing :: proc(on: bool) {
	v.writing = on
	clear(&v.draft)
	if on {
		v.playing = false
		v.t = min(v.t, total())
		v.ignore = true
		_ = sdl.StartTextInput(v.window)
	} else {
		v.editing = -1
		_ = sdl.StopTextInput(v.window)
	}
}

edit :: proc(i: int) {
	writing(true)
	v.editing = i
	append(&v.draft, doc().notes[i].text)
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
		if (v.drag == .Note || v.drag == .Ink) && i == v.scene do continue
		if mt, err := os.modification_time_by_path(scene_file(i, "notes.md")); err == nil && mt != d.notes_seen {
			d.notes_seen = notes_read(i)
			if i == v.scene do v.stroke = -1
			if i == v.scene && v.selected >= len(d.notes) do v.selected = -1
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

change_apply :: proc(c: Change, back: bool) -> bool {
	if c.note == 0 {
		tune_store(c.scene, c.name, back ? c.before : c.after)
		open_scene(c.scene, true)
		return true
	}
	for &n, j in v.docs[c.scene].notes {
		if n.id != c.note do continue
		open_scene(c.scene, true)
		if back && c.created && n.text == INK_NOTE {
			note_delete(j)
			return true
		}
		n.ink = back ? c.ink_before : c.ink_after
		v.selected = j
		notes_write(c.scene)
		pick_note(v.selected)
		return true
	}
	if back || !c.created do return false
	open_scene(c.scene, true)
	append(&doc().notes, Note{id = c.note, t = c.t, text = strings.clone(INK_NOTE), ink = c.ink_after})
	v.selected = len(doc().notes) - 1
	notes_write(c.scene)
	pick_note(v.selected)
	return true
}

undo :: proc() {
	for len(v.undo) > 0 {
		c := pop(&v.undo)
		if !change_apply(c, true) do continue
		append(&v.redo, c)
		return
	}
}

redo :: proc() {
	for len(v.redo) > 0 {
		c := pop(&v.redo)
		if !change_apply(c, false) do continue
		append(&v.undo, c)
		return
	}
}

note_id :: proc() -> int {
	v.note_ids += 1
	return v.note_ids
}

picked_note :: proc() -> ^Note {
	d := doc()
	if v.selected < 0 || v.selected >= len(d.notes) do return nil
	return &d.notes[v.selected]
}

ink_note :: proc() -> ^Note {
	n := picked_note()
	if n == nil do return nil
	end := duration(v.scene)
	return abs(min(v.t, end) - min(n.t, end)) < 0.006 ? n : nil
}

ink_set :: proc(i: int, ink: []Stroke, created := false) {
	n := &doc().notes[i]
	append(&v.undo, Change{scene = v.scene, note = n.id, ink_before = n.ink, ink_after = ink, created = created, t = n.t})
	clear(&v.redo)
	n.ink = ink
	v.stroke = -1
	notes_write(v.scene)
}

ink_clear :: proc(i: int) {
	ink_set(i, nil)
}

ink_remove :: proc(i, stroke: int) {
	old := doc().notes[i].ink
	ink := make([]Stroke, len(old) - 1)
	copy(ink, old[:stroke])
	copy(ink[stroke:], old[stroke + 1:])
	ink_set(i, ink)
}

ink_mouse :: proc() -> [2]f32 {
	s := scene()
	p := (v.mouse - [2]f32{v.frame_box.x, v.frame_box.y}) / v.frame_zoom
	return {clamp(p.x, 0, s.w), clamp(p.y, 0, s.h)}
}

ink_hit :: proc(ink: []Stroke, p: [2]f32) -> int {
	reach := INK_HIT / v.frame_zoom
	best, found := reach * reach, -1
	for stroke, i in ink {
		for j in 0 ..< max(len(stroke) - 1, 1) {
			if len(stroke) == 0 do break
			a, b := stroke[j], stroke[min(j + 1, len(stroke) - 1)]
			d, e := b - a, p - a
			span := d.x * d.x + d.y * d.y
			k := span > 0 ? clamp((e.x * d.x + e.y * d.y) / span, 0, 1) : 0
			gap := e - d * k
			dist := gap.x * gap.x + gap.y * gap.y
			if dist <= best do best, found = dist, i
		}
	}
	return found
}

ink_point :: proc() {
	p := ink_mouse()
	if len(v.live) > 0 {
		d := p - v.live[len(v.live) - 1]
		if d.x * d.x + d.y * d.y < 0.25 do return
	}
	append(&v.live, p)
}

ink_simplify :: proc(points: [][2]f32, keep: []bool) {
	if len(points) < 3 do return
	a, b := points[0], points[len(points) - 1]
	d := b - a
	length := math.sqrt(d.x * d.x + d.y * d.y)
	worst: f32 = -1
	at := 0
	for p, i in points[1:len(points) - 1] {
		e := p - a
		far := length > 0 ? abs(e.x * d.y - e.y * d.x) / length : math.sqrt(e.x * e.x + e.y * e.y)
		if far > worst do worst, at = far, i + 1
	}
	if worst <= INK_TOLERANCE do return
	keep[at] = true
	ink_simplify(points[:at + 1], keep[:at + 1])
	ink_simplify(points[at:], keep[at:])
}

ink_commit :: proc() {
	defer clear(&v.live)
	if len(v.live) == 0 do return
	note := picked_note()
	lo, hi := v.live[0], v.live[0]
	for p in v.live {
		lo, hi = {min(lo.x, p.x), min(lo.y, p.y)}, {max(hi.x, p.x), max(hi.y, p.y)}
	}
	if max(hi.x - lo.x, hi.y - lo.y) < INK_MIN_SIZE {
		v.stroke = note != nil ? ink_hit(note.ink, v.live[0]) : -1
		if v.stroke >= 0 do v.knob = -1
		else if v.ink_resume do v.playing = true
		return
	}

	keep := make([]bool, len(v.live), context.temp_allocator)
	keep[0], keep[len(keep) - 1] = true, true
	ink_simplify(v.live[:], keep)
	points := make([dynamic][2]f32)
	for p, i in v.live {
		if !keep[i] do continue
		q := [2]f32{math.round(p.x), math.round(p.y)}
		if len(points) == 0 || points[len(points) - 1] != q do append(&points, q)
	}
	created := note == nil
	if created {
		append(&doc().notes, Note{id = note_id(), t = v.t, text = strings.clone(INK_NOTE)})
		v.selected = len(doc().notes) - 1
		note = picked_note()
	}
	old := note.ink
	ink := make([]Stroke, len(old) + 1)
	copy(ink, old)
	ink[len(old)] = points[:]
	ink_set(v.selected, ink, created)
}

ink_parse :: proc(body: string) -> Stroke {
	points := make([dynamic][2]f32)
	for field in strings.fields(body, context.temp_allocator) {
		comma := strings.index_byte(field, ',')
		if comma < 0 do continue
		x, ok_x := strconv.parse_f32(field[:comma])
		y, ok_y := strconv.parse_f32(field[comma + 1:])
		if ok_x && ok_y do append(&points, [2]f32{x, y})
	}
	return points[:]
}

ink_draw :: proc(i: int, ink: []Stroke, live: [][2]f32, x, y, scale, dpr: f32, hot := -1, picked := -1) {
	s := &m.scenes[i]
	m.set_view(x, y, scale, dpr, s.w, s.h)
	for stroke, j in ink {
		if j == picked do m.pen_line(stroke, INK_HOT_WIDTH, m.rgb(ACCENT))
		else if j == hot do m.pen_line(stroke, INK_HOT_WIDTH, m.rgb(INK_EDGE))
		else do m.pen_line(stroke, INK_EDGE_WIDTH, m.rgb(INK_EDGE))
	}
	m.pen_line(live, INK_EDGE_WIDTH, m.rgb(INK_EDGE))
	for stroke in ink do m.pen_line(stroke, INK_WIDTH, m.rgb(INK))
	m.pen_line(live, INK_WIDTH, m.rgb(INK))
}

ink_stage :: proc(box: m.Rect, scale: f32) {
	v.frame_box, v.frame_zoom = box, scale
	if v.help || v.writing do return
	if inside(box) && (v.drag == .None || v.drag == .Ink) {
		v.pointer = .CROSSHAIR
		if n := ink_note(); n != nil && v.drag == .None {
			v.hot_stroke = ink_hit(n.ink, ink_mouse())
			if v.hot_stroke >= 0 do v.pointer = .POINTER
		}
	}
	if !take_click(box) do return
	v.ink_resume = v.playing
	v.playing = false
	if ink_note() == nil {
		end := duration(v.scene)
		t := min(v.t, end)
		v.selected, v.stroke = -1, -1
		for n, j in doc().notes {
			if abs(min(n.t, end) - t) < 0.006 {
				pick_note(j)
				break
			}
		}
		if v.selected < 0 do v.t = math.round(t * 100) / 100
	}
	v.drag = .Ink
	clear(&v.live)
	ink_point()
}

ink_hint :: proc(box: m.Rect) {
	if v.writing do return
	label := "Drag on the frame to draw"
	if n := ink_note(); n != nil && len(n.ink) > 0 {
		label = "Drag to draw more · click a stroke to pick it · ⌘Z undoes"
		if v.stroke >= 0 && v.stroke < len(n.ink) do label = "⌫ deletes this stroke · Esc deselects it"
	}
	m.text_mid(box.x + box.w / 2, box.y + box.h + 22, label, 13, m.rgb(MUTED))
}

notes_header :: proc(i: int) -> string {
	return fmt.tprintf(
		"# Notes on %s %s\n\nEach line is a moment in the animation and what to change there. [x] marks a\nnote as done; an indented line under a note is the reply to it. A line starting\nwith ✎ is a stroke drawn on that frame, as x,y points in scene pixels.\n\n",
		m.scenes[i].group,
		m.scenes[i].title,
	)
}

notes_read :: proc(i: int) -> time.Time {
	d := &v.docs[i]
	for n in d.notes {
		delete(n.text)
		delete(n.reply)
	}
	clear(&d.notes)
	delete(d.head)
	d.head = ""
	path := scene_file(i, "notes.md")
	data, err := os.read_entire_file(path, context.temp_allocator)
	if err == nil {
		rest := string(data)
		head_end := -1
		offset := 0
		for line in strings.split_lines_iterator(&rest) {
			start := offset
			offset += len(line) + 1
			l := strings.trim_space(line)
			if strings.has_prefix(line, "- ") {
				if head_end < 0 do head_end = start
				body := l[2:]
				done := false
				if strings.has_prefix(body, "[ ] ") {
					body = body[4:]
				} else if strings.has_prefix(body, "[x] ") || strings.has_prefix(body, "[X] ") {
					body, done = body[4:], true
				}
				colon := strings.index(body, "s:")
				if colon < 0 do continue
				t, ok := strconv.parse_f32(strings.trim_space(body[:colon]))
				if !ok do continue
				append(&d.notes, Note{id = note_id(), t = t, text = strings.clone(strings.trim_space(body[colon + 2:])), done = done})
			} else if head_end >= 0 && len(d.notes) > 0 && strings.has_prefix(l, "✎") && (line[0] == ' ' || line[0] == '\t') {
				n := &d.notes[len(d.notes) - 1]
				ink := make([]Stroke, len(n.ink) + 1)
				copy(ink, n.ink)
				ink[len(n.ink)] = ink_parse(strings.trim_prefix(l, "✎"))
				n.ink = ink
			} else if head_end >= 0 && l != "" && len(d.notes) > 0 && (line[0] == ' ' || line[0] == '\t') {
				reply := strings.trim_space(strings.trim_prefix(strings.trim_prefix(l, "↳"), ">"))
				n := &d.notes[len(d.notes) - 1]
				old := n.reply
				n.reply = old == "" ? strings.clone(reply) : strings.concatenate({old, " ", reply})
				delete(old)
			}
		}
		d.head = strings.clone(head_end < 0 ? string(data) : string(data)[:head_end])
	}
	mt, _ := os.modification_time_by_path(path)
	return mt
}

notes_write :: proc(i: int) {
	d := &v.docs[i]
	keep: rawptr
	if i == v.scene && v.selected >= 0 && v.selected < len(d.notes) do keep = raw_data(d.notes[v.selected].text)
	slice.stable_sort_by(d.notes[:], proc(a, b: Note) -> bool {return a.t < b.t})
	if keep != nil {
		for n, j in d.notes do if raw_data(n.text) == keep do v.selected = j
	}
	b := strings.builder_make(context.temp_allocator)
	head := d.head == "" ? notes_header(i) : d.head
	strings.write_string(&b, head)
	if !strings.has_suffix(head, "\n") do strings.write_byte(&b, '\n')
	for n in d.notes {
		fmt.sbprintf(&b, "- [%s] %.2fs: %s\n", n.done ? "x" : " ", n.t, n.text)
		if n.reply != "" do fmt.sbprintf(&b, "  ↳ %s\n", n.reply)
		for stroke in n.ink {
			strings.write_string(&b, "  ✎")
			for p in stroke do fmt.sbprintf(&b, " %.0f,%.0f", p.x, p.y)
			strings.write_byte(&b, '\n')
		}
	}
	_ = os.make_directory_all(fmt.tprintf("%s/%s", ANIMATIONS, m.scenes[i].name))
	_ = os.write_entire_file(scene_file(i, "notes.md"), strings.to_string(b))
	d.notes_seen, _ = os.modification_time_by_path(scene_file(i, "notes.md"))
}

open_notes :: proc() -> int {
	count := 0
	for d in v.docs do for n in d.notes do if !n.done do count += 1
	return count
}

feedback_text :: proc() -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(
		&b,
		`Apply my animation feedback from the motion viewer.

For each scene below, run ` + "`mise run motion notes <scene>`" + ` and open every PNG it prints. Each one is the frame the note is about, with anything I drew on it in red. The drawing often says more than the text.

Then, for each note:
1. Change the scene code. Timing changes go in tune.txt.
2. Check the result with ` + "`mise run motion render <scene> -at <seconds>`" + ` and look at the frame.
3. In notes.md, mark the note [x] and add an indented "↳" line saying what changed. Leave the ✎ lines as they are.

When you finish, tell me what changed and remind me to press ⌘R in the viewer.
`,
	)
	for sc, i in m.scenes {
		open := 0
		for n in v.docs[i].notes do if !n.done do open += 1
		if open == 0 do continue
		code, _ := strings.replace_all(sc.name, "-", "_", context.temp_allocator)
		fmt.sbprintf(&b, "\n## %s (%s %s)\n", sc.name, sc.group, sc.title)
		fmt.sbprintf(&b, "Code: src/motion/%s.odin\n", code)
		fmt.sbprintf(&b, "Tuning: animations/%s/tune.txt\n", sc.name)
		fmt.sbprintf(&b, "Notes: animations/%s/notes.md\n\n", sc.name)
		for n in v.docs[i].notes {
			if n.done do continue
			fmt.sbprintf(&b, "- %.2fs: %s", n.t, n.text)
			if len(n.ink) > 0 do strings.write_string(&b, " (has a drawing)")
			strings.write_byte(&b, '\n')
		}
	}
	return strings.to_string(b)
}

feedback_copy :: proc() {
	text := strings.clone_to_cstring(feedback_text(), context.temp_allocator)
	if !sdl.SetClipboardText(text) do return
	v.copied = open_notes()
	v.copied_at = f64(sdl.GetTicks()) / 1000
}

note_commit :: proc() {
	body, _ := strings.replace_all(strings.trim_space(string(v.draft[:])), "\n", " ", context.temp_allocator)
	d := doc()
	if v.editing >= 0 && v.editing < len(d.notes) {
		if body == "" {
			note_delete(v.editing)
			return
		}
		n := &d.notes[v.editing]
		delete(n.text)
		n.text = strings.clone(body)
		v.selected = v.editing
	v.stroke = -1
	} else {
		if body == "" do return
		append(&d.notes, Note{id = note_id(), t = min(v.t, total()), text = strings.clone(body)})
		v.selected = len(d.notes) - 1
		v.stroke = -1
	}
	notes_write(v.scene)
}

note_delete :: proc(i: int) {
	d := doc()
	delete(d.notes[i].text)
	delete(d.notes[i].reply)
	ordered_remove(&d.notes, i)
	v.selected = -1
	notes_write(v.scene)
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

wrap :: proc(s: string, size: f32, max_w: f32) -> []string {
	lines := make([dynamic]string, context.temp_allocator)
	start, last_space := 0, -1
	for i := 0; i <= len(s); i += 1 {
		if i < len(s) && s[i] != ' ' do continue
		if m.measure(s[start:i], size) > max_w && last_space > start {
			append(&lines, s[start:last_space])
			start = last_space + 1
		}
		last_space = i
	}
	if start < len(s) do append(&lines, s[start:])
	return lines[:]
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
	if v.writing && v.clicked {
		if inside(note_field_box()) {
			v.clicked = false
		} else {
			if strings.trim_space(string(v.draft[:])) != "" do note_commit()
			writing(false)
		}
	}
	timeline()
	knobs()
	sidebar()
	stage()
	note_field()
	if v.help do help()
	r.render_end()

	if v.released {
		if v.drag == .Note && v.drag_moved do notes_write(v.scene)
		if v.drag == .Ink do ink_commit()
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
	v.hot_stroke = -1
	area := stage_area()
	if !v.compare {
		s := scene()
		scale := min((area.w - 64) / s.w, (area.h - 64) / s.h)
		x := area.x + (area.w - s.w * scale) / 2
		y := area.y + (area.h - s.h * scale) / 2
		ink_stage({x, y, s.w * scale, s.h * scale}, scale)
		draw_tile(v.scene, x, y, scale, duration(v.scene))
		ink_hint({x, y, s.w * scale, s.h * scale})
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
		open := 0
		for note in v.docs[i].notes do if !note.done do open += 1
		if open > 0 {
			label := fmt.tprintf("%d open", open)
			m.text(x + box.w - m.measure(label, 12), y - 10, label, 12, m.rgb(NOTE))
		}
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
	if i == v.scene {
		ink: []Stroke
		live: [][2]f32
		if n := ink_note(); n != nil do ink = n.ink
		if v.drag == .Ink do live = v.live[:]
		if len(ink) > 0 || len(live) > 0 do ink_draw(i, ink, live, x, y, scale, v.dpr, v.hot_stroke, v.stroke)
	}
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
		m.text(22, y + 21, fit(sc.title, 14, SIDEBAR - 90, .Medium), 14, m.rgb(TEXT), .Sans, .Medium)
		open := 0
		for n in v.docs[i].notes do if !n.done do open += 1
		if open > 0 {
			label := fmt.tprintf("%d", open)
			lw := m.measure(label, 11, .Sans, .Semibold)
			m.rrect({SIDEBAR - 22 - lw - 10, y + 8, lw + 10, 16}, 8, m.rgb(NOTE, 0.2))
			m.text(SIDEBAR - 22 - lw - 5, y + 20, label, 11, m.rgb(NOTE), .Sans, .Semibold)
		}
		if hover do v.pointer = .POINTER
		if take_click(row) do open_scene(i, true)
		y += 34
	}

	y += 18
	m.rrect({0, y, SIDEBAR, 1}, 0, m.rgb(LINE))
	y += 26
	d := doc()
	m.text(20, y, "Notes", 12, m.rgb(MUTED), .Sans, .Semibold)
	add_x := SIDEBAR - 14 - m.measure("+ Add", 12, .Sans, .Medium) - 18
	_, hit := chip(add_x, y - 16, "+ Add", NOTE)
	if hit {
		v.editing = -1
		writing(true)
	}
	if open_notes() > 0 {
		recent := f64(sdl.GetTicks()) / 1000 - v.copied_at < 2 && v.copied > 0
		label := recent ? fmt.tprintf("Copied %d", v.copied) : "Copy for Claude"
		_, copy_hit := chip(add_x - 6 - m.measure(label, 12, .Sans, .Medium) - 18, y - 16, label, recent ? DONE : ACCENT)
		if copy_hit do feedback_copy()
	}
	y += 14
	v.notes_top = y
	bottom := v.h - 40

	m.push_clip({0, y, SIDEBAR, bottom - y})
	if len(d.notes) == 0 {
		m.text(22, y + 22, "Press N, or + Add, to leave a", 13, m.rgb(FAINT))
		m.text(22, y + 40, "note at the current moment.", 13, m.rgb(FAINT))
	}
	order := make([dynamic]int, context.temp_allocator)
	for n, i in d.notes do if !n.done do append(&order, i)
	done_from := len(order)
	for n, i in d.notes do if n.done do append(&order, i)
	for i, pos in order {
		if pos == done_from {
			y += 12
			m.text(20, y + 14, fmt.tprintf("Done (%d)", len(order) - done_from), 12, m.rgb(FAINT), .Sans, .Semibold)
			y += 22
		}
		y = note_row(i, y)
		if y > bottom do break
	}
	m.pop_clip()

	m.text(20, v.h - 16, "? keys", 12, m.rgb(FAINT))
}

note_row :: proc(i: int, top: f32) -> f32 {
	n := doc().notes[i]
	picked := i == v.selected
	tint: u32 = n.done ? DONE : NOTE
	ink := m.rgb(n.done ? MUTED : TEXT)
	text_x: f32 = 76
	text_w := f32(SIDEBAR) - text_x - 18

	lines := picked ? wrap(n.text, 13, text_w) : nil
	reply := picked && n.reply != "" ? wrap(n.reply, 12, text_w - 14) : nil
	has_ink := len(n.ink) > 0
	ink_h: f32 = has_ink ? 28 : 0
	h: f32 = picked ? 14 + f32(len(lines)) * 18 + f32(len(reply)) * 17 + (len(reply) > 0 ? 6 : 0) + ink_h + 34 : ROW
	row := m.Rect{10, top, SIDEBAR - 20, h}
	hover := inside(row) && inside({0, v.notes_top, SIDEBAR, v.h - 40 - v.notes_top})
	if picked do m.rrect(row, 8, m.rgb(PICKED))
	else if hover do m.rrect(row, 8, m.rgb(HOVER))

	stamp := fmt.tprintf("%.2fs", n.t)
	m.text(22, top + 20, stamp, 12, m.rgb(tint), .Sans, .Medium)
	if n.done do m.text(22 + m.measure(stamp, 12, .Sans, .Medium) + 4, top + 20, "✓", 11, m.rgb(DONE), .Sans, .Semibold)
	if has_ink do m.circle(text_x - 7, top + 15.5, 2.5, m.rgb(INK))

	if !picked {
		m.text(text_x, top + 20, fit(n.text, 13, text_w), 13, ink)
		if hover do v.pointer = .POINTER
		if hover && take_click(row) do pick_note(i)
		return top + ROW
	}

	y := top + 20
	for l in lines {
		m.text(text_x, y, l, 13, ink)
		y += 18
	}
	if len(reply) > 0 {
		y += 4
		m.text(text_x, y, "↳", 12, m.rgb(DONE))
		for l in reply {
			m.text(text_x + 14, y, l, 12, m.rgb(MUTED))
			y += 17
		}
		y += 2
	}
	if has_ink {
		one := v.stroke >= 0 && v.stroke < len(n.ink)
		_, ink_chip := chip(text_x, y - 6, one ? "Delete stroke" : "Clear drawing", INK)
		if ink_chip {
			if one do ink_remove(i, v.stroke)
			else do ink_clear(i)
		}
		y += 28
	}
	x: f32 = text_x
	w, hit := chip(x, y - 6, "Edit", ACCENT)
	if hit do edit(i)
	x += w + 6
	w, hit = chip(x, y - 6, n.done ? "Reopen" : "Done", DONE)
	if hit {
		doc().notes[i].done = !n.done
		notes_write(v.scene)
	}
	x += w + 6
	_, hit = chip(x, y - 6, "Delete", 0xf39a8b)
	if hit {
		note_delete(i)
		return top + h
	}
	if inside(row) do v.clicked = false
	return top + h + 4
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

	notes := doc().notes[:]
	hovered := -1
	for n, i in notes {
		cx := track.x + track.w * clamp(n.t / end, 0, 1)
		if abs(v.mouse.x - cx) < 7 && abs(v.mouse.y - (track.y - 12)) < 9 && v.drag == .None do hovered = i
	}
	for n, i in notes {
		cx := track.x + track.w * clamp(n.t / end, 0, 1)
		cy := track.y - 12
		big := i == v.selected || i == hovered || (v.drag == .Note && v.drag_index == i)
		radius: f32 = big ? 5.5 : 4
		if n.done {
			m.stroke({cx - radius, cy - radius, radius * 2, radius * 2}, radius, 1.5, m.rgb(DONE, 0.8))
		} else {
			m.circle(cx, cy, radius, m.rgb(NOTE))
		}
		if i == v.selected do m.stroke({cx - 8, cy - 8, 16, 16}, 8, 1.5, m.rgb(n.done ? DONE : NOTE, 0.6))
	}
	m.circle(track.x + track.w * k, track.y + 2, 7, m.rgb(0xffffff))

	if hovered >= 0 && !v.writing {
		n := notes[hovered]
		cx := track.x + track.w * clamp(n.t / end, 0, 1)
		label := fit(n.text, 13, 320)
		w := m.measure(label, 13) + 24
		bx := clamp(cx - w / 2, x0 + 8, v.w - 8 - w)
		tip := m.Rect{bx, track.y - 52, w, 30}
		m.shadow(tip, 8, {0, 6}, 18, m.rgb(0x000000, 0.5))
		m.rrect(tip, 8, m.rgb(0x2a2c31))
		m.text(tip.x + 12, tip.y + 20, label, 13, m.rgb(TEXT))
		v.pointer = .POINTER
		if v.clicked {
			v.clicked = false
			v.drag, v.drag_index, v.drag_from, v.drag_value, v.drag_moved = .Note, hovered, v.mouse, n.t, false
		}
	}

	hit := m.Rect{track.x - 8, track.y - 6, track.w + 16, 24}
	if take_click(hit) do v.drag = .Scrub
	if v.drag == .Scrub && v.held {
		v.t = clamp((v.mouse.x - track.x) / track.w, 0, 1) * end
		v.playing = false
	}
	if v.drag == .Note && v.drag_index < len(notes) {
		if abs(v.mouse.x - v.drag_from.x) > 3 do v.drag_moved = true
		if v.drag_moved && v.held {
			n := &notes[v.drag_index]
			n.t = math.round(clamp((v.mouse.x - track.x) / track.w, 0, 1) * end * 100) / 100
			v.t = n.t
			v.playing = false
			v.selected = v.drag_index
			v.pointer = .EW_RESIZE
		}
		if v.released && !v.drag_moved do pick_note(v.drag_index)
	}
}

note_field_box :: proc() -> m.Rect {
	area := stage_area()
	return {area.x + 20, v.h - BAR - 62, area.w - 40, 46}
}

note_field :: proc() {
	if !v.writing do return
	end := total()
	t := min(v.t, end)
	field := note_field_box()
	m.shadow(field, 10, {0, 8}, 24, m.rgb(0x000000, 0.5))
	m.rrect(field, 10, m.rgb(0x222429))
	m.stroke(field, 10, 1, m.rgb(ACCENT))
	at := v.editing >= 0 ? doc().notes[v.editing].t : t
	label := fmt.tprintf("%s at %.2fs", v.editing >= 0 ? "Edit note" : "Note", at)
	lw := m.text(field.x + 14, field.y + 28, label, 13, m.rgb(NOTE), .Sans, .Medium)
	tx := field.x + 14 + lw + 12
	hint := "Enter or click away saves · Esc cancels"
	hw := m.measure(hint, 12)
	room := field.x + field.w - 28 - hw - tx
	draft := string(v.draft[:])
	for len(draft) > 0 && m.measure(draft, 14) > room {
		_, n := utf8.decode_rune_in_string(draft)
		draft = draft[n:]
	}
	dw := m.text(tx, field.y + 28, draft, 14, m.rgb(TEXT))
	m.rrect({tx + dw + 1, field.y + 13, 2, 20}, 1, m.rgb(ACCENT))
	m.text(field.x + field.w - 14 - hw, field.y + 28, hint, 12, m.rgb(MUTED))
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
		{"N", "note at this moment"},
		{"[ ]", "previous / next open note"},
		{"Return, E", "edit the picked note"},
		{"D", "mark the picked note done"},
		{"Drag frame", "draw here, making a note if there is none"},
		{"Click stroke", "pick it, then ⌫ deletes just that stroke"},
		{"⌫", "delete stroke, drawing or note; reset knob"},
		{"K", "show / hide tuning"},
		{"⌘Z  ⇧⌘Z", "undo / redo tuning and drawing"},
		{"⌘R", "rebuild and reopen"},
		{"Esc", "deselect, leave compare"},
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

notes_main :: proc(args: []string) -> int {
	if len(args) != 1 && !(len(args) == 3 && args[1] == "-scale") {
		fmt.eprintln(USAGE)
		return 2
	}
	scale: f32 = 1
	if len(args) == 3 {
		value, ok := strconv.parse_f32(args[2])
		if !ok {
			fmt.eprintln(USAGE)
			return 2
		}
		scale = clamp(value, 0.25, 4)
	}
	picked := pick_scenes(args[0])
	if len(picked) == 0 do return 2

	gpu_init(64, 64, true, scale)
	for idx in picked {
		load(idx)
		s := &m.scenes[idx]
		dir := strings.clone(fmt.tprintf("%s/%s-notes", OUT, s.name))
		_ = os.remove_all(dir)
		if err := os.make_directory_all(dir); err != nil {
			fmt.eprintfln("motion: can't make %s: %v", dir, err)
			return 1
		}
		for n, j in v.docs[idx].notes {
			if n.done do continue
			shot := shoot(idx, min(n.t, duration(idx)), scale, n.ink)
			path := fmt.tprintf("%s/%02d-%05.2fs.png", dir, j + 1, n.t)
			save_png(path, shot)
			delete(shot.px)
			fmt.printfln("%s %.2fs (%d strokes): %s", s.name, n.t, len(n.ink), n.text)
			fmt.printfln("  %s", path)
		}
		delete(dir)
	}
	return 0
}

render_main :: proc(args: []string) -> int {
	if len(args) == 0 {
		fmt.eprintln(USAGE)
		return 2
	}
	picked := pick_scenes(args[0])
	if len(picked) == 0 do return 2
	every, at, scale: f32 = 0.25, -1, 1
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
			for t: f32 = 0; t < end + 1e-3; t += every do append(&times, min(t, end))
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

shoot :: proc(idx: int, t, scale: f32, ink: []Stroke = nil) -> Shot {
	s := &m.scenes[idx]
	r.st.css_w, r.st.css_h, r.st.dpr = s.w, s.h + LABEL, scale
	r.st.background = {17, 18, 20, 255}
	draw :: proc(idx: int, t, scale: f32, ink: []Stroke) {
		s := &m.scenes[idx]
		use(idx)
		m.draw_scene(s, t, 0, 0, 1, scale)
		ink_draw(idx, ink, nil, 0, 0, 1, scale)
		m.set_view(0, 0, 1, scale, s.w, s.h + LABEL)
		m.rrect({0, s.h, s.w, LABEL}, 0, m.rgb(WINDOW_BG))
		m.text(12, s.h + 19, fmt.tprintf("%s  %.2fs", s.name, t), 13, m.rgb(TEXT), .Sans, .Medium)
	}
	for i in 0 ..< 300 {
		r.host_poll()
		m.waiting = false
		r.render_begin(false)
		draw(idx, t, scale, ink)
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
	draw(idx, t, scale, ink)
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
