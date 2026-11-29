package motion_viewer

import "app:motion"
import "app:render"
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
import sdl "libs:dui/libs/sdl3"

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

TOP :: 56
KNOBS :: 280
BAR :: 52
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
	tunes:     motion.Tunes,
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
	window:            ^sdl.Window,
	w, h, pixel_ratio: f32,
	scene:             int,
	t:                 f32,
	playing:           bool,
	looping:           bool,
	speed:             f32,
	compare:           bool,
	knobs_open:        bool,
	mouse:             [2]f32,
	clicked:           bool,
	released:          bool,
	held:              bool,
	wheel:             f32,
	drag:              Drag,
	drag_from:         [2]f32,
	drag_value:        f32,
	drag_index:        int,
	drag_moved:        bool,
	knob:              int,
	scroll:            f32,
	undo:              [dynamic]Change,
	redo:              [dynamic]Change,
	docs:              [len(motion.scenes)]Doc,
	pointer:           sdl.SystemCursor,
	cursors:           [sdl.SystemCursor]^sdl.Cursor,
	checked:           f64,
	quit:              bool,
	code:              int,
}

viewer: Viewer

COARSE_KNOB_MIN :: 10

main :: proc() {
	args := os.args[1:]
	if len(args) > 0 && args[0] == "render" {
		exit_code := render_main(args[1:])
		os.exit(exit_code)
	}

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

gpu_init :: proc(w, h: i32, hidden: bool, pixel_ratio: f32 = 0) -> ^sdl.Window {
	if !sdl.Init({.VIDEO}) {
		die("SDL_Init")
	}

	device := sdl.CreateGPUDevice({.MSL}, false, nil)
	if device == nil {
		die("SDL_CreateGPUDevice")
	}

	window: ^sdl.Window
	format := sdl.GPUTextureFormat.B8G8R8A8_UNORM
	if !hidden {
		window = sdl.CreateWindow("Motion", w, h, {.HIGH_PIXEL_DENSITY, .RESIZABLE})
		if window == nil {
			die("SDL_CreateWindow")
		}
		if !sdl.ClaimWindowForGPUDevice(device, window) {
			die("SDL_ClaimWindowForGPUDevice")
		}
		_ = sdl.SetGPUSwapchainParameters(device, window, .SDR, .VSYNC)
		format = sdl.GetGPUSwapchainTextureFormat(device, window)
	}
	bundled_fonts := FONTS
	render.host_init(device, format, bundled_fonts[:])
	render.host.font_resolve = render.families_resolve

	density := pixel_ratio
	if density <= 0 {
		density = window != nil ? max(sdl.GetWindowPixelDensity(window), 1) : 1
	}
	if !render.renderer_init(f32(w), f32(h), density) {
		fmt.eprintln("motion: the renderer failed to start")
		os.exit(1)
	}

	return window
}

scene :: proc() -> ^motion.Scene {
	return &motion.scenes[viewer.scene]
}

doc :: proc() -> ^Doc {
	return &viewer.docs[viewer.scene]
}

scene_file :: proc(scene_index: int, name: string) -> string {
	return fmt.tprintf("%s/%s/%s", ANIMATIONS, motion.scenes[scene_index].name, name)
}

use :: proc(scene_index: int) {
	motion.use_tunes(&viewer.docs[scene_index].tunes)
}

duration :: proc(scene_index: int) -> f32 {
	use(scene_index)
	return motion.tune("duration", motion.scenes[scene_index].duration)
}

group :: proc(allocator := context.temp_allocator) -> []int {
	current_group := scene().group
	members := make([dynamic]int, allocator)
	for other, i in motion.scenes {
		if other.group == current_group {
			append(&members, i)
		}
	}

	return members[:]
}

total :: proc() -> f32 {
	if !viewer.compare {
		return duration(viewer.scene)
	}

	longest: f32
	for scene_index in group() {
		longest = max(longest, duration(scene_index))
	}

	return longest
}

view_main :: proc() {
	WINDOW_W :: 1480
	WINDOW_H :: 900
	MIN_WINDOW_W :: 1100
	MIN_WINDOW_H :: 640
	MAX_STEP :: 0.1

	_ = sdl.SetHint(sdl.HINT_MOUSE_FOCUS_CLICKTHROUGH, "1")
	viewer.window = gpu_init(WINDOW_W, WINDOW_H, false)
	_ = sdl.SetWindowMinimumSize(viewer.window, MIN_WINDOW_W, MIN_WINDOW_H)
	_ = sdl.MaximizeWindow(viewer.window)
	for cursor in sdl.SystemCursor {
		viewer.cursors[cursor] = sdl.CreateSystemCursor(cursor)
	}

	viewer.speed = 1
	viewer.looping = true
	viewer.playing = true
	viewer.knobs_open = true
	viewer.knob = -1
	for _, i in motion.scenes {
		load(i)
	}
	state_load()

	last := time.tick_now()
	for !viewer.quit {
		now := time.tick_now()
		elapsed := f32(time.duration_seconds(time.tick_diff(last, now)))
		dt := min(elapsed, MAX_STEP)
		last = now

		events()
		step(dt)
		watch()
		frame()
		free_all(context.temp_allocator)
	}

	state_save()
	os.exit(viewer.code)
}

load :: proc(scene_index: int) {
	viewer.docs[scene_index].tune_seen = tune_read(scene_index)
}

open_scene :: proc(scene_index: int, keep_time := false) {
	if scene_index == viewer.scene && keep_time {
		return
	}

	viewer.scene = scene_index
	viewer.knob = -1
	viewer.scroll = 0
	if !keep_time {
		viewer.t = 0
		viewer.playing = true
	}
}

events :: proc() {
	viewer.clicked = false
	viewer.released = false
	viewer.wheel = 0

	event: sdl.Event
	for sdl.PollEvent(&event) {
		#partial switch event.type {
		case .QUIT, .WINDOW_CLOSE_REQUESTED:
			viewer.quit = true
		case .MOUSE_MOTION:
			viewer.mouse = {event.motion.x, event.motion.y}
		case .MOUSE_BUTTON_DOWN:
			if event.button.button == 1 {
				viewer.mouse = {event.button.x, event.button.y}
				viewer.clicked = true
				viewer.held = true
			}
		case .MOUSE_BUTTON_UP:
			if event.button.button == 1 {
				viewer.held = false
				viewer.released = true
			}
		case .MOUSE_WHEEL:
			viewer.wheel += event.wheel.y
		case .KEY_DOWN:
			key(event.key.key, event.key.mod)
		}
	}
}

take_click :: proc(area: motion.Rect) -> bool {
	if viewer.clicked && inside(area) {
		viewer.clicked = false
		return true
	}

	return false
}

key :: proc(keycode: sdl.Keycode, keymod: sdl.Keymod) {
	SHIFT_KNOB_STEPS :: 10

	cmd := keymod & sdl.KMOD_GUI != {}
	shift := keymod & sdl.KMOD_SHIFT != {}

	if cmd {
		switch keycode {
		case sdl.K_R:
			viewer.code = RESTART
			viewer.quit = true
		case sdl.K_Q, sdl.K_W:
			viewer.quit = true
		case sdl.K_Z:
			if shift {
				redo()
			} else {
				undo()
			}
		}
		return
	}

	if viewer.knob >= 0 {
		knob_list := &doc().tunes.order
		if viewer.knob >= len(knob_list) {
			viewer.knob = -1
		} else {
			selected := knob_list[viewer.knob]
			switch keycode {
			case sdl.K_LEFT, sdl.K_RIGHT:
				direction: f32 = 1
				if keycode == sdl.K_LEFT {
					direction = -1
				}
				steps: f32 = 1
				if shift {
					steps = SHIFT_KNOB_STEPS
				}

				value, _ := motion.tune_value(&doc().tunes, selected.name)
				nudged := value + direction * knob_step(selected) * steps
				knob_commit(viewer.scene, selected.name, value, snap(selected, nudged))
				return
			case sdl.K_UP:
				viewer.knob = max(viewer.knob - 1, 0)
				return
			case sdl.K_DOWN:
				viewer.knob = min(viewer.knob + 1, len(knob_list) - 1)
				return
			case sdl.K_BACKSPACE, sdl.K_DELETE:
				value, _ := motion.tune_value(&doc().tunes, selected.name)
				knob_commit(viewer.scene, selected.name, value, selected.default)
				return
			case sdl.K_ESCAPE:
				viewer.knob = -1
				return
			}
		}
	}

	frame_step: f32 = 1.0 / 60
	if shift {
		frame_step = 0.5
	}

	switch keycode {
	case sdl.K_SPACE:
		if !viewer.playing && viewer.t >= total() {
			viewer.t = 0
		}
		viewer.playing = !viewer.playing
	case sdl.K_R:
		viewer.t = 0
		viewer.playing = true
	case sdl.K_LEFT:
		viewer.playing = false
		viewer.t = max(min(viewer.t, total()) - frame_step, 0)
	case sdl.K_RIGHT:
		viewer.playing = false
		viewer.t = min(viewer.t + frame_step, total())
	case sdl.K_UP:
		scene_count := len(motion.scenes)
		previous_scene := (viewer.scene + scene_count - 1) % scene_count
		open_scene(previous_scene, viewer.compare)
	case sdl.K_DOWN:
		next_scene := (viewer.scene + 1) % len(motion.scenes)
		open_scene(next_scene, viewer.compare)
	case sdl.K_1:
		viewer.speed = 1
	case sdl.K_2:
		viewer.speed = 0.5
	case sdl.K_3:
		viewer.speed = 0.25
	case sdl.K_L:
		viewer.looping = !viewer.looping
	case sdl.K_C:
		viewer.compare = !viewer.compare
	case sdl.K_K:
		viewer.knobs_open = !viewer.knobs_open
		if !viewer.knobs_open {
			viewer.knob = -1
		}
	case sdl.K_ESCAPE:
		viewer.compare = false
	}
}

step :: proc(dt: f32) {
	if !viewer.playing || viewer.drag == .Scrub {
		return
	}

	end := total()
	viewer.t += dt * viewer.speed
	if viewer.t < end {
		return
	}

	if !viewer.looping {
		viewer.t = end
		viewer.playing = false
	} else if viewer.t >= end + HOLD {
		viewer.t = 0
	}
}

watch :: proc() {
	CHECK_INTERVAL :: 0.25

	now := f64(sdl.GetTicks()) / 1000
	if now - viewer.checked < CHECK_INTERVAL {
		return
	}

	viewer.checked = now
	for _, i in motion.scenes {
		scene_doc := &viewer.docs[i]
		modified, err := os.modification_time_by_path(scene_file(i, "tune.txt"))
		if err == nil && modified != scene_doc.tune_seen {
			scene_doc.tune_seen = tune_read(i)
		}
	}
}

tune_read :: proc(scene_index: int) -> time.Time {
	path := scene_file(scene_index, "tune.txt")
	data, err := os.read_entire_file(path, context.temp_allocator)

	text := ""
	if err == nil {
		text = string(data)
	}
	motion.tune_parse(&viewer.docs[scene_index].tunes, text)

	modified, _ := os.modification_time_by_path(path)
	return modified
}

tune_header :: proc(scene_index: int) -> string {
	return fmt.tprintf(
		"# %s %s: times in seconds; \".after\" counts from the beat before.\n# Save and the viewer replays with the new values.\n\n",
		motion.scenes[scene_index].group,
		motion.scenes[scene_index].title,
	)
}

tune_write_missing :: proc(scene_index: int) {
	missing := motion.tune_missing(&viewer.docs[scene_index].tunes)
	if missing == "" {
		return
	}

	path := scene_file(scene_index, "tune.txt")
	old, err := os.read_entire_file(path, context.temp_allocator)

	head: string
	if err == nil {
		head = string(old)
	} else {
		head = tune_header(scene_index)
	}
	if head != "" && !strings.has_suffix(head, "\n") {
		head = fmt.tprintf("%s\n", head)
	}

	text := fmt.tprintf("%s%s", head, missing)
	tune_write(scene_index, text)
}

tune_write :: proc(scene_index: int, text: string) {
	scene_dir := fmt.tprintf("%s/%s", ANIMATIONS, motion.scenes[scene_index].name)
	_ = os.make_directory_all(scene_dir)

	write_err := os.write_entire_file(scene_file(scene_index, "tune.txt"), text)
	if write_err != nil {
		return
	}

	viewer.docs[scene_index].tune_seen = tune_read(scene_index)
}

tune_store :: proc(scene_index: int, name: string, value: f32) {
	motion.tune_set(&viewer.docs[scene_index].tunes, name, value)

	path := scene_file(scene_index, "tune.txt")
	old, err := os.read_entire_file(path, context.temp_allocator)
	builder := strings.builder_make(context.temp_allocator)
	found := false
	tuned_line := fmt.tprintf("%-20s = %s", name, motion.number(value))
	if err != nil {
		strings.write_string(&builder, tune_header(scene_index))
	}

	rest := ""
	if err == nil {
		rest = string(old)
	}
	for line in strings.split_lines_iterator(&rest) {
		trimmed := strings.trim_space(line)
		name_end := strings.index_any(trimmed, "= \t#")
		if !found && name_end > 0 && trimmed[:name_end] == name {
			strings.write_string(&builder, tuned_line)
			found = true
		} else {
			strings.write_string(&builder, line)
		}
		strings.write_byte(&builder, '\n')
	}

	if !found {
		fmt.sbprintln(&builder, tuned_line)
	}
	tune_write(scene_index, strings.to_string(builder))
}

knob_step :: proc(knob: motion.Knob) -> f32 {
	if abs(knob.default) >= COARSE_KNOB_MIN {
		return 1
	}

	return 0.05
}

snap :: proc(knob: motion.Knob, value: f32) -> f32 {
	unit: f32 = 0.01
	if abs(knob.default) >= COARSE_KNOB_MIN {
		unit = 0.5
	}

	snapped := math.round(value / unit) * unit
	if knob.default >= 0 && !strings.has_suffix(knob.name, "bounce") {
		snapped = max(snapped, 0)
	}

	return snapped
}

knob_commit :: proc(scene_index: int, name: string, before, after: f32) {
	if before == after {
		return
	}

	change := Change {
		scene  = scene_index,
		name   = name,
		before = before,
		after  = after,
	}
	append(&viewer.undo, change)
	clear(&viewer.redo)
	tune_store(scene_index, name, after)
}

change_apply :: proc(change: Change, back: bool) {
	value := change.after
	if back {
		value = change.before
	}

	tune_store(change.scene, change.name, value)
	open_scene(change.scene, true)
}

undo :: proc() {
	if len(viewer.undo) == 0 {
		return
	}

	change := pop(&viewer.undo)
	change_apply(change, true)
	append(&viewer.redo, change)
}

redo :: proc() {
	if len(viewer.redo) == 0 {
		return
	}

	change := pop(&viewer.redo)
	change_apply(change, false)
	append(&viewer.undo, change)
}

state_load :: proc() {
	data, err := os.read_entire_file(STATE, context.temp_allocator)
	if err != nil {
		return
	}

	fields := strings.fields(string(data), context.temp_allocator)
	if len(fields) < 2 {
		return
	}

	scene_index := motion.find_scene(fields[0])
	if scene_index < 0 {
		return
	}

	viewer.scene = scene_index
	viewer.t, _ = strconv.parse_f32(fields[1])
	if len(fields) >= 3 {
		viewer.speed, _ = strconv.parse_f32(fields[2])
	}
	if viewer.speed <= 0 {
		viewer.speed = 1
	}
	if len(fields) >= 4 {
		viewer.compare = fields[3] == "compare"
	}
	if len(fields) >= 5 {
		viewer.knobs_open = fields[4] != "noknobs"
	}
}

state_save :: proc() {
	_ = os.make_directory_all(OUT)

	compare_word := "single"
	if viewer.compare {
		compare_word = "compare"
	}
	knobs_word := "noknobs"
	if viewer.knobs_open {
		knobs_word = "knobs"
	}

	saved := fmt.tprintf("%s %.3f %.2f %s %s\n", scene().name, viewer.t, viewer.speed, compare_word, knobs_word)
	_ = os.write_entire_file(STATE, saved)
}

inside :: proc(area: motion.Rect) -> bool {
	inside_x := viewer.mouse.x >= area.x && viewer.mouse.x < area.x + area.w
	inside_y := viewer.mouse.y >= area.y && viewer.mouse.y < area.y + area.h

	return inside_x && inside_y
}

frame :: proc() {
	window_w, window_h: i32
	_ = sdl.GetWindowSize(viewer.window, &window_w, &window_h)
	viewer.w = f32(window_w)
	viewer.h = f32(window_h)
	viewer.pixel_ratio = max(sdl.GetWindowPixelDensity(viewer.window), 1)

	render.state.css_w = viewer.w
	render.state.css_h = viewer.h
	render.state.pixel_ratio = viewer.pixel_ratio
	render.state.background = {17, 18, 20, 255}
	viewer.pointer = .DEFAULT
	viewer.t = min(viewer.t, total() + HOLD)

	render.host_poll()
	render.frame_begin()
	command_buffer := sdl.AcquireGPUCommandBuffer(render.host.device)
	swapchain: ^sdl.GPUTexture
	swap_w, swap_h: u32
	_ = sdl.WaitAndAcquireGPUSwapchainTexture(command_buffer, viewer.window, &swapchain, &swap_w, &swap_h)
	if swapchain != nil {
		render.draw_begin(command_buffer, swapchain, {swap_w, swap_h}, {}, render.state.background)
		motion.set_view(0, 0, 1, viewer.pixel_ratio, viewer.w, viewer.h)
		timeline()
		knobs()
		tabs()
		stage()
		render.draw_end()
	}
	_ = sdl.SubmitGPUCommandBuffer(command_buffer)
	render.frame_end()

	if viewer.released {
		if viewer.drag == .Knob {
			scene_doc := doc()
			if viewer.drag_index < len(scene_doc.tunes.order) {
				dragged := scene_doc.tunes.order[viewer.drag_index]
				if viewer.drag_moved {
					dropped_value, _ := motion.tune_value(&scene_doc.tunes, dragged.name)
					motion.tune_set(&scene_doc.tunes, dragged.name, viewer.drag_value)
					knob_commit(viewer.scene, dragged.name, viewer.drag_value, dropped_value)
				} else {
					viewer.knob = viewer.drag_index
				}
			}
		}
		viewer.drag = .None
	}

	if viewer.drag == .Knob && viewer.drag_moved {
		viewer.pointer = .EW_RESIZE
	}
	_ = sdl.SetCursor(viewer.cursors[viewer.pointer])

	for scene_index in shown() {
		tune_write_missing(scene_index)
	}
}

shown :: proc() -> []int {
	if viewer.compare {
		return group()
	}

	only_current := make([]int, 1, context.temp_allocator)
	only_current[0] = viewer.scene

	return only_current
}

stage_area :: proc() -> motion.Rect {
	knobs_w: f32 = 0
	if viewer.knobs_open {
		knobs_w = KNOBS
	}

	return {0, TOP, viewer.w - knobs_w, viewer.h - BAR - TOP}
}

stage :: proc() {
	SINGLE_MARGIN_W :: 48
	SINGLE_MARGIN_H :: 32
	PAD :: 28
	LABEL_H :: 26

	area := stage_area()
	if !viewer.compare {
		current := scene()
		fit_w := (area.w - SINGLE_MARGIN_W) / current.w
		fit_h := (area.h - SINGLE_MARGIN_H) / current.h
		scale := min(fit_w, fit_h)
		x := area.x + (area.w - current.w * scale) / 2
		y := area.y + (area.h - current.h * scale) / 2
		draw_tile(viewer.scene, x, y, scale, duration(viewer.scene))
		return
	}

	scene_ids := group()
	cols := 2
	if len(scene_ids) <= 1 {
		cols = 1
	}
	rows := (len(scene_ids) + cols - 1) / cols
	cell_w := (area.w - PAD * f32(cols + 1)) / f32(cols)
	cell_h := (area.h - PAD * f32(rows + 1)) / f32(rows)

	for scene_index, cell in scene_ids {
		tile_scene := &motion.scenes[scene_index]
		scale := min(cell_w / tile_scene.w, (cell_h - LABEL_H) / tile_scene.h)
		cell_x := area.x + PAD + f32(cell % cols) * (cell_w + PAD)
		cell_y := area.y + PAD + f32(cell / cols) * (cell_h + PAD)
		x := cell_x + (cell_w - tile_scene.w * scale) / 2
		y := cell_y + LABEL_H + (cell_h - LABEL_H - tile_scene.h * scale) / 2
		box := motion.Rect{x, y, tile_scene.w * scale, tile_scene.h * scale}

		motion.set_view(0, 0, 1, viewer.pixel_ratio, viewer.w, viewer.h)
		hover := inside(box)
		is_current := scene_index == viewer.scene

		title_color: u32 = MUTED
		if is_current {
			title_color = TEXT
		}
		motion.text(x, y - 10, tile_scene.title, 13, motion.rgb(title_color), .Sans, .Medium)
		draw_tile(scene_index, x, y, scale, duration(scene_index))

		motion.set_view(0, 0, 1, viewer.pixel_ratio, viewer.w, viewer.h)
		outline := motion.Rect{x - 3, y - 3, box.w + 6, box.h + 6}
		if is_current {
			motion.stroke(outline, 12, 2, motion.rgb(ACCENT))
		} else if hover {
			motion.stroke(outline, 12, 1.5, motion.rgb(0x4a4f59))
		}

		if hover {
			viewer.pointer = .POINTER
		}
		if take_click(box) {
			if is_current {
				viewer.compare = false
			} else {
				open_scene(scene_index, true)
			}
		}
	}
}

draw_tile :: proc(scene_index: int, x, y, scale, end: f32) {
	tile_scene := &motion.scenes[scene_index]
	motion.set_view(0, 0, 1, viewer.pixel_ratio, viewer.w, viewer.h)

	tile := motion.Rect{x, y, tile_scene.w * scale, tile_scene.h * scale}
	motion.shadow(tile, 0, {0, 10}, 40, motion.rgb(0x000000, 0.5))

	use(scene_index)
	tile_t := min(viewer.t, end)
	motion.draw_scene(tile_scene, tile_t, x, y, scale, viewer.pixel_ratio)
	motion.set_view(0, 0, 1, viewer.pixel_ratio, viewer.w, viewer.h)
}

tabs :: proc() {
	motion.set_view(0, 0, 1, viewer.pixel_ratio, viewer.w, viewer.h)

	x: f32 = 20
	if tab(&x, "All", viewer.compare) {
		viewer.compare = true
	}

	for tab_scene, i in motion.scenes {
		picked := !viewer.compare && i == viewer.scene
		if tab(&x, tab_scene.title, picked) {
			viewer.compare = false
			open_scene(i, true)
		}
	}
}

tab :: proc(x: ^f32, label: string, picked: bool) -> bool {
	label_w := motion.measure(label, 13, .Sans, .Medium)
	tab_rect := motion.Rect{x^, 13, label_w + 24, 30}
	x^ += tab_rect.w + 4

	hover := inside(tab_rect)
	if picked {
		motion.rrect(tab_rect, 8, motion.rgb(PICKED))
	} else if hover {
		motion.rrect(tab_rect, 8, motion.rgb(HOVER))
	}

	label_color: u32 = MUTED
	if picked || hover {
		label_color = TEXT
	}
	motion.text(tab_rect.x + 12, tab_rect.y + 20, label, 13, motion.rgb(label_color), .Sans, .Medium)

	if hover {
		viewer.pointer = .POINTER
	}

	return take_click(tab_rect)
}

knobs :: proc() {
	WHEEL_SPEED :: 24
	CHANGED_EPSILON :: 1e-4
	DRAG_THRESHOLD :: 3

	if !viewer.knobs_open {
		return
	}

	panel_x := viewer.w - KNOBS
	bottom := viewer.h - BAR
	motion.set_view(0, 0, 1, viewer.pixel_ratio, viewer.w, viewer.h)
	motion.rrect({panel_x, 0, KNOBS, bottom}, 0, motion.rgb(SIDE))
	motion.rrect({panel_x, 0, 1, bottom}, 0, motion.rgb(LINE))

	scene_doc := doc()
	list := motion.Rect{panel_x, 14, KNOBS, bottom - 28}
	if inside(list) && viewer.wheel != 0 {
		viewer.scroll -= viewer.wheel * WHEEL_SPEED
	}

	max_scroll := max(f32(len(scene_doc.tunes.order)) * ROW - list.h, 0)
	if viewer.knob >= 0 {
		knob_y := f32(viewer.knob) * ROW
		if knob_y - viewer.scroll < 0 {
			viewer.scroll = knob_y
		}
		if knob_y + ROW - viewer.scroll > list.h {
			viewer.scroll = knob_y + ROW - list.h
		}
	}
	viewer.scroll = clamp(viewer.scroll, 0, max_scroll)

	motion.push_clip(list)
	for knob, i in scene_doc.tunes.order {
		y := list.y + f32(i) * ROW - viewer.scroll
		if y + ROW < list.y || y > list.y + list.h {
			continue
		}

		row := motion.Rect{panel_x + 8, y, KNOBS - 16, ROW - 2}
		value, _ := motion.tune_value(&scene_doc.tunes, knob.name)
		changed := abs(value - knob.default) > CHANGED_EPSILON
		hover := inside(row) && inside(list)
		dragging := viewer.drag == .Knob && viewer.drag_index == i
		if i == viewer.knob {
			motion.rrect(row, 7, motion.rgb(ACCENT, 0.18))
			motion.stroke(row, 7, 1, motion.rgb(ACCENT, 0.7))
		} else if hover || dragging {
			motion.rrect(row, 7, motion.rgb(HOVER))
		}

		if changed {
			motion.circle(panel_x + 18, y + ROW / 2 - 1, 3, motion.rgb(ACCENT))
		}
		name_color: u32 = 0xb9bec8
		if changed {
			name_color = TEXT
		}
		motion.text(panel_x + 28, y + 19, knob.name, 13, motion.rgb(name_color))

		value_text := motion.number(value)
		value_w := motion.measure(value_text, 13, .Sans, .Medium)
		value_x := panel_x + KNOBS - 22 - value_w
		if changed {
			reset := motion.Rect{panel_x + KNOBS - 40, y + 4, 22, 20}
			value_x -= 24

			reset_hover := inside(reset) && inside(list)
			reset_color: u32 = MUTED
			if reset_hover {
				reset_color = TEXT
			}
			motion.text_mid(reset.x + 11, reset.y + 15, "↺", 13, motion.rgb(reset_color))
			if reset_hover {
				viewer.pointer = .POINTER
				if take_click(reset) {
					knob_commit(viewer.scene, knob.name, value, knob.default)
				}
			}
		}

		value_color: u32 = MUTED
		if changed {
			value_color = TEXT
		}
		motion.text(value_x, y + 19, value_text, 13, motion.rgb(value_color), .Sans, .Medium)

		if hover {
			viewer.pointer = .EW_RESIZE
		}
		if hover && take_click(row) {
			viewer.drag = .Knob
			viewer.drag_index = i
			viewer.drag_from = viewer.mouse
			viewer.drag_value = value
			viewer.drag_moved = false
		}
	}
	motion.pop_clip()

	if viewer.drag == .Knob && viewer.held && viewer.drag_index < len(scene_doc.tunes.order) {
		dragged := scene_doc.tunes.order[viewer.drag_index]
		drag_dx := viewer.mouse.x - viewer.drag_from.x
		if abs(drag_dx) > DRAG_THRESHOLD {
			viewer.drag_moved = true
		}

		if viewer.drag_moved {
			per_point: f32 = 0.005
			if abs(dragged.default) >= COARSE_KNOB_MIN {
				per_point = 0.25
			}
			dragged_value := snap(dragged, viewer.drag_value + drag_dx * per_point)
			motion.tune_set(&scene_doc.tunes, dragged.name, dragged_value)
		}
	}
}

timeline :: proc() {
	bar_y := viewer.h - BAR
	motion.set_view(0, 0, 1, viewer.pixel_ratio, viewer.w, viewer.h)
	motion.rrect({0, bar_y, viewer.w, BAR}, 0, motion.rgb(SIDE))
	motion.rrect({0, bar_y, viewer.w, 1}, 0, motion.rgb(LINE))

	end := total()
	shown_t := min(viewer.t, end)
	clock := fmt.tprintf("%.2f / %.2f", shown_t, end)
	clock_w := motion.measure(clock, 12, .Sans, .Medium)
	motion.text(viewer.w - 20 - clock_w, bar_y + BAR / 2 + 4, clock, 12, motion.rgb(MUTED), .Sans, .Medium)

	track := motion.Rect{20, bar_y + BAR / 2 - 2, viewer.w - 56 - clock_w, 4}
	progress: f32 = 0
	if end > 0 {
		progress = shown_t / end
	}

	motion.rrect(track, 2, motion.rgb(LINE))
	if viewer.compare {
		for scene_index in group() {
			scene_end := duration(scene_index)
			if scene_end < end {
				marker_x := track.x + track.w * scene_end / end - 1
				motion.rrect({marker_x, track.y - 3, 2, 10}, 1, motion.rgb(FAINT))
			}
		}
	}
	motion.rrect({track.x, track.y, track.w * progress, track.h}, 2, motion.rgb(ACCENT))
	motion.circle(track.x + track.w * progress, track.y + 2, 7, motion.rgb(0xffffff))

	hit := motion.Rect{track.x - 8, track.y - 10, track.w + 16, 24}
	if take_click(hit) {
		viewer.drag = .Scrub
	}
	if viewer.drag == .Scrub && viewer.held {
		scrub_fraction := clamp((viewer.mouse.x - track.x) / track.w, 0, 1)
		viewer.t = scrub_fraction * end
		viewer.playing = false
	}
}

LABEL :: 28

Shot :: struct {
	pixels: []u8,
	w, h:   int,
}

pick_scenes :: proc(name: string) -> []int {
	picked := make([dynamic]int)
	lower_name := strings.to_lower(name, context.temp_allocator)
	for candidate, i in motion.scenes {
		lower_group := strings.to_lower(candidate.group, context.temp_allocator)
		if name == "all" || candidate.name == name || lower_group == lower_name {
			append(&picked, i)
		}
	}

	if len(picked) == 0 {
		fmt.eprintfln("motion: no scene or group %q. Scenes:", name)
		for candidate in motion.scenes {
			fmt.eprintfln("  %s (%s)", candidate.name, candidate.group)
		}
	}

	return picked[:]
}

render_main :: proc(args: []string) -> int {
	END_SLACK :: 1e-3

	if len(args) == 0 {
		fmt.eprintln(USAGE)
		return 2
	}

	picked := pick_scenes(args[0])
	if len(picked) == 0 {
		return 2
	}

	every: f32 = 0.25
	at: f32 = -1
	from: f32 = 0
	to: f32 = -1
	scale: f32 = 1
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
	for scene_index in picked {
		load(scene_index)
		rendered := &motion.scenes[scene_index]
		end := duration(scene_index)

		scene_out := fmt.tprintf("%s/%s", OUT, rendered.name)
		dir, _ := filepath.clean(scene_out, context.allocator)
		_ = os.remove_all(dir)
		if err := os.make_directory_all(dir); err != nil {
			fmt.eprintfln("motion: can't make %s: %v", dir, err)
			return 1
		}

		times := make([dynamic]f32)
		if at >= 0 {
			append(&times, min(at, end))
		} else {
			last := end
			if to >= 0 {
				last = min(to, end)
			}
			for t := from; t < last + END_SLACK; t += every {
				append(&times, min(t, last))
			}
		}

		shots := make([dynamic]Shot)
		for t in times {
			shot := shoot(scene_index, t, scale)
			shot_path := fmt.tprintf("%s/%06.3f.png", dir, t)
			save_png(shot_path, shot)
			append(&shots, shot)
		}

		if len(shots) > 1 {
			sheet_path := fmt.tprintf("%s/sheet.png", dir)
			save_sheet(sheet_path, shots[:])
			fmt.println(sheet_path)
		} else if len(shots) == 1 {
			shot_path := fmt.tprintf("%s/%06.3f.png", dir, times[0])
			fmt.println(shot_path)
		}
		fmt.printfln("%s: %d frames in %s", rendered.name, len(shots), dir)
		tune_write_missing(scene_index)

		for shot in shots {
			delete(shot.pixels)
		}
		delete(shots)
		delete(times)
		delete(dir)
	}

	return 0
}

shoot :: proc(scene_index: int, t, scale: f32) -> Shot {
	MAX_SETTLE_FRAMES :: 300
	SETTLE_WAIT :: 2 * time.Millisecond

	shot_scene := &motion.scenes[scene_index]
	render.state.css_w = shot_scene.w
	render.state.css_h = shot_scene.h + LABEL
	render.state.pixel_ratio = scale
	render.state.background = {17, 18, 20, 255}

	draw :: proc(scene_index: int, t, scale: f32) {
		drawn := &motion.scenes[scene_index]
		use(scene_index)
		motion.draw_scene(drawn, t, 0, 0, 1, scale)

		motion.set_view(0, 0, 1, scale, drawn.w, drawn.h + LABEL)
		motion.rrect({0, drawn.h, drawn.w, LABEL}, 0, motion.rgb(WINDOW_BG))
		caption := fmt.tprintf("%s  %.2fs", drawn.name, t)
		motion.text(12, drawn.h + 19, caption, 13, motion.rgb(TEXT), .Sans, .Medium)
	}

	for i in 0 ..< MAX_SETTLE_FRAMES {
		render.host_poll()
		motion.waiting = false
		render.render_begin(false)
		draw(scene_index, t, scale)
		more := render.render_end()

		busy :=
			more ||
			motion.waiting ||
			render.pending_loads() > 0 ||
			len(render.host.font_requests) > 0 ||
			len(render.host.file_requests) > 0
		if i >= 1 && !busy {
			break
		}
		time.sleep(SETTLE_WAIT)
	}

	render.host.capture = true
	render.render_begin(false)
	draw(scene_index, t, scale)
	render.render_end()
	render.host.capture = false

	shot := Shot {
		pixels = slice.clone(render.host.pixels),
		w      = int(render.host.pixels_w),
		h      = int(render.host.pixels_h),
	}
	for alpha_at := 3; alpha_at < len(shot.pixels); alpha_at += 4 {
		shot.pixels[alpha_at] = 255
	}
	free_all(context.temp_allocator)

	return shot
}

save_png :: proc(path: string, shot: Shot) {
	png_image := image.Image {
		width    = shot.w,
		height   = shot.h,
		channels = 4,
		depth    = 8,
	}
	resize(&png_image.pixels, len(shot.pixels))
	copy(png_image.pixels[:], shot.pixels)

	if err := png.save_to_file(path, &png_image); err != nil {
		fmt.eprintfln("motion: can't save %s: %v", path, err)
	}
	delete(png_image.pixels)
}

save_sheet :: proc(path: string, shots: []Shot) {
	COLS :: 4
	GAP :: 8

	thumb_w := shots[0].w / 2
	thumb_h := shots[0].h / 2
	rows := (len(shots) + COLS - 1) / COLS
	sheet_w := COLS * thumb_w + (COLS + 1) * GAP
	sheet_h := rows * thumb_h + (rows + 1) * GAP
	sheet := Shot {
		pixels = make([]u8, sheet_w * sheet_h * 4),
		w      = sheet_w,
		h      = sheet_h,
	}
	for i := 0; i < len(sheet.pixels); i += 4 {
		sheet.pixels[i] = 40
		sheet.pixels[i + 1] = 41
		sheet.pixels[i + 2] = 46
		sheet.pixels[i + 3] = 255
	}

	for shot, shot_index in shots {
		origin_x := GAP + (shot_index % COLS) * (thumb_w + GAP)
		origin_y := GAP + (shot_index / COLS) * (thumb_h + GAP)
		for y in 0 ..< thumb_h {
			for x in 0 ..< thumb_w {
				for c in 0 ..< 4 {
					sum := 0
					for dy in 0 ..< 2 {
						for dx in 0 ..< 2 {
							source_at := ((y * 2 + dy) * shot.w + x * 2 + dx) * 4 + c
							sum += int(shot.pixels[source_at])
						}
					}

					sheet_at := ((origin_y + y) * sheet_w + origin_x + x) * 4 + c
					sheet.pixels[sheet_at] = u8(sum / 4)
				}
			}
		}
	}

	save_png(path, sheet)
	delete(sheet.pixels)
}
