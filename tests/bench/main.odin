package bench

import "app:design"
import "app:render"
import "base:runtime"
import "core:encoding/json"
import "core:fmt"
import "core:image"
import "core:image/png"
import "core:mem"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:time"
import sdl "libs:dui/libs/sdl3"

// Measures one case in one fresh process, so its first draw finds every cache cold, and prints a
// line of JSON. run.nu runs every case and compares; README.md says what each number is.
//
//	bench NAME PROJECT.json FRAME_ID      a frame of the seed, with its project's components
//	bench NAME DESIGN.html                a design in designs/, its size in the first line
//	bench NAME board ARG...               several of the above on one page

IMAGES :: #directory + "/../fixtures/images/"
FONTS :: [4][]u8 {
	#load("../../assets/fonts/InterVariable.ttf"),
	#load("../../assets/fonts/InterVariable-Italic.ttf"),
	#load("../../assets/fonts/NotoColorEmoji-COLRv1.ttf"),
	#load("../../assets/fonts/FunnelDisplay-Variable.ttf"),
}

SCALE :: 2
BOARD_W :: 1728
BOARD_H :: 1080
BOARD_COLUMNS :: 12
BOARD_CELL_W :: 1540
BOARD_CELL_H :: 5500
// The longest side of the target, in CSS px.
VIEW_MAX :: 4000
REPEATS :: 25
ZOOM_FRAMES :: 24
SETTLE_LIMIT :: 10 * time.Second

Seed_Frame :: struct {
	id:      i64,
	name:    string,
	html:    string,
	next_id: int,
}

Project :: struct {
	frames:  []Seed_Frame,
	docs:    map[i64]design.Document,
	library: design.Library,
}

Screen :: struct {
	stored:  design.Stored_Frame,
	library: ^design.Library,
	id:      string,
	x, y:    f64,
}

Result :: struct {
	name:       string,
	open_ms:    f64,
	load_ms:    f64,
	layout_ms:  f64,
	draw_ms:    f64,
	zoom_ms:    f64,
	gpu_ms:     f64,
	nodes:      int,
	instances:  int,
	draw_calls: int,
}

main :: proc() {
	if len(os.args) < 3 do fail("usage: bench NAME (PROJECT.json FRAME_ID | DESIGN.html | board ...)")

	board := os.args[2] == "board"
	screens := make([dynamic]Screen)
	if board {
		screen_args := os.args[3:]
		for len(screen_args) > 0 {
			used := screen_open(&screens, screen_args)
			screen_args = screen_args[used:]
		}
	} else {
		screen_open(&screens, os.args[2:])
	}

	gpu_open()
	// The first pass of a process pays for the pipelines, whatever the design.
	view_set(64, 64)
	frame_draw()

	result := measure(screens[:], board)
	result.name = os.args[1]
	if shot_path := os.get_env("BENCH_SHOT", context.allocator); shot_path != "" {
		shot_save(shot_path)
	}

	line, _ := json.marshal(result)
	fmt.println(string(line))
}

fail :: proc(format: string, args: ..any) -> ! {
	fmt.eprintf("bench: ")
	fmt.eprintfln(format, ..args)
	os.exit(1)
}

// --- What to draw.

// screen_open adds the screen args start with, and returns how many of them named it.
screen_open :: proc(screens: ^[dynamic]Screen, args: []string) -> int {
	path := args[0]
	source, read_err := os.read_entire_file(path, context.allocator)
	if read_err != nil do fail("can't read %s: %v", path, read_err)

	column := len(screens) % BOARD_COLUMNS
	row := len(screens) / BOARD_COLUMNS
	screen := Screen {
		id = fmt.aprintf("screen-%d", len(screens)),
		x  = f64(column * BOARD_CELL_W),
		y  = f64(row * BOARD_CELL_H),
	}

	used := 1
	if strings.has_suffix(path, ".json") {
		if len(args) < 2 do fail("%s needs a frame id", path)

		frame_id, _ := strconv.parse_i64(args[1])
		seed_open(&screen, source, frame_id)
		used = 2
	} else {
		html_open(&screen, path, string(source))
	}

	append(screens, screen)
	return used
}

seed_open :: proc(screen: ^Screen, source: []u8, frame_id: i64) {
	project := new(Project)
	project.docs = make(map[i64]design.Document)
	if err := json.unmarshal(source, &project.frames); err != nil {
		fail("the project doesn't parse: %v", err)
	}

	library_init(project)
	screen.library = &project.library
	frame := seed_find(project, frame_id)
	if frame == nil do fail("no frame %d", frame_id)

	screen.stored = {
		html    = frame.html,
		next_id = frame.next_id,
	}
}

seed_find :: proc(project: ^Project, frame_id: i64) -> ^Seed_Frame {
	for &frame in project.frames {
		if frame.id == frame_id do return &frame
	}

	return nil
}

library_init :: proc(project: ^Project) {
	project.library = {
		data = project,
		component = proc(data: rawptr, file: i64) -> (design.Component, bool) {
			project := (^Project)(data)
			frame := seed_find(project, file)
			if frame == nil do return {}, false

			doc, known := project.docs[file]
			if !known {
				// Components are read once, as the app does, so they outlive the caller's arena.
				context.allocator = runtime.default_allocator()
				stored := design.Stored_Frame {
					html    = frame.html,
					next_id = frame.next_id,
				}
				err: string
				doc, err = design.load_stored(stored, &project.library)
				if err != "" do fail("component %s: %s", frame.name, err)

				project.docs[file] = doc
			}

			return {file = file, name = frame.name, doc = doc}, true
		},
		named = proc(data: rawptr, key: string) -> []i64 {
			project := (^Project)(data)
			matches := make([dynamic]i64)
			for frame in project.frames {
				if design.component_key(frame.name) == key do append(&matches, frame.id)
			}

			return matches[:]
		},
		names = proc(data: rawptr) -> []string {
			project := (^Project)(data)
			names := make([dynamic]string)
			for frame in project.frames {
				append(&names, frame.name)
			}

			return names[:]
		},
	}
}

html_open :: proc(screen: ^Screen, path, source: string) {
	COMMENT_OPEN :: "<!--"
	COMMENT_CLOSE :: "-->"

	comment_end := strings.index(source, COMMENT_CLOSE)
	if !strings.has_prefix(source, COMMENT_OPEN) || comment_end < 0 {
		fail("start %s with its size, as <!-- 1280x900 -->", path)
	}

	size := strings.trim_space(source[len(COMMENT_OPEN):comment_end])
	separator := strings.index_byte(size, 'x')
	if separator < 0 do fail("%s: bad size %q", path, size)

	styles := make(design.Styles)
	styles["width"] = fmt.aprintf("%spx", size[:separator])
	styles["height"] = fmt.aprintf("%spx", size[separator + 1:])

	doc, _, err := design.new_document(1, "Frame", styles)
	if err != "" do fail("%s: %s", path, err)

	into_root := design.Into {
		parent_id = doc.root.id,
	}
	written: design.Write_Result
	html := source[comment_end + len(COMMENT_CLOSE):]
	doc, written, err = design.insert_html(doc, into_root, html, nil)
	if err != "" do fail("%s: %s", path, err)

	// A warning is a part of the design the app won't draw, so the case wouldn't measure it.
	for warning in written.warnings {
		fail("%s: %s", path, design.warning_string(warning))
	}

	screen.stored, err = design.store_frame(doc, nil)
	if err != "" do fail("%s: %s", path, err)
}

// --- The renderer, offscreen, with its scheduler off: nothing is put off to a later frame.

gpu_open :: proc() {
	_ = sdl.SetHintWithPriority(sdl.HINT_VIDEO_DRIVER, "dummy", .OVERRIDE)
	if !sdl.Init({.VIDEO}) do fail("SDL: %s", sdl.GetError())

	fonts := FONTS
	if !render.host_open(fonts[:]) do fail("no GPU device")

	render.host.font_resolve = render.families_resolve
	render.host.image_source = proc(url: string) -> []u8 {
		sha := strings.trim_prefix(url, "image:")
		data, err := os.read_entire_file(fmt.tprintf("%s%s", IMAGES, sha), context.allocator)
		if err != nil do fail("no image %s", url)

		return data
	}

	if !render.renderer_init(64, 64, SCALE) do fail("the renderer didn't start")

	render.state.options = {.Hide_Labels, .Hide_Highlights, .Readonly}
	render.state.background = {255, 255, 255, 255}
}

view_set :: proc(w, h: f64) {
	render.state.css_w = f32(min(w, VIEW_MAX))
	render.state.css_h = f32(min(h, VIEW_MAX))
	render.camera_set_view(0, 0, 1)
}

// frame_draw draws a frame and returns the CPU time it took, without its waits on the GPU.
frame_draw :: proc() -> (cpu_ms: f64, more: bool) {
	waited_before := render.host.gpu.sched.waited
	started := time.tick_now()
	render.render_begin(true)
	more = render.render_end()

	waited := render.host.gpu.sched.waited - waited_before
	return ms_since(started) - waited, more
}

// shot_save writes the page as last drawn, to check by eye that a case draws what it should.
shot_save :: proc(path: string) {
	frame_settle()
	render.host.capture = true
	frame_draw()

	picture := image.Image {
		width    = int(render.host.pixels_w),
		height   = int(render.host.pixels_h),
		channels = 4,
		depth    = 8,
	}
	append(&picture.pixels, ..render.host.pixels)
	if err := png.save_to_file(path, &picture); err != nil do fail("can't save %s: %v", path, err)
}

// frame_settle draws until everything visible is loaded and at its final quality.
frame_settle :: proc() {
	started := time.tick_now()
	for frame_count := 0;; frame_count += 1 {
		render.host_poll()
		_, more := frame_draw()

		requests := len(render.host.font_requests) + len(render.host.file_requests)
		busy := more || requests > 0 || render.pending_loads() > 0 || render.state.zooming
		if frame_count > 0 && !busy do return
		if time.tick_since(started) > SETTLE_LIMIT do fail("the design never settled")
	}
}

// --- The numbers.

measure :: proc(screens: []Screen, board: bool) -> Result {
	result: Result

	load_arena: virtual.Arena
	_ = virtual.arena_init_growing(&load_arena)
	load_allocator := virtual.arena_allocator(&load_arena)

	if board {
		view_set(BOARD_W, BOARD_H)
		rows := (len(screens) + BOARD_COLUMNS - 1) / BOARD_COLUMNS
		fit := min(
			f64(BOARD_W) / (BOARD_COLUMNS * BOARD_CELL_W),
			f64(BOARD_H) / f64(rows * BOARD_CELL_H),
		)
		render.camera_set_view(0, 0, fit)
	}

	opened := time.tick_now()
	for &screen in screens {
		doc := screen_load(&screen, load_allocator)
		root := render.Frame_Root {
			id   = screen.id,
			name = "Frame",
			x    = screen.x,
			y    = screen.y,
		}
		slot := render.put_frame(doc, root)
		if board do continue

		render.layout_dirty_frames()
		box := render.state.frames[slot].nodes[0].box
		view_set(f64(box.w), f64(box.h))
	}
	frame_settle()
	result.open_ms = ms_since(opened)

	for &frame in render.state.frames {
		result.nodes += len(frame.nodes)
	}

	frame_draw()
	result.instances = int(render.state.stats.instances)
	result.draw_calls = int(render.state.stats.draw_calls)

	samples: [REPEATS]f64
	for &sample in samples {
		virtual.arena_free_all(&load_arena)
		started := time.tick_now()
		for &screen in screens {
			screen_load(&screen, load_allocator)
		}
		sample = ms_since(started)
	}
	result.load_ms = median(samples[:])

	for &sample in samples {
		render.mark_all_dirty()
		started := time.tick_now()
		render.layout_dirty_frames()
		sample = ms_since(started)
	}
	result.layout_ms = median(samples[:])

	frame_settle()
	for &sample in samples {
		render.lives_clear()
		render.scene_changed()
		sample, _ = frame_draw()
	}
	result.draw_ms = median(samples[:])

	// A frame's GPU time is known once the next one has waited for it.
	frame_settle()
	frame_draw()
	gpu_before := render.host.gpu.sched.gpu_ms
	for &sample in samples {
		frame_draw()
		gpu_now := render.host.gpu.sched.gpu_ms
		sample = gpu_now - gpu_before
		gpu_before = gpu_now
	}
	result.gpu_ms = median(samples[:])

	start_camera := render.state.camera
	zooms: [ZOOM_FRAMES]f64
	for &sample, i in zooms {
		zoom := start_camera.zoom * (1 + f64(i + 1) / ZOOM_FRAMES)
		render.camera_set_view(start_camera.x, start_camera.y, zoom)
		sample, _ = frame_draw()
	}
	result.zoom_ms = mean(zooms[:])
	render.camera_set_view(start_camera.x, start_camera.y, start_camera.zoom)

	return result
}

screen_load :: proc(screen: ^Screen, allocator: mem.Allocator) -> design.Document {
	context.allocator = allocator
	loaded, err := design.load_stored(screen.stored, screen.library)
	if err != "" do fail("%s: %s", screen.id, err)

	return design.expand_frame(loaded, screen.library)
}

ms_since :: proc(started: time.Tick) -> f64 {
	return time.duration_milliseconds(time.tick_since(started))
}

median :: proc(samples: []f64) -> f64 {
	slice.sort(samples)
	return samples[len(samples) / 2]
}

mean :: proc(samples: []f64) -> f64 {
	total: f64
	for sample in samples {
		total += sample
	}

	return total / f64(len(samples))
}
