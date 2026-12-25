package css

import "app:design"
import "app:render"
import "core:encoding/json"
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
import "libs:dui"
import sdl "libs:dui/libs/sdl3"

// The CSS test: every fixture (layout/, paint/, text/, elements/, instances/: HTML as an agent writes it into
// a frame, starting with the frame's size as <!-- 360x160 -->) drawn two ways and compared:
//   - through the product: create_frame and write_html in the design engine, the JSON the
//     library keeps, loaded and drawn by the app's renderer on Metal, at 2x;
//   - by Chrome (chrome.mjs, cached in build/css/chrome), as plain HTML and CSS.
// A fixture can start with components, <template data-component="Card" style="...">...</template>,
// which <Card style="..."/> places: the app draws an instance, Chrome the same HTML as a div.
//
// It compares the layout box of the frame and of every [data-name] element (within half a px)
// and the pixels. baseline.json records each fixture's known differences, so a fixture fails when
// it gets worse than its baseline, or is new; -update records the current results. Images
// (canvas | chrome | diff) of the failures, of every fixture with -keep, go to build/css/out.
//
//	mise test:css [prefix...] [-update] [-keep]
//
// -shard=i/n draws only every nth fixture, so that several of these can share the work.
// -results=file is for generated.mjs, which judges by itself: it writes what each fixture measured, and why
// any couldn't be, without looking at baseline.json. It exits with 1 only when one couldn't.

HERE :: #directory
ROOT :: HERE + "/../.."
CHROME_DIR :: ROOT + "/build/css/chrome/"
OUT_DIR :: ROOT + "/build/css/out/"
GENERATED_DIR :: ROOT + "/build/css/generated"
FONTS_DIR :: ROOT + "/build/css/fonts"
BASELINE :: HERE + "/baseline.json"
FONTS :: [4][]u8 {
	#load("../../assets/fonts/InterVariable.ttf"),
	#load("../../assets/fonts/InterVariable-Italic.ttf"),
	#load("../../assets/fonts/NotoColorEmoji-COLRv1.ttf"),
	#load("../../assets/fonts/FunnelDisplay-Variable.ttf"),
}

// Device px per CSS px: what a retina screen shows, where 1px edges matter.
SCALE :: 2
// A pixel differs when a channel is further apart than this.
TOLERANCE :: 24
// Boxes match within this many CSS px.
BOX_SLACK :: 0.5
// How far a box is from Chrome's, in CSS px, or one of these.
NOT_DRAWN :: -1.0
NOT_HIDDEN :: -2.0
HIT_WRONG :: -3.0 // a probe's click, compare_hits

// Text is never the same pixels as Chrome's, only the same ink: the difference averaged over
// this many device px around each pixel cancels out antialiasing, and what is left over
// SHAPE_TOLERANCE is another shape, colour or place.
SHAPE_REACH :: 3
SHAPE_TOLERANCE :: 28
// Layers named like this are cells of a generated fixture, judged one by one.
CELL_PREFIX :: "c"

// Off counts the pixels that differ, and the ones that differ in shape.
Off :: struct {
	pixels: int,
	shape:  int,
}

Known :: struct {
	using off: Off,
	cells:     map[string]Off,
	boxes:     map[string]f64,
	warnings:  [dynamic]string,
}

// Results is what -results writes. A fixture is in one of them.
Results :: struct {
	results: map[string]Known,
	errors:  map[string]string,
}

main :: proc() {
	update := false
	keep := false
	results_path := ""
	shard, shards := 0, 1
	prefixes := make([dynamic]string)
	for arg in os.args[1:] {
		switch arg {
		// mise passes an empty argument when it is given none.
		case "":
		case "-update":
			update = true
		case "-keep":
			keep = true
		case:
			if strings.has_prefix(arg, "-shard=") {
				numbers := strings.split(arg[len("-shard="):], "/")
				shard, _ = strconv.parse_int(numbers[0])
				shards, _ = strconv.parse_int(numbers[1])
				continue
			}
			if strings.has_prefix(arg, "-results=") {
				results_path = arg[len("-results="):]
				continue
			}
			append(&prefixes, arg)
		}
	}

	picked := list_fixtures(prefixes[:])
	fixtures := make([dynamic]string)
	for name, i in picked {
		if i % shards == shard do append(&fixtures, name)
	}
	if len(picked) == 0 {
		fmt.eprintln("css: no fixture matches")
		os.exit(1)
	}

	baseline := read_baseline()
	gpu_init()

	start := time.now()
	failed := 0
	fresh := 0
	results := make(map[string]Known)
	errors := make(map[string]string)
	for name, i in fixtures {
		result, report, images, total, err := draw_fixture(name)

		status := "ok"
		problems := make([dynamic]string)
		if err != "" {
			errors[name] = err
			append(&problems, err)
		} else {
			results[name] = result
			if results_path == "" {
				if was, ok := baseline[name]; ok {
					problems = worse(result, was)
					improvements := improved(result, was)
					if len(improvements) > 0 do status = "ok+"
				} else {
					append(&problems, "not in baseline.json: run with -update to record it")
				}
			}
		}

		// -update records a difference, but there is nothing to record of a fixture that didn't draw.
		has_problems := len(problems) > 0
		if has_problems do status = "FAIL"
		if has_problems && update && err == "" do status = "new"
		if status == "FAIL" do failed += 1
		if status == "new" do fresh += 1

		detail := ""
		if total > 0 {
			off_percent := 100 * f64(result.pixels) / f64(total)
			detail = fmt.tprintf("%5.2f%% px off", off_percent)

			boxes_off := len(result.boxes)
			if boxes_off > 0 {
				detail = fmt.tprintf("%s, %d box(es) off", detail, boxes_off)
			}
		}

		elapsed := time.duration_seconds(time.since(start))
		fmt.printfln(
			"[%2d/%d %4.1fs] %-4s %-34s %s",
			i + 1,
			len(fixtures),
			elapsed,
			status,
			name,
			detail,
		)

		if status == "FAIL" {
			for problem in problems {
				fmt.printfln("      %s", problem)
			}
			for line in report {
				fmt.printfln("      . %s", line)
			}
		}

		save_images := status == "FAIL" || keep
		if save_images && images[0] != nil {
			path := save_sheet(name, images[:])
			if status == "FAIL" do fmt.printfln("      images: %s", path)
		}
		// The canvas is the renderer's own memory.
		for drawn in images[1:] {
			if drawn != nil do delete(drawn.pixels)
		}
	}

	if update && len(errors) > 0 {
		fmt.printfln("baseline.json left as it was: %d fixtures didn't draw", len(errors))
	} else if update {
		next := make(map[string]Known)
		for name, known in baseline {
			next[name] = known
		}
		for name, known in results {
			next[name] = known
		}

		write_baseline(next)
		fmt.printfln("baseline.json updated (%d new or changed)", fresh)
	}

	if results_path != "" {
		data, marshal_err := json.marshal(Results{results, errors})
		if marshal_err != nil {
			fmt.eprintfln("css: can't write the results: %v", marshal_err)
			os.exit(1)
		}
		if write_err := os.write_entire_file(results_path, data); write_err != nil {
			fmt.eprintfln("css: can't write %s: %v", results_path, write_err)
			os.exit(1)
		}
	}

	elapsed := time.duration_seconds(time.since(start))
	fmt.printfln("%d fixtures in %.1fs, %d failed", len(fixtures), elapsed, failed)

	exit_code := 0
	if failed > 0 do exit_code = 1
	os.exit(exit_code)
}

EVERYDAY_GROUPS :: []string{"layout", "paint", "effects", "text", "elements", "instances"}

// list_fixtures names the fixtures that start with a prefix. Without one, only the everyday groups:
// hunt/ and what generate.mjs wrote are many more.
list_fixtures :: proc(prefixes: []string) -> []string {
	fixtures := make([dynamic]string)
	for group in EVERYDAY_GROUPS {
		add_fixtures(&fixtures, fmt.tprintf("%s/%s", HERE, group), group, prefixes)
	}
	if len(prefixes) == 0 {
		slice.sort(fixtures[:])
		return fixtures[:]
	}

	add_fixtures(&fixtures, HERE + "/hunt", "hunt", prefixes)
	groups := os.read_all_directory_by_path(GENERATED_DIR, context.allocator) or_else nil
	for group in groups {
		add_fixtures(&fixtures, group.fullpath, group.name, prefixes)
	}

	slice.sort(fixtures[:])
	return fixtures[:]
}

add_fixtures :: proc(fixtures: ^[dynamic]string, dir, group: string, prefixes: []string) {
	files := os.read_all_directory_by_path(dir, context.allocator) or_else nil
	for file in files {
		if !strings.has_suffix(file.name, ".html") do continue

		file_stem := strings.trim_suffix(file.name, ".html")
		name := fmt.aprintf("%s/%s", group, file_stem)

		picked := len(prefixes) == 0
		for prefix in prefixes {
			if strings.has_prefix(name, prefix) do picked = true
		}
		if picked do append(fixtures, name)
	}
}

// --- Drawing with the app's renderer, offscreen.

gpu_init :: proc() {
	_ = sdl.SetHintWithPriority(sdl.HINT_VIDEO_DRIVER, "dummy", .OVERRIDE)
	if !sdl.Init({.VIDEO}) {
		die("SDL_Init")
	}

	fonts := FONTS
	if !render.host_open(fonts[:]) do die("the GPU device")
	render.host.font_resolve = render.families_resolve
	render.family_source = test_family
	render.host.font_bytes = proc(key: string) -> []u8 {
		data, err := os.read_entire_file(key, context.allocator)
		if err != nil do return nil

		return data
	}
	render.host.image_source = proc(url: string) -> []u8 {
		if !strings.has_prefix(url, "/assets/") do return nil

		asset_path := fmt.tprintf("%s%s", HERE, url)
		data, err := os.read_entire_file(asset_path, context.allocator)
		if err != nil do return nil

		return data
	}

	design.image_natural = proc(src: string) -> (natural: design.Dimensions, ok: bool) {
		bytes := render.host.image_source(src)
		if markup, _, is_svg := design.svg_file_markup(bytes); is_svg do bytes = transmute([]u8)markup
		size, _ := dui.image_probe(bytes) or_return
		return {f64(size.x), f64(size.y)}, true
	}

	if !render.renderer_init(64, 64, SCALE) {
		fmt.eprintln("css: the renderer failed to start")
		os.exit(1)
	}
	render.state.options = {.Hide_Labels, .Hide_Highlights, .Readonly}
	render.state.background = {255, 255, 255, 255}
}

// test_family finds the file chrome.mjs downloaded for a family, the nearest weight as the app does.
test_family :: proc(
	family: string,
	weight: i32,
	italic: bool,
) -> (
	key: string,
	synth: bool,
	ok: bool,
	loading: bool,
) {
	styles := [2]string{"n", "n"}
	if italic do styles[0] = "i"

	for style, i in styles {
		for step in 0 ..= 8 {
			for sign in ([]int{-1, 1}) {
				near := (int(weight) + 50) / 100 * 100 + sign * step * 100
				path := fmt.tprintf("%s/%s-%d-%s.ttf", FONTS_DIR, family, near, style)
				if os.exists(path) do return path, italic && i == 1, true, false
			}
		}
	}

	return "", false, false, false
}

die :: proc(what: string) -> ! {
	fmt.eprintfln("css: %s failed: %s", what, sdl.GetError())
	os.exit(1)
}

// A fixture as the canvas gets it: a frame of the size, the HTML written into its root, and the
// document the library keeps, loaded and expanded as the canvas draws it.
Canvas_Frame :: struct {
	doc:      design.Document,
	root:     string,
	// ids maps each layer name to its node id; the outermost when a name repeats (a text element
	// with a background is a box around a text node of the same name).
	ids:      map[string]string,
	warnings: [dynamic]string,
}

// Components are a fixture's, by the file id they get.
Components :: struct {
	using lib: design.Library,
	frames:    map[i64]design.Component,
	warnings:  [dynamic]design.Warning,
}

FIRST_COMPONENT_FILE :: 100

components_make :: proc() -> ^Components {
	components := new(Components)
	components.data = components
	components.component = proc(data: rawptr, file: i64) -> (design.Component, bool) {
		component, ok := (^Components)(data).frames[file]
		return component, ok
	}
	components.named = proc(data: rawptr, key: string) -> []i64 {
		files := make([dynamic]i64)
		for file, component in (^Components)(data).frames {
			if design.component_key(component.name) == key do append(&files, file)
		}

		return files[:]
	}
	components.names = proc(data: rawptr) -> []string {
		return nil
	}

	return components
}

// take_components reads the components html starts with, and gives the rest of it.
take_components :: proc(html: string) -> (^Components, string, string) {
	OPEN :: `<template data-component="`
	STYLE :: `" style="`
	CLOSE :: "</template>"

	components := components_make()
	rest := html
	for strings.has_prefix(rest, OPEN) {
		style_start := strings.index(rest, STYLE)
		tag_end := strings.index(rest, `">`)
		close := strings.index(rest, CLOSE)
		if style_start < 0 || tag_end < style_start || close < tag_end {
			return nil,
				"",
				`write a component as <template data-component="Name" style="...">...</template>`
		}

		name := rest[len(OPEN):style_start]
		style := rest[style_start + len(STYLE):tag_end]
		content := rest[tag_end + len(`">`):close]
		rest = strings.trim_left_space(rest[close + len(CLOSE):])

		// Read from its source, as the app keeps it.
		file := i64(FIRST_COMPONENT_FILE + len(components.frames))
		source := fmt.aprintf(`<div id="%d-0" data-name="%s" style="%s"></div>`, file, name, style)
		doc, root_warnings, err := design.load_source(source, 1, nil)
		if err != "" do return nil, "", fmt.aprintf("component %s: %s", name, err)
		append(&components.warnings, ..root_warnings[:])

		into := design.Into {
			parent_id = doc.root.id,
		}
		if strings.trim_space(content) != "" {
			written: design.Write_Result
			doc, written, err = design.insert_html(doc, into, content, &components.lib)
			append(&components.warnings, ..written.warnings[:])
		}
		if err != "" do return nil, "", fmt.aprintf("component %s: %s", name, err)

		components.frames[file] = design.Component {
			file = file,
			name = name,
			doc  = doc,
		}
	}

	return components, rest, ""
}

canvas_frame :: proc(html: string, w, h: int) -> (frame: Canvas_Frame, err: string) {
	components, body, components_err := take_components(html)
	if components_err != "" do return frame, components_err

	styles := make(design.Styles)
	styles["width"] = fmt.aprintf("%dpx", w)
	styles["height"] = fmt.aprintf("%dpx", h)

	doc: design.Document
	doc, _, err = design.new_document(1, "Frame", styles)
	if err != "" do return frame, err

	result: design.Write_Result
	into_root := design.Into {
		parent_id = doc.root.id,
	}
	doc, result, err = design.insert_html(doc, into_root, body, &components.lib)
	if err != "" {
		return frame, fmt.aprintf("write_html: %s", err)
	}

	// Through the library's form, as the app draws it.
	stored: design.Stored_Frame
	stored, err = design.store_frame(doc, &components.lib)
	if err != "" do return frame, err

	loaded, load_err := design.load_stored(stored, &components.lib)
	if load_err != "" do return frame, load_err

	frame.doc = design.expand_frame(loaded, &components.lib)
	frame.root = loaded.root.id
	append(&components.warnings, ..result.warnings[:])
	for warning in components.warnings {
		append(&frame.warnings, design.warning_string(warning))
	}

	for visited in design.all_nodes(loaded.root) {
		base := design.base_of(visited.node)
		if base.id == frame.root || base.name == "" || base.name in frame.ids {
			continue
		}

		frame.ids[base.name] = base.id
	}

	// Layers inside components have an id only once expanded.
	for visited in design.all_nodes(frame.doc.root) {
		base := design.base_of(visited.node)
		if base.id == frame.root || base.name == "" || base.name in frame.ids do continue

		frame.ids[base.name] = base.id
	}

	return frame, err
}

Image :: struct {
	pixels: []u8, // RGBA
	w, h:   int,
}

draw_fixture :: proc(
	name: string,
) -> (
	result: Known,
	report: [dynamic]string,
	images: [3]^Image,
	total: int,
	err: string,
) {
	COMMENT_OPEN :: "<!--"
	COMMENT_CLOSE :: "-->"

	fixture_path := fmt.tprintf("%s/%s.html", HERE, name)
	if !os.exists(fixture_path) do fixture_path = fmt.tprintf("%s/%s.html", GENERATED_DIR, name)
	source, read_err := os.read_entire_file(fixture_path, context.allocator)
	if read_err != nil {
		return result, report, images, 0, fmt.aprintf("can't read the fixture: %v", read_err)
	}

	html := string(source)
	if !strings.has_prefix(html, COMMENT_OPEN) {
		return result,
			report,
			images,
			0,
			"start the fixture with its frame size, as <!-- 360x160 -->"
	}

	comment_end := strings.index(html, COMMENT_CLOSE)
	size := strings.trim_space(html[len(COMMENT_OPEN):comment_end])
	size_separator := strings.index_byte(size, 'x')
	w, _ := strconv.parse_int(size[:size_separator])
	h, _ := strconv.parse_int(size[size_separator + 1:])
	html = strings.trim_left_space(html[comment_end + len(COMMENT_CLOSE):])
	// <!-- hits: x,y ... --> are points whose click Chrome and the app should agree on.
	if strings.has_prefix(html, "<!-- hits:") {
		hits_end := strings.index(html, COMMENT_CLOSE)
		html = strings.trim_left_space(html[hits_end + len(COMMENT_CLOSE):])
	}

	frame, frame_err := canvas_frame(html, w, h)
	if frame_err != "" {
		return result, report, images, 0, frame_err
	}

	frame_root := render.Frame_Root {
		id   = frame.root,
		name = "Frame",
	}
	render.put_frame(frame.doc, frame_root)
	canvas, settled := shoot(w, h)
	// Something was still loading or changing, so what it shows is no measurement.
	if !settled do return result, report, images, 0, "the canvas never went idle"

	chrome_png_path := fmt.tprintf("%s%s.png", CHROME_DIR, name)
	chrome, chrome_err := load_png(chrome_png_path)
	if chrome_err != "" {
		return result, report, images, 0, fmt.aprintf(
			"%s (run node tests/css/chrome.mjs)",
			chrome_err,
		)
	}

	chrome_boxes_path := fmt.tprintf("%s%s.json", CHROME_DIR, name)
	data, boxes_err := os.read_entire_file(chrome_boxes_path, context.allocator)
	if boxes_err != nil {
		return result, report, images, 0, "no chrome boxes (run node tests/css/chrome.mjs)"
	}

	expected, parse_err := json.parse(data)
	if parse_err != nil {
		return result, report, images, 0, "chrome boxes don't parse"
	}

	if canvas.w != chrome.w || canvas.h != chrome.h {
		return result, report, images, 0, fmt.aprintf(
			"the canvas is %dx%d px, chrome %dx%d",
			canvas.w,
			canvas.h,
			chrome.w,
			chrome.h,
		)
	}

	marks, diff_image := diff(canvas, chrome)
	defer delete(marks)
	total = canvas.w * canvas.h
	result.off = count_marks(marks, canvas.w, {0, 0, canvas.w, canvas.h})
	result.warnings = frame.warnings
	images = {canvas, chrome, diff_image}

	append(
		&report,
		fmt.aprintf("%d of %d px off, %d in shape", result.pixels, total, result.shape),
	)

	root_rect, _ := render.node_world_rect(frame.root)
	expected_fields := expected.(json.Object)
	chrome_boxes := expected_fields["boxes"].(json.Object)

	inline := make(map[string]bool)
	if inline_names, ok := expected_fields["inline"].(json.Array); ok {
		for inline_name in inline_names {
			inline[inline_name.(json.String)] = true
		}
	}

	box_names := slice.map_keys(chrome_boxes) or_else nil
	slice.sort(box_names)
	for box_name in box_names {
		want, want_ok := box_of(chrome_boxes[box_name])

		if want_ok && is_cell(box_name) {
			cell: [4]int
			for side, k in want {
				cell[k] = int(math.round(side * SCALE))
			}
			result.cells[box_name] = count_marks(marks, canvas.w, cell)
		}

		label := box_name
		node_id := frame.ids[box_name]
		if box_name == "" {
			label = "(frame)"
			node_id = frame.root
		}

		got: [4]f64
		got_ok := false
		if node_id != "" {
			if rect, ok := render.node_world_rect(node_id); ok {
				got = {rect[0] - root_rect[0], rect[1] - root_rect[1], rect[2], rect[3]}
				got_ok = true
			}
		}

		switch {
		case !want_ok && !got_ok:
			continue
		case !want_ok:
			result.boxes[label] = NOT_HIDDEN
			append(&report, fmt.aprintf("box %s: drawn, but chrome hides it", label))
			continue
		case !got_ok && node_id == "" && inline[box_name]:
			// An inline element is a run of its text node, not a layer of its own.
			continue
		case !got_ok:
			result.boxes[label] = NOT_DRAWN
			append(&report, fmt.aprintf("box %s: not drawn; chrome %s", label, fmt_box(want)))
			continue
		}

		delta := 0.0
		for k in 0 ..< 4 {
			delta = max(delta, abs(want[k] - got[k]))
		}
		if delta > BOX_SLACK {
			result.boxes[label] = math.round(delta * 10) / 10
			append(
				&report,
				fmt.aprintf("box %s: chrome %s, canvas %s", label, fmt_box(want), fmt_box(got)),
			)
		}
	}

	if chrome_hits, ok := expected_fields["hits"].(json.Object); ok {
		compare_hits(&frame, chrome_hits, chrome_boxes, root_rect, &result, &report)
	}

	for warning in frame.warnings {
		append(&report, fmt.aprintf("write_html: %s", warning))
	}

	return result, report, images, total, err
}

// Clicks at the fixture's probes: what the app hits, named as its nearest [data-name] layer, should
// be what Chrome's elementFromPoint finds. A miss is recorded as a box "hit x,y".
compare_hits :: proc(
	frame: ^Canvas_Frame,
	chrome_hits, chrome_boxes: json.Object,
	root_rect: [4]f64,
	result: ^Known,
	report: ^[dynamic]string,
) {
	// Only [data-name] layers: Chrome sees no others.
	names := make(map[string]string)
	for name, id in frame.ids {
		if name in chrome_boxes do names[id] = name
	}

	ref, ref_ok := render.node_ref(frame.root)
	if !ref_ok do return
	canvas := &render.state.frames[ref.frame]

	probes := slice.map_keys(chrome_hits) or_else nil
	slice.sort(probes)
	for probe in probes {
		want: Maybe(string)
		if name, is_name := chrome_hits[probe].(json.String); is_name do want = name

		comma := strings.index_byte(probe, ',')
		x, _ := strconv.parse_f64(probe[:comma])
		y, _ := strconv.parse_f64(probe[comma + 1:])
		world_x := root_rect[0] + x - canvas.x
		world_y := root_rect[1] + y - canvas.y

		got: Maybe(string)
		for node_idx := render.leaf_at(canvas, f32(world_x), f32(world_y)); node_idx >= 0; {
			node := &canvas.nodes[node_idx]
			if node_idx == 0 {
				got = ""
				break
			}
			if name, named := names[render.str_get(canvas, node.id)]; named {
				got = name
				break
			}
			node_idx = int(node.parent)
		}

		if got != want {
			label := fmt.aprintf("hit %s", probe)
			result.boxes[label] = HIT_WRONG
			append(
				report,
				fmt.aprintf("%s: chrome hits %s, canvas %s", label, hit_name(want), hit_name(got)),
			)
		}
	}
}

hit_name :: proc(name: Maybe(string)) -> string {
	value, ok := name.?
	if !ok do return "nothing"
	if value == "" do return "the frame"
	return value
}

box_of :: proc(value: json.Value) -> (box: [4]f64, ok: bool) {
	values := value.(json.Array) or_return
	if len(values) != 4 do return box, false

	for entry, i in values {
		#partial switch number in entry {
		case json.Float:
			box[i] = f64(number)
		case json.Integer:
			box[i] = f64(number)
		}
	}

	return box, true
}

fmt_box :: proc(box: [4]f64) -> string {
	return fmt.aprintf("x %v y %v w %v h %v", num(box[0]), num(box[1]), num(box[2]), num(box[3]))
}

num :: proc(value: f64) -> string {
	rounded := math.round(value * 10) / 10
	if rounded == math.floor(rounded) {
		return fmt.aprintf("%d", int(rounded))
	}

	return fmt.aprintf("%.1f", rounded)
}

// shoot draws the frame alone at the top left until nothing more loads or rasterises, then reads
// its pixels back.
shoot :: proc(w, h: int) -> (^Image, bool) {
	MAX_SETTLE_TIME :: 8 * time.Second
	ZOOM_WAIT :: 5 * time.Millisecond

	render.state.css_w = f32(w)
	render.state.css_h = f32(h)
	render.state.pixel_ratio = SCALE
	// Chrome snaps to whole CSS px where the 2x screen is emulated, as in chrome.mjs.
	render.state.edge_density = 1
	render.camera_set_view(0, 0, 1)

	settled := false
	started := time.tick_now()
	for frames := 0;; frames += 1 {
		render.host_poll()
		render.render_begin(true)
		more := render.render_end()

		busy :=
			more ||
			render.pending_loads() > 0 ||
			len(render.host.font_requests) > 0 ||
			len(render.host.file_requests) > 0
		if frames >= 1 && !busy && !render.state.zooming {
			settled = true
			break
		}

		if time.tick_since(started) > MAX_SETTLE_TIME {
			break
		}
		if !more && render.state.zooming {
			time.sleep(ZOOM_WAIT)
		}
	}

	render.host.capture = true
	render.render_begin(true)
	render.render_end()

	captured := new(Image)
	captured.w = int(render.host.pixels_w)
	captured.h = int(render.host.pixels_h)
	captured.pixels = render.host.pixels
	render.host.pixels = nil
	for alpha_at := 3; alpha_at < len(captured.pixels); alpha_at += 4 {
		captured.pixels[alpha_at] = 255
	}

	return captured, settled
}

load_png :: proc(path: string) -> (^Image, string) {
	decoded, err := png.load_from_file(path, {.alpha_add_if_missing})
	if err != nil {
		return nil, fmt.aprintf("can't read %s: %v", path, err)
	}
	if decoded.depth != 8 || decoded.channels != 4 {
		return nil, fmt.aprintf("%s isn't 8-bit RGBA", path)
	}

	result := new(Image)
	result.w = decoded.width
	result.h = decoded.height
	result.pixels = decoded.pixels[:]

	return result, ""
}

// diff finds the pixels where a channel differs by more than TOLERANCE, and those that differ in
// shape, and draws them on a faded copy of a: red the shapes, orange the rest.
diff :: proc(a, b: ^Image) -> (marks: []Diff_Mark, marked: ^Image) {
	marked = new(Image)
	marked.w = a.w
	marked.h = a.h
	marked.pixels = make([]u8, len(a.pixels))
	marks = make([]Diff_Mark, a.w * a.h)

	for channel in 0 ..< 3 {
		mark_shapes(a, b, channel, marks)
	}

	for &mark, at in marks {
		i := at * 4
		for c in 0 ..< 3 {
			gap := abs(int(a.pixels[i + c]) - int(b.pixels[i + c]))
			if gap > TOLERANCE do mark += {.Pixel}
			marked.pixels[i + c] = 128 + a.pixels[i + c] / 2
		}
		marked.pixels[i + 3] = 255

		if .Shape in mark {
			marked.pixels[i] = 255
			marked.pixels[i + 1] = 0
			marked.pixels[i + 2] = 0
		} else if .Pixel in mark {
			marked.pixels[i] = 255
			marked.pixels[i + 1] = 170
			marked.pixels[i + 2] = 60
		}
	}

	return marks, marked
}

Diff_Mark :: bit_set[enum u8 {
	Pixel,
	Shape,
};u8]

// mark_shapes marks where a channel still differs once averaged over the pixels around.
mark_shapes :: proc(a, b: ^Image, channel: int, marks: []Diff_Mark) {
	w := a.w
	h := a.h
	stride := w + 1
	sums := make([]i32, stride * (h + 1))
	defer delete(sums)

	for y in 0 ..< h {
		row: i32
		for x in 0 ..< w {
			i := (y * w + x) * 4 + channel
			row += i32(a.pixels[i]) - i32(b.pixels[i])
			sums[(y + 1) * stride + x + 1] = sums[y * stride + x + 1] + row
		}
	}

	for y in 0 ..< h {
		top := max(y - SHAPE_REACH, 0) * stride
		bottom := min(y + SHAPE_REACH + 1, h) * stride
		for x in 0 ..< w {
			left := max(x - SHAPE_REACH, 0)
			right := min(x + SHAPE_REACH + 1, w)
			sum :=
				sums[bottom + right] - sums[bottom + left] - sums[top + right] + sums[top + left]
			count := i32((bottom - top) / stride * (right - left))
			if abs(sum) > SHAPE_TOLERANCE * count do marks[y * w + x] += {.Shape}
		}
	}
}

// count_marks is how much differs inside a box, in device px.
count_marks :: proc(marks: []Diff_Mark, w: int, box: [4]int) -> Off {
	off: Off
	h := len(marks) / w
	for y in max(box[1], 0) ..< min(box[1] + box[3], h) {
		for x in max(box[0], 0) ..< min(box[0] + box[2], w) {
			mark := marks[y * w + x]
			if .Pixel in mark do off.pixels += 1
			if .Shape in mark do off.shape += 1
		}
	}

	return off
}

is_cell :: proc(name: string) -> bool {
	if !strings.has_prefix(name, CELL_PREFIX) || len(name) == len(CELL_PREFIX) do return false

	for letter in name[len(CELL_PREFIX):] {
		if letter < '0' || letter > '9' do return false
	}

	return true
}

// save_sheet writes canvas, chrome and diff side by side to build/css/out/<name>.png.
save_sheet :: proc(name: string, images: []^Image) -> string {
	GAP :: 16
	BACKGROUND_GRAY :: 136

	sheet_w := -GAP
	sheet_h := 0
	for part in images {
		sheet_w += part.w + GAP
		sheet_h = max(sheet_h, part.h)
	}

	sheet := image.Image {
		width    = sheet_w,
		height   = sheet_h,
		channels = 4,
		depth    = 8,
	}
	resize(&sheet.pixels, sheet_w * sheet_h * 4)
	for i := 0; i < len(sheet.pixels); i += 4 {
		sheet.pixels[i] = BACKGROUND_GRAY
		sheet.pixels[i + 1] = BACKGROUND_GRAY
		sheet.pixels[i + 2] = BACKGROUND_GRAY
		sheet.pixels[i + 3] = 255
	}

	x := 0
	for part in images {
		row_bytes := part.w * 4
		for y in 0 ..< part.h {
			sheet_row := sheet.pixels[((y * sheet_w) + x) * 4:][:row_bytes]
			part_row := part.pixels[y * row_bytes:][:row_bytes]
			copy(sheet_row, part_row)
		}
		x += part.w + GAP
	}

	file_name, _ := strings.replace_all(name, "/", "_")
	out_dir, _ := filepath.clean(OUT_DIR)
	path := fmt.aprintf("%s/%s.png", out_dir, file_name)
	_ = os.make_directory_all(out_dir)
	if err := png.save_to_file(path, &sheet); err != nil {
		fmt.eprintfln("css: can't save %s: %v", path, err)
	}

	return path
}

// --- The baseline: each fixture's known differences from Chrome.

worse :: proc(result, was: Known) -> [dynamic]string {
	problems := make([dynamic]string)

	pixel_limit := was.pixels + pixel_slack(was)
	if result.pixels > pixel_limit {
		append(&problems, fmt.aprintf("%d px off, baseline %d", result.pixels, was.pixels))
	}

	for name, off in result.boxes {
		before, ok := was.boxes[name]
		switch {
		case !ok:
			append(&problems, fmt.aprintf("box %s: newly %s", name, box_off(off)))
		case off < 0 && off != before:
			append(
				&problems,
				fmt.aprintf("box %s: %s, baseline %s", name, box_off(off), box_off(before)),
			)
		case off >= 0 && before >= 0 && off > before + BOX_SLACK:
			append(
				&problems,
				fmt.aprintf("box %s: %s, baseline %s", name, box_off(off), box_off(before)),
			)
		}
	}

	for warning in result.warnings {
		if slice.contains(was.warnings[:], warning) {
			continue
		}

		append(&problems, fmt.aprintf("new write_html warning: %s", warning))
	}

	slice.sort(problems[:])
	return problems
}

improved :: proc(result, was: Known) -> [dynamic]string {
	improvements := make([dynamic]string)

	pixel_floor := was.pixels - pixel_slack(was)
	if result.pixels < pixel_floor do append(&improvements, "fewer px off")

	for name in was.boxes {
		if name not_in result.boxes do append(&improvements, name)
	}

	for warning in was.warnings {
		if !slice.contains(result.warnings[:], warning) {
			append(&improvements, warning)
		}
	}

	return improvements
}

// pixel_slack absorbs antialiasing noise between runs.
pixel_slack :: proc(was: Known) -> int {
	return max(20, was.pixels / 50)
}

box_off :: proc(off: f64) -> string {
	switch off {
	case NOT_DRAWN:
		return "not drawn"
	case NOT_HIDDEN:
		return "drawn, chrome hides it"
	case HIT_WRONG:
		return "hits another layer"
	}

	return fmt.aprintf("%spx off", num(off))
}

read_baseline :: proc() -> map[string]Known {
	baseline := make(map[string]Known)
	data, err := os.read_entire_file(BASELINE, context.allocator)
	if err == .Not_Exist do return baseline
	if err != nil {
		fmt.eprintfln("css: can't read baseline.json: %v", err)
		os.exit(1)
	}

	parsed, parse_err := json.parse(data)
	if parse_err != nil {
		fmt.eprintfln("css: baseline.json doesn't parse: %v", parse_err)
		os.exit(1)
	}

	for name, entry in parsed.(json.Object) {
		fields := entry.(json.Object)
		known: Known

		#partial switch pixels in fields["pixels"] {
		case json.Integer:
			known.pixels = int(pixels)
		case json.Float:
			known.pixels = int(pixels)
		}

		if boxes, ok := fields["boxes"].(json.Object); ok {
			for box, off in boxes {
				#partial switch value in off {
				case json.String:
					missing: f64 = NOT_HIDDEN
					if value == "not drawn" do missing = NOT_DRAWN
					if value == "hits another layer" do missing = HIT_WRONG
					known.boxes[box] = missing
				case json.Integer:
					known.boxes[box] = f64(value)
				case json.Float:
					known.boxes[box] = f64(value)
				}
			}
		}

		if warnings, ok := fields["warnings"].(json.Array); ok {
			for warning in warnings {
				append(&known.warnings, warning.(json.String))
			}
		}

		baseline[name] = known
	}

	return baseline
}

write_baseline :: proc(baseline: map[string]Known) {
	builder := strings.builder_make()
	strings.write_string(&builder, "{\n")

	names, _ := slice.map_keys(baseline)
	slice.sort(names)
	for name, i in names {
		known := baseline[name]
		fmt.sbprintf(&builder, "\t%s: {{\n\t\t\"pixels\": %d", quote(name), known.pixels)

		if len(known.boxes) > 0 {
			strings.write_string(&builder, ",\n\t\t\"boxes\": {\n")
			boxes, _ := slice.map_keys(known.boxes)
			slice.sort(boxes)
			for box, j in boxes {
				off := known.boxes[box]
				value: string
				if off < 0 {
					value = quote(box_off(off))
				} else {
					value = num(off)
				}

				separator := ""
				if j + 1 < len(boxes) {
					separator = ","
				}
				fmt.sbprintf(&builder, "\t\t\t%s: %s%s\n", quote(box), value, separator)
			}
			strings.write_string(&builder, "\t\t}")
		}

		if len(known.warnings) > 0 {
			strings.write_string(&builder, ",\n\t\t\"warnings\": [\n")
			for warning, j in known.warnings {
				separator := ""
				if j + 1 < len(known.warnings) {
					separator = ","
				}
				fmt.sbprintf(&builder, "\t\t\t%s%s\n", quote(warning), separator)
			}
			strings.write_string(&builder, "\t\t]")
		}

		separator := ""
		if i + 1 < len(names) {
			separator = ","
		}
		fmt.sbprintf(&builder, "\n\t}}%s\n", separator)
	}
	strings.write_string(&builder, "}\n")

	// Whole or not at all.
	PART :: BASELINE + ".part"
	baseline_bytes := transmute([]u8)strings.to_string(builder)
	err := os.write_entire_file(PART, baseline_bytes)
	if err == nil do err = os.rename(PART, BASELINE)
	if err != nil {
		_ = os.remove(PART)
		fmt.eprintfln("css: can't write baseline.json: %v", err)
		os.exit(1)
	}
}

quote :: proc(text: string) -> string {
	data, _ := json.marshal(text)
	return string(data)
}
