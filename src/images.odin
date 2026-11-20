package designobo

import ar "arena"
import "base:intrinsics"
import "core:crypto/hash"
import "core:encoding/hex"
import "core:fmt"
import "core:math"
import "core:mem/virtual"
import "core:net"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "db"
import d "design"
import r "render"
import "theme"
import "ui"
import sdl "vendor:sdl3"

IMAGE_MAX_SIDE :: 1600.0
IMAGE_GAP :: 40.0

store_image :: proc(bytes: []u8) -> (url: string, w, h: f64, ok: bool) {
	pw, ph, density := r.image_size(bytes) or_return
	sum := hash.hash_bytes(.SHA256, bytes, context.temp_allocator)
	sha := string(hex.encode(sum, context.temp_allocator))

	db.put_image(sha, bytes)
	url = strings.concatenate({"image:", sha}, context.temp_allocator)
	w, h = f64(pw) / f64(density), f64(ph) / f64(density)
	if max(w, h) <= IMAGE_MAX_SIDE do return url, w, h, true

	scale := IMAGE_MAX_SIDE / max(w, h)
	return url, max(1, math.round(w * scale)), max(1, math.round(h * scale)), true
}

image_frame_styles :: proc(url: string, w, h: f64) -> d.Styles {
	s := make(d.Styles)
	s["width"] = d.css_px(w)
	s["height"] = d.css_px(h)
	s["background-image"] = strings.concatenate({`url("`, url, `")`})
	s["background-size"] = "cover"
	s["background-position"] = "center"
	return s
}

image_name :: proc(path: string) -> string {
	name := filepath.stem(filepath.base(path))
	return name != "" ? name : "Image"
}

is_image_frame :: proc(f: ^Design) -> bool {
	if f == nil || f.read != .Read || f.doc.root == nil || len(f.doc.root.children) > 0 do return false
	fill, ok := f.doc.root.fill.(d.Image_Fill)
	return ok && strings.has_prefix(fill.src, "image:")
}


Image_In :: struct {
	name:  string,
	bytes: []u8,
}

Stored_Image :: struct {
	name, url: string,
	w, h:      f64,
}

store_images :: proc(items: []Image_In) -> [dynamic]Stored_Image {
	out := make([dynamic]Stored_Image, frame_alloc())
	for it in items {
		url, w, h, ok := store_image(it.bytes)
		if !ok {
			toast(tprintf("%s isn't an image", it.name))
			continue
		}
		append(&out, Stored_Image{strings.clone(it.name, design_alloc()), strings.clone(url, design_alloc()), w, h})
	}
	return out
}

place_images :: proc(items: []Image_In, at: [2]f64, at_pointer := true) {
	if app.designs == nil || app.page == 0 do return

	end_text_edit()
	imgs := store_images(items)
	if len(imgs) == 0 do return

	total := -IMAGE_GAP
	for im in imgs do total += im.w + IMAGE_GAP
	x := at_pointer ? at.x : at.x - total / 2

	picked := make([dynamic]string, frame_alloc())
	tx_begin()

	for im in imgs {
		context.allocator = design_alloc()
		f, err := new_design(
			app.designs,
			app.page,
			im.name,
			math.round(x),
			math.round(at_pointer ? at.y : at.y - im.h / 2),
			image_frame_styles(im.url, im.w, im.h),
		)
		x += im.w + IMAGE_GAP

		if err != "" {
			toast(err)
			continue
		}

		tx_made(f.id)
		append(&picked, frame_key(f.id))
	}

	tx_commit()
	if len(picked) > 0 do select_only(..picked[:])
}

place_images_in_frame :: proc(f: ^Design, items: []Image_In) {
	end_text_edit()
	imgs := store_images(items)
	if len(imgs) == 0 do return

	fw, fh := d.frame_size(f.doc).w, d.frame_size(f.doc).h

	picked := make([dynamic]string, frame_alloc())
	tx_begin()

	if editing(f.id) != nil {
		context.allocator = design_alloc()
		for im in imgs {
			scale := min(1, fw / im.w, fh / im.h)
			w, h := math.round(im.w * scale), math.round(im.h * scale)

			html := strings.clone(
				tprintf(
					`<img data-name="%s" src="%s" style="position: absolute; left: %s; top: %s; width: %s; height: %s; object-fit: cover">`,
					d.escape_attr(im.name),
					im.url,
					d.css_px(math.round((fw - w) / 2)),
					d.css_px(math.round((fh - h) / 2)),
					d.css_px(w),
					d.css_px(h),
				),
			)

			doc, res, err := d.insert_html(f.doc, d.Into{parent_id = f.doc.root.id}, html, &app.designs.lib)
			if !edited(f, doc, err) do break
			for id in res.ids do append(&picked, strings.clone(id, frame_alloc()))
		}
	}

	tx_commit()
	if len(picked) > 0 do select_only(..picked[:])
}

read_image_files :: proc(paths: []string) -> [dynamic]Image_In {
	out := make([dynamic]Image_In, frame_alloc())

	for p in paths {
		bytes, err := os.read_entire_file(p, frame_alloc())
		if err != nil {
			toast(tprintf("Can't read %s", filepath.base(p)))
			continue
		}

		append(&out, Image_In{image_name(p), bytes})
	}

	return out
}

take_drops :: proc() {
	defer {
		for s in plat.drops do delete(s)
		clear(&plat.drops)
	}

	if len(plat.drops) == 0 || app.bare || dlg.kind != .None || app.screen == .Welcome do return

	images := make([dynamic]string, frame_alloc())
	installed := make([dynamic]string, frame_alloc())

	for p in plat.drops {
		if strings.has_prefix(p, "designobo://") {
			open_link(p)
			continue
		}
		if !is_font_path(p) {
			append(&images, p)
			continue
		}

		bytes, err := os.read_entire_file(p, frame_alloc())
		if err != nil {
			toast(tprintf("Can't read %s", filepath.base(p)))
			continue
		}

		family, ierr := install_font(bytes)
		if ierr != "" {
			toast(tprintf("%s %s", filepath.base(p), ierr))
			continue
		}

		append(&installed, family)
	}

	if len(installed) > 0 {
		for f in installed do r.font_family_arrived(f)
		toast(tprintf("Installed %s", strings.join(installed[:], ", ", frame_alloc())))
		if app.screen == .Editor do reload_page()
	}

	if len(images) > 0 && app.screen == .Editor do place_images(read_image_files(images[:])[:], world_at(plat.drop_at))
}

canvas_center :: proc() -> [2]f64 {
	c := canvas_rect()
	return world_at({c.x + c.w / 2, c.y + c.h / 2})
}

paste_point :: proc() -> (at: [2]f64, at_pointer: bool) {
	c := canvas_rect()
	m := plat.mouse
	if m.x >= c.x && m.x < c.x + c.w && m.y >= c.y && m.y < c.y + c.h do return world_at(m), true
	return canvas_center(), false
}

IMAGE_MIMES :: [?]cstring{"image/png", "image/tiff", "image/jpeg", "image/gif", "image/webp", "image/heic"}

clipboard_image :: proc() -> []u8 {
	for mime in IMAGE_MIMES {
		if !sdl.HasClipboardData(mime) do continue
		n: uint
		p := sdl.GetClipboardData(mime, &n)
		if p == nil do continue

		out := make([]u8, int(n), frame_alloc())
		copy(out, ([^]u8)(p)[:n])
		sdl.free(p)
		if len(out) > 0 do return out
	}
	return nil
}

@(objc_class = "NSObject")
NS_Object :: struct {
	using _: intrinsics.objc_object,
}

@(objc_class = "NSString")
NS_String :: struct {
	using _: NS_Object,
}

@(objc_class = "NSPasteboard")
NS_Pasteboard :: struct {
	using _: NS_Object,
}

@(objc_class = "NSAutoreleasePool")
NS_Autorelease_Pool :: struct {
	using _: NS_Object,
}

ns_string :: proc(s: string) -> ^NS_Object {
	return intrinsics.objc_send(
		^NS_Object,
		NS_String,
		"stringWithUTF8String:",
		strings.clone_to_cstring(s, context.temp_allocator),
	)
}

clipboard_files :: proc() -> [dynamic]string {
	out := make([dynamic]string, frame_alloc())

	pool := intrinsics.objc_send(^NS_Object, NS_Autorelease_Pool, "new")
	defer intrinsics.objc_send(nil, pool, "drain")
	pb := intrinsics.objc_send(^NS_Object, NS_Pasteboard, "generalPasteboard")

	if pb == nil do return out
	items := intrinsics.objc_send(^NS_Object, pb, "pasteboardItems")
	if items == nil do return out

	kind := ns_string("public.file-url")
	n := intrinsics.objc_send(uint, items, "count")

	for i in 0 ..< n {
		item := intrinsics.objc_send(^NS_Object, items, "objectAtIndex:", i)
		s := intrinsics.objc_send(^NS_Object, item, "stringForType:", kind)
		if s == nil do continue

		url := string(intrinsics.objc_send(cstring, s, "UTF8String"))
		if !strings.has_prefix(url, "file://") do continue
		path, ok := net.percent_decode(strings.trim_prefix(url, "file://"), frame_alloc())
		path = strings.trim_suffix(path, "/")
		if ok do append(&out, path)
	}
	return out
}

Clip_Frame :: struct {
	id:     i64,
	rev:    i64,
	name:   string,
	x, y:   f64,
	w, h:   f64,
	stored: d.Stored_Frame,
}

Clip :: struct {
	arena:  virtual.Arena,
	text:   string,
	page:   i64,
	frames: [dynamic]Clip_Frame,
	pastes: int,
}

clip: Clip

copy_selection :: proc() -> [dynamic]i64 {
	ids := make([dynamic]i64, frame_alloc())
	if app.designs == nil do return ids
	end_text_edit()

	if len(app.selection) == 0 {
		copy_page_reference()
		return ids
	}

	ref := design_reference(app.selection[:])
	if ref == "" do return ids

	for g in group_by_frame(app.selection[:]) {
		whole := false
		for id in g.nodes do if is_root(id) do whole = true
		f := find_design(app.designs, g.frame)
		if whole && f != nil && read_design(app.designs, f) do append(&ids, f.id)
	}

	a := ar.reset(&clip.arena)
	clip.frames = make([dynamic]Clip_Frame, a)
	clip.page, clip.pastes = app.page, 0

	for id in ids {
		f := find_design(app.designs, id)
		st := clone_stored(f.stored, a)
		size := d.frame_size(f.doc)
		append(&clip.frames, Clip_Frame{f.id, f.rev, strings.clone(f.name, a), f.x, f.y, size.w, size.h, st})
	}

	clip.text = strings.clone(ref, a)
	clipboard_set(clip.text)
	return ids
}

copy_page_reference :: proc() {
	if app.page == 0 do return
	b := strings.builder_make(frame_alloc())
	fmt.sbprintf(&b, "designobo project: %d", app.project.id)
	for p in app.pages do if p.id == app.page && p.name != "" do fmt.sbprintf(&b, "\npage: %s", p.name)
	clipboard_set(strings.to_string(b))
}

design_reference :: proc(sel: []string) -> string {
	ids := make([dynamic]string, frame_alloc())
	for id in sel do if find_design(app.designs, frame_of_node(id)) != nil do append(&ids, id)
	if len(ids) == 0 do return ""

	b := strings.builder_make(frame_alloc())
	fmt.sbprintf(&b, "designobo project: %d\n", app.project.id)
	for p in app.pages do if p.id == app.page && p.name != "" do fmt.sbprintf(&b, "page: %s\n", p.name)

	if len(ids) == 1 {
		id := ids[0]
		f := find_design(app.designs, frame_of_node(id))
		fmt.sbprintf(&b, "frame: %s\nframe id: %d", f.name, f.id)
		if !is_root(id) {
			name, kind := layer_ref(f, id)
			fmt.sbprintf(&b, "\nnode id: %s\nlayer: %s\ntype: %s", id, name, kind)
		}
		return strings.to_string(b)
	}

	strings.write_string(&b, "layers:")
	for id in ids {
		f := find_design(app.designs, frame_of_node(id))
		if is_root(id) {
			fmt.sbprintf(&b, "\n- %s (frame, id %d)", f.name, f.id)
		} else {
			name, kind := layer_ref(f, id)
			fmt.sbprintf(&b, "\n- %s (%s, id %s, in frame %s)", name, kind, id, f.name)
		}
	}
	return strings.to_string(b)
}

layer_ref :: proc(f: ^Design, id: string) -> (name, kind: string) {
	name, kind = id, "layer"
	if !read_design(app.designs, f) do return
	n := node_of(f, id)
	if n == nil do return
	if nm := d.base_of(n).name; nm != "" do name = nm
	kind = d.type_of(n)
	return
}

copied_at: [2]f32
copied_t: f64 = -1

show_copied :: proc() {
	if contains(canvas_rect(), plat.mouse) && !ui.over_ui() {
		copied_at = plat.mouse
	} else if len(app.selection) > 0 {
		b, _ := r.node_world_rect(app.selection[len(app.selection) - 1])
		copied_at = screen_of(b[0], b[1] + b[3])
	} else {
		return
	}
	copied_t = ui.t
}

draw_copied :: proc() {
	if copied_t < 0 do return
	age := ui.t - copied_t
	if age > 0.7 do return
	wake_in(0.016)
	k := f32(clamp((0.7 - age) / 0.1, 0, 1))
	if ui.open(
		{
			dir = .Row,
			float = {to = .Rect, rect = {copied_at.x + 12, copied_at.y + 12, 0, 0}, z = 350},
			height = ui.fixed(28),
			padding = {left = 8, right = 10},
			gap = 6,
			align = .Center,
			radius = 7,
			fill = ui.fade(theme.SURFACE_RAISED, k),
			line = ui.fade(theme.LINE, k),
			shadow = {{0, 6}, 16, ui.fade(ui.shade(theme.BLACK, 90), k)},
			passive = true,
		},
	) {
		ui.icon(.Check, ui.fade(theme.INK, k), 14)
		ui.label("Copied", {variant = .Label, color = ui.fade(theme.INK, k)})
	}
}

cut_selection :: proc() {
	ids := copy_selection()
	if len(ids) == 0 do return

	tx_begin()
	for id in ids do remove_design(id)
	clear_selection()
	tx_commit()
}

paste :: proc() {
	if app.designs == nil || app.page == 0 do return

	if files := clipboard_files(); len(files) > 0 {
		paste_images(read_image_files(files[:])[:])
		return
	}

	if len(clip.frames) > 0 && clipboard_get(frame_alloc()) == clip.text {
		paste_frames()
		return
	}

	if bytes := clipboard_image(); bytes != nil {
		paste_images({Image_In{"Image", bytes}})
	}
}

paste_images :: proc(items: []Image_In) {
	if len(items) == 0 do return

	if len(app.selection) == 1 {
		f := find_design(app.designs, frame_of_node(app.selection[0]))
		if f != nil && read_design(app.designs, f) && !is_image_frame(f) {
			place_images_in_frame(f, items)
			return
		}
	}

	at, at_pointer := paste_point()
	place_images(items, at, at_pointer)
}

paste_frames :: proc() {
	x0, y0, x1, y1 := max(f64), max(f64), -max(f64), -max(f64)

	for cf in clip.frames {
		x0, y0 = min(x0, cf.x), min(y0, cf.y)
		x1, y1 = max(x1, cf.x + cf.w), max(y1, cf.y + cf.h)
	}

	originals := false
	for cf in clip.frames {
		if f := find_design(app.designs, cf.id); f != nil && f.page == app.page do originals = true
	}

	dx, dy: f64
	if at, at_pointer := paste_point(); at_pointer {
		dx, dy = math.round(at.x - x0), math.round(at.y - y0)
	} else if originals {
		clip.pastes += 1
		dx = f64(clip.pastes) * (x1 - x0 + IMAGE_GAP)
	} else {
		c := canvas_rect()
		a, b := world_at({c.x, c.y}), world_at({c.x + c.w, c.y + c.h})
		if x1 < a.x || x0 > b.x || y1 < a.y || y0 > b.y {
			m := canvas_center()
			dx, dy = math.round(m.x - (x0 + x1) / 2), math.round(m.y - (y0 + y1) / 2)
		}
	}

	end_text_edit()

	picked := make([dynamic]string, frame_alloc())
	tx_begin()

	for cf in clip.frames {
		context.allocator = design_alloc()
		doc: Maybe(d.Document)
		if o := find_design(app.designs, cf.id); o != nil && o.rev == cf.rev && o.read == .Read && !o.edited do doc = o.doc

		f, nerr := new_design(
			app.designs,
			app.page,
			strings.clone(cf.name),
			cf.x + dx,
			cf.y + dy,
			doc = doc,
			stored = cf.stored,
		)
		if nerr != "" {
			toast(nerr)
			continue
		}

		tx_made(f.id)
		append(&picked, frame_key(f.id))
	}

	tx_commit()
	if len(picked) > 0 do select_only(..picked[:])
}
