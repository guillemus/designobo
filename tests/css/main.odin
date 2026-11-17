package css

import d "../../src/design"
import r "../../src/render"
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
import sdl "vendor:sdl3"

// The CSS test: every fixture (layout/, paint/, text/, elements/: HTML as an agent writes it into
// a frame, starting with the frame's size as <!-- 360x160 -->) drawn two ways and compared:
//   - through the product: create_frame and write_html in the design engine, the JSON the
//     library keeps, loaded and drawn by the app's renderer on Metal, at 2x;
//   - by Chrome (chrome.mjs, cached in build/css/chrome), as plain HTML and CSS.
// It compares the layout box of the frame and of every [data-name] element (within half a px)
// and the pixels. baseline.json records each fixture's known differences, so a fixture fails when
// it gets worse than its baseline, or is new; -update records the current results. Images
// (canvas | chrome | diff) of the failures, of every fixture with -keep, go to build/css/out.
//
//	mise run css [-- prefix...] [-update] [-keep]

HERE :: #directory
ROOT :: HERE + "/../.."
CHROME_DIR :: ROOT + "/build/css/chrome/"
OUT_DIR :: ROOT + "/build/css/out/"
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

Known :: struct {
	pixels:   int,
	boxes:    map[string]f64,
	warnings: [dynamic]string,
}

main :: proc() {
	update, keep := false, false
	prefixes := make([dynamic]string)
	for a in os.args[1:] {
		switch a {
		case "-update":
			update = true
		case "-keep":
			keep = true
		case:
			append(&prefixes, a)
		}
	}
	fixtures := list_fixtures(prefixes[:])
	if len(fixtures) == 0 {
		fmt.eprintln("css: no fixture matches")
		os.exit(1)
	}
	baseline := read_baseline()
	gpu_init()

	start := time.now()
	failed, fresh := 0, 0
	results := make(map[string]Known)
	for name, i in fixtures {
		res, report, images, total, err := draw_fixture(name)
		status := "ok"
		problems := make([dynamic]string)
		if err != "" {
			append(&problems, err)
		} else {
			results[name] = res
			if was, ok := baseline[name]; ok {
				problems = worse(res, was)
				if len(improved(res, was)) > 0 do status = "ok+"
			} else {
				append(&problems, "not in baseline.json: run with -update to record it")
			}
		}
		if len(problems) > 0 && update do status = "new"
		if len(problems) > 0 && !update do status = "FAIL"
		if status == "FAIL" do failed += 1
		if status == "new" do fresh += 1
		detail := ""
		if total > 0 {
			detail = fmt.tprintf("%5.2f%% px off", 100 * f64(res.pixels) / f64(total))
			if n := len(res.boxes); n > 0 do detail = fmt.tprintf("%s, %d box(es) off", detail, n)
		}
		fmt.printfln(
			"[%2d/%d %4.1fs] %-4s %-34s %s",
			i + 1,
			len(fixtures),
			time.duration_seconds(time.since(start)),
			status,
			name,
			detail,
		)
		if status == "FAIL" {
			for p in problems do fmt.printfln("      %s", p)
			for line in report do fmt.printfln("      . %s", line)
		}
		if (status == "FAIL" || keep) && images[0] != nil {
			path := save_sheet(name, images[:])
			if status == "FAIL" do fmt.printfln("      images: %s", path)
		}
	}
	if update {
		next := make(map[string]Known)
		for k, v in baseline do next[k] = v
		for k, v in results do next[k] = v
		write_baseline(next)
		fmt.printfln("baseline.json updated (%d new or changed)", fresh)
	}
	fmt.printfln("%d fixtures in %.1fs, %d failed", len(fixtures), time.duration_seconds(time.since(start)), failed)
	os.exit(failed > 0 ? 1 : 0)
}

list_fixtures :: proc(prefixes: []string) -> []string {
	out := make([dynamic]string)
	for group in ([]string{"layout", "paint", "text", "elements"}) {
		files, err := os.read_all_directory_by_path(fmt.tprintf("%s/%s", HERE, group), context.allocator)
		if err != nil do continue
		for f in files {
			if !strings.has_suffix(f.name, ".html") do continue
			name := fmt.aprintf("%s/%s", group, strings.trim_suffix(f.name, ".html"))
			picked := len(prefixes) == 0
			for p in prefixes do if strings.has_prefix(name, p) do picked = true
			if picked do append(&out, name)
		}
	}
	slice.sort(out[:])
	return out[:]
}

// --- Drawing with the app's renderer, offscreen.

gpu_init :: proc() {
	if !sdl.Init({.VIDEO}) do die("SDL_Init")
	window := sdl.CreateWindow("css", 64, 64, {.HIDDEN, .HIGH_PIXEL_DENSITY})
	if window == nil do die("SDL_CreateWindow")
	dev := sdl.CreateGPUDevice({.MSL}, false, nil)
	if dev == nil do die("SDL_CreateGPUDevice")
	if !sdl.ClaimWindowForGPUDevice(dev, window) do die("SDL_ClaimWindowForGPUDevice")
	r.host_init(dev, window, sdl.GetGPUSwapchainTextureFormat(dev, window), FONTS)
	r.host.hidden = true
	r.host.image_source = proc(url: string) -> []u8 {
		if !strings.has_prefix(url, "/assets/") do return nil
		data, err := os.read_entire_file(fmt.tprintf("%s%s", HERE, url), context.allocator)
		return err == nil ? data : nil
	}
	if !r.renderer_init(64, 64, SCALE) {
		fmt.eprintln("css: the renderer failed to start")
		os.exit(1)
	}
	r.st.options = {.Hide_Labels, .Hide_Highlights, .Readonly}
	r.st.background = {255, 255, 255, 255}
}

die :: proc(what: string) -> ! {
	fmt.eprintfln("css: %s failed: %s", what, sdl.GetError())
	os.exit(1)
}

// A fixture as the canvas gets it: a frame of the size, the HTML written into its root, and the
// document the library keeps, loaded and expanded as the canvas draws it.
Canvas_Frame :: struct {
	doc:      d.Document,
	root:     string,
	// ids maps each layer name to its node id; the outermost when a name repeats (a text element
	// with a background is a box around a text node of the same name).
	ids:      map[string]string,
	warnings: [dynamic]string,
}

canvas_frame :: proc(html: string, w, h: int) -> (f: Canvas_Frame, err: string) {
	styles := make(d.Styles)
	styles["width"] = fmt.aprintf("%dpx", w)
	styles["height"] = fmt.aprintf("%dpx", h)
	doc: d.Document
	doc, _, err = d.new_document(1, "Frame", styles)
	if err != "" do return
	result: d.Write_Result
	doc, result, err = d.insert_html(doc, d.Into{parent_id = doc.root.id}, html, nil)
	if err != "" do return f, fmt.aprintf("write_html: %s", err)
	// Through the library's form, as the app draws it.
	stored: d.Stored_Frame
	if stored, err = d.store_frame(doc, nil); err != "" do return
	loaded, lerr := d.load_stored(stored, nil)
	if lerr != "" do return f, lerr
	f.doc = d.expand_state(loaded, "", nil)
	f.root = loaded.root.id
	for w in result.warnings do append(&f.warnings, d.warning_string(w))
	for v in d.all_nodes(loaded.root) {
		b := d.base_of(v.node)
		if b.id == f.root || b.name == "" || b.name in f.ids do continue
		f.ids[b.name] = b.id
	}
	return
}

Image :: struct {
	px:   []u8, // RGBA
	w, h: int,
}

draw_fixture :: proc(
	name: string,
) -> (
	res: Known,
	report: [dynamic]string,
	images: [3]^Image,
	total: int,
	err: string,
) {
	src, rerr := os.read_entire_file(fmt.tprintf("%s/%s.html", HERE, name), context.allocator)
	if rerr != nil do return res, report, images, 0, fmt.aprintf("can't read the fixture: %v", rerr)
	html := string(src)
	if !strings.has_prefix(html, "<!--") do return res, report, images, 0, "start the fixture with its frame size, as <!-- 360x160 -->"
	end := strings.index(html, "-->")
	size := strings.trim_space(html[4:end])
	x := strings.index_byte(size, 'x')
	w, _ := strconv.parse_int(size[:x])
	h, _ := strconv.parse_int(size[x + 1:])
	html = strings.trim_left_space(html[end + 3:])

	frame, ferr := canvas_frame(html, w, h)
	if ferr != "" do return res, report, images, 0, ferr
	r.put_frame(frame.doc, r.Frame_Root{id = frame.root, name = "Frame"})
	canvas, settled := shoot(w, h)
	if !settled do append(&report, "the canvas never went idle")

	chrome, cerr := load_png(fmt.tprintf("%s%s.png", CHROME_DIR, name))
	if cerr != "" do return res, report, images, 0, fmt.aprintf("%s (run node tests/css/chrome.mjs)", cerr)
	data, jerr := os.read_entire_file(fmt.tprintf("%s%s.json", CHROME_DIR, name), context.allocator)
	if jerr != nil do return res, report, images, 0, "no chrome boxes (run node tests/css/chrome.mjs)"
	expected, perr := json.parse(data)
	if perr != nil do return res, report, images, 0, "chrome boxes don't parse"
	if canvas.w != chrome.w || canvas.h != chrome.h {
		return res, report, images, 0, fmt.aprintf(
			"the canvas is %dx%d px, chrome %dx%d",
			canvas.w,
			canvas.h,
			chrome.w,
			chrome.h,
		)
	}

	over, diff_image := diff(canvas, chrome)
	total = canvas.w * canvas.h
	res.pixels = over
	res.warnings = frame.warnings
	images = {canvas, chrome, diff_image}
	append(&report, fmt.aprintf("%d of %d px off (%.2f%%)", over, total, 100 * f64(over) / f64(total)))

	root_rect, _ := r.node_world_rect(frame.root)
	obj := expected.(json.Object)
	boxes := obj["boxes"].(json.Object)
	inline := make(map[string]bool)
	if arr, ok := obj["inline"].(json.Array); ok do for v in arr do inline[v.(json.String)] = true
	names := slice.map_keys(boxes) or_else nil
	slice.sort(names)
	for n in names {
		want, want_ok := box_of(boxes[n])
		label, id := n, frame.ids[n]
		if n == "" do label, id = "(frame)", frame.root
		got: [4]f64
		got_ok := false
		if id != "" {
			if rect, ok := r.node_world_rect(id); ok {
				got = {rect[0] - root_rect[0], rect[1] - root_rect[1], rect[2], rect[3]}
				got_ok = true
			}
		}
		switch {
		case !want_ok && !got_ok:
			continue
		case !want_ok:
			res.boxes[label] = NOT_HIDDEN
			append(&report, fmt.aprintf("box %s: drawn, but chrome hides it", label))
			continue
		case !got_ok && id == "" && inline[n]:
			// An inline element is a run of its text node, not a layer of its own.
			continue
		case !got_ok:
			res.boxes[label] = NOT_DRAWN
			append(&report, fmt.aprintf("box %s: not drawn; chrome %s", label, fmt_box(want)))
			continue
		}
		delta := 0.0
		for k in 0 ..< 4 do delta = max(delta, abs(want[k] - got[k]))
		if delta > BOX_SLACK {
			res.boxes[label] = math.round(delta * 10) / 10
			append(&report, fmt.aprintf("box %s: chrome %s, canvas %s", label, fmt_box(want), fmt_box(got)))
		}
	}
	for w in frame.warnings do append(&report, fmt.aprintf("write_html: %s", w))
	return
}

box_of :: proc(v: json.Value) -> (b: [4]f64, ok: bool) {
	arr := v.(json.Array) or_return
	if len(arr) != 4 do return
	for x, i in arr {
		#partial switch n in x {
		case json.Float:
			b[i] = f64(n)
		case json.Integer:
			b[i] = f64(n)
		}
	}
	return b, true
}

fmt_box :: proc(b: [4]f64) -> string {
	return fmt.aprintf("x %v y %v w %v h %v", num(b[0]), num(b[1]), num(b[2]), num(b[3]))
}

num :: proc(v: f64) -> string {
	v := math.round(v * 10) / 10
	if v == math.floor(v) do return fmt.aprintf("%d", int(v))
	return fmt.aprintf("%.1f", v)
}

// shoot draws the frame alone at the top left until nothing more loads or rasterises, then reads
// its pixels back.
shoot :: proc(w, h: int) -> (img: ^Image, settled: bool) {
	r.st.css_w, r.st.css_h, r.st.dpr = f32(w), f32(h), SCALE
	r.camera_set_view(0, 0, 1)
	deadline := time.tick_now()
	for frames := 0;; frames += 1 {
		r.host_poll()
		r.render_begin(true)
		more := r.render_end()
		busy :=
			more ||
			r.pending_loads() > 0 ||
			len(r.host.font_requests) > 0 ||
			len(r.host.file_requests) > 0 ||
			len(r.host.image_requests) > 0
		if frames >= 1 && !busy && !r.st.zooming {
			settled = true
			break
		}
		if time.tick_since(deadline) > 8 * time.Second do break
		if !more && r.st.zooming do time.sleep(5 * time.Millisecond)
	}
	r.host.capture = true
	r.render_begin(true)
	r.render_end()
	img = new(Image)
	img.w, img.h = int(r.host.pixels_w), int(r.host.pixels_h)
	img.px = r.host.pixels
	r.host.pixels = nil
	for i := 3; i < len(img.px); i += 4 do img.px[i] = 255
	return
}

load_png :: proc(path: string) -> (^Image, string) {
	loaded, err := png.load_from_file(path, {.alpha_add_if_missing})
	if err != nil do return nil, fmt.aprintf("can't read %s: %v", path, err)
	if loaded.depth != 8 || loaded.channels != 4 do return nil, fmt.aprintf("%s isn't 8-bit RGBA", path)
	img := new(Image)
	img.w, img.h = loaded.width, loaded.height
	img.px = loaded.pixels[:]
	return img, ""
}

// diff counts the pixels where a channel differs by more than TOLERANCE, and draws them red on a
// faded copy of a.
diff :: proc(a, b: ^Image) -> (over: int, out: ^Image) {
	out = new(Image)
	out.w, out.h = a.w, a.h
	out.px = make([]u8, len(a.px))
	for i := 0; i < len(a.px); i += 4 {
		dmax := 0
		for c in 0 ..< 4 do dmax = max(dmax, abs(int(a.px[i + c]) - int(b.px[i + c])))
		if dmax > TOLERANCE {
			over += 1
			out.px[i], out.px[i + 1], out.px[i + 2], out.px[i + 3] = 255, 0, 0, 255
		} else {
			for c in 0 ..< 3 do out.px[i + c] = 128 + a.px[i + c] / 2
			out.px[i + 3] = 255
		}
	}
	return
}

// save_sheet writes canvas, chrome and diff side by side to build/css/out/<name>.png.
save_sheet :: proc(name: string, images: []^Image) -> string {
	GAP :: 16
	w, h := -GAP, 0
	for img in images {
		w += img.w + GAP
		h = max(h, img.h)
	}
	sheet := image.Image {
		width    = w,
		height   = h,
		channels = 4,
		depth    = 8,
	}
	resize(&sheet.pixels, w * h * 4)
	for i := 0; i < len(sheet.pixels); i += 4 do sheet.pixels[i], sheet.pixels[i + 1], sheet.pixels[i + 2], sheet.pixels[i + 3] = 136, 136, 136, 255
	x := 0
	for img in images {
		for y in 0 ..< img.h do copy(sheet.pixels[((y * w) + x) * 4:][:img.w * 4], img.px[y * img.w * 4:][:img.w * 4])
		x += img.w + GAP
	}
	file, _ := strings.replace_all(name, "/", "_")
	dir, _ := filepath.clean(OUT_DIR)
	path := fmt.aprintf("%s/%s.png", dir, file)
	_ = os.make_directory_all(dir)
	if err := png.save_to_file(path, &sheet); err != nil do fmt.eprintfln("css: can't save %s: %v", path, err)
	return path
}

// --- The baseline: each fixture's known differences from Chrome.

worse :: proc(res, was: Known) -> [dynamic]string {
	out := make([dynamic]string)
	if res.pixels > was.pixels + pixel_slack(was) do append(&out, fmt.aprintf("%d px off, baseline %d", res.pixels, was.pixels))
	for name, off in res.boxes {
		before, ok := was.boxes[name]
		switch {
		case !ok:
			append(&out, fmt.aprintf("box %s: newly %s", name, box_off(off)))
		case off < 0 && off != before:
			append(&out, fmt.aprintf("box %s: %s, baseline %s", name, box_off(off), box_off(before)))
		case off >= 0 && before >= 0 && off > before + BOX_SLACK:
			append(&out, fmt.aprintf("box %s: %s, baseline %s", name, box_off(off), box_off(before)))
		}
	}
	for w in res.warnings do if !slice.contains(was.warnings[:], w) do append(&out, fmt.aprintf("new write_html warning: %s", w))
	slice.sort(out[:])
	return out
}

improved :: proc(res, was: Known) -> [dynamic]string {
	out := make([dynamic]string)
	if res.pixels < was.pixels - pixel_slack(was) do append(&out, "fewer px off")
	for name in was.boxes do if name not_in res.boxes do append(&out, name)
	for w in was.warnings do if !slice.contains(res.warnings[:], w) do append(&out, w)
	return out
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
	}
	return fmt.aprintf("%spx off", num(off))
}

read_baseline :: proc() -> map[string]Known {
	out := make(map[string]Known)
	data, err := os.read_entire_file(BASELINE, context.allocator)
	if err != nil do return out
	v, perr := json.parse(data)
	if perr != nil {
		fmt.eprintfln("css: baseline.json doesn't parse: %v", perr)
		os.exit(1)
	}
	for name, entry in v.(json.Object) {
		o := entry.(json.Object)
		k: Known
		#partial switch p in o["pixels"] {
		case json.Integer:
			k.pixels = int(p)
		case json.Float:
			k.pixels = int(p)
		}
		if boxes, ok := o["boxes"].(json.Object); ok {
			for box, off in boxes {
				#partial switch x in off {
				case json.String:
					k.boxes[box] = x == "not drawn" ? NOT_DRAWN : NOT_HIDDEN
				case json.Integer:
					k.boxes[box] = f64(x)
				case json.Float:
					k.boxes[box] = f64(x)
				}
			}
		}
		if ws, ok := o["warnings"].(json.Array); ok do for w in ws do append(&k.warnings, w.(json.String))
		out[name] = k
	}
	return out
}

write_baseline :: proc(baseline: map[string]Known) {
	b := strings.builder_make()
	strings.write_string(&b, "{\n")
	names, _ := slice.map_keys(baseline)
	slice.sort(names)
	for name, i in names {
		k := baseline[name]
		fmt.sbprintf(&b, "\t%s: {{\n\t\t\"pixels\": %d", quote(name), k.pixels)
		if len(k.boxes) > 0 {
			strings.write_string(&b, ",\n\t\t\"boxes\": {\n")
			boxes, _ := slice.map_keys(k.boxes)
			slice.sort(boxes)
			for box, j in boxes {
				off := k.boxes[box]
				value := off < 0 ? quote(box_off(off)) : num(off)
				fmt.sbprintf(&b, "\t\t\t%s: %s%s\n", quote(box), value, j + 1 < len(boxes) ? "," : "")
			}
			strings.write_string(&b, "\t\t}")
		}
		if len(k.warnings) > 0 {
			strings.write_string(&b, ",\n\t\t\"warnings\": [\n")
			for w, j in k.warnings do fmt.sbprintf(&b, "\t\t\t%s%s\n", quote(w), j + 1 < len(k.warnings) ? "," : "")
			strings.write_string(&b, "\t\t]")
		}
		fmt.sbprintf(&b, "\n\t}}%s\n", i + 1 < len(names) ? "," : "")
	}
	strings.write_string(&b, "}\n")
	if err := os.write_entire_file(BASELINE, transmute([]u8)strings.to_string(b)); err != nil {
		fmt.eprintfln("css: can't write baseline.json: %v", err)
	}
}

quote :: proc(s: string) -> string {
	data, _ := json.marshal(s)
	return string(data)
}
