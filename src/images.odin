package designobo

import "app:arena"
import "app:db"
import "app:design"
import "app:look"
import "app:platform"
import "app:render"
import "app:theme"
import "core:crypto/hash"
import "core:encoding/base64"
import "core:encoding/hex"
import "core:fmt"
import "core:math"
import "core:mem/virtual"
import "core:net"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "libs:dui"

IMAGE_MAX_SIDE :: 1600.0
IMAGE_GAP :: 40.0

store_image :: proc(bytes: []u8) -> (url: string, w, h: f64, ok: bool) {
	size, density := dui.image_probe(bytes) or_return
	pixel_width, pixel_height := size.x, size.y

	digest := hash.hash_bytes(.SHA256, bytes, context.temp_allocator)
	sha := string(hex.encode(digest, context.temp_allocator))
	db.put_image(sha, bytes)

	url = strings.concatenate({"image:", sha}, context.temp_allocator)
	w = f64(pixel_width) / f64(density)
	h = f64(pixel_height) / f64(density)
	longest_side := max(w, h)
	if longest_side <= IMAGE_MAX_SIDE {
		return url, w, h, true
	}

	scale := IMAGE_MAX_SIDE / longest_side
	scaled_w := max(1, math.round(w * scale))
	scaled_h := max(1, math.round(h * scale))
	return url, scaled_w, scaled_h, true
}

data_url_bytes :: proc(url: string, allocator := context.allocator) -> []u8 {
	comma := strings.index_byte(url, ',')
	if comma < 0 {
		return nil
	}

	header, payload := url[:comma], url[comma + 1:]
	if strings.has_suffix(header, ";base64") {
		bytes, err := base64.decode(payload, allocator = allocator)
		return bytes if err == nil else nil
	}

	text, ok := net.percent_decode(payload, allocator)
	return transmute([]u8)text if ok else nil
}

image_frame_styles :: proc(url: string, w, h: f64) -> design.Styles {
	styles := make(design.Styles)
	styles["width"] = design.css_px(w)
	styles["height"] = design.css_px(h)
	styles["background-image"] = strings.concatenate({`url("`, url, `")`})
	styles["background-size"] = "cover"
	styles["background-position"] = "center"

	return styles
}

image_name :: proc(path: string) -> string {
	name := filepath.stem(filepath.base(path))
	if name == "" {
		return "Image"
	}

	return name
}

is_image_frame :: proc(frame: ^Design) -> bool {
	if frame == nil || frame.read != .Read {
		return false
	}

	root := frame.doc.root
	if root == nil || len(root.children) > 0 {
		return false
	}

	fill, ok := root.fill.(design.Image_Fill)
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
	stored := make([dynamic]Stored_Image, tick_alloc())
	for item in items {
		url, w, h, ok := store_image(item.bytes)
		if !ok {
			toast(tprintf("%s isn't an image", item.name))
			continue
		}

		stored_image := Stored_Image {
			name = strings.clone(item.name, design_alloc()),
			url  = strings.clone(url, design_alloc()),
			w    = w,
			h    = h,
		}
		append(&stored, stored_image)
	}

	return stored
}

place_images :: proc(items: []Image_In, at: [2]f64, at_pointer := true) {
	if app.designs == nil || app.page == 0 || shown_page_gone() {
		return
	}

	end_text_edit()
	images := store_images(items)
	if len(images) == 0 {
		return
	}

	total_width := -IMAGE_GAP
	for image in images {
		total_width += image.w + IMAGE_GAP
	}

	x := at.x
	if !at_pointer {
		x = at.x - total_width / 2
	}

	picked := make([dynamic]string, tick_alloc())
	tx_begin()

	for image in images {
		context.allocator = design_alloc()

		y := at.y
		if !at_pointer {
			y = at.y - image.h / 2
		}

		styles := image_frame_styles(image.url, image.w, image.h)
		frame_x := math.round(x)
		frame_y := math.round(y)
		frame, err := new_design(app.designs, app.page, image.name, frame_x, frame_y, styles)
		x += image.w + IMAGE_GAP

		if err != "" {
			toast(err)
			continue
		}

		tx_made(frame.id)
		append(&picked, frame_key(frame.id))
	}

	tx_commit()
	if len(picked) > 0 {
		select_only(..picked[:])
	}
}

place_images_in_frame :: proc(frame: ^Design, items: []Image_In) {
	end_text_edit()
	images := store_images(items)
	if len(images) == 0 {
		return
	}

	frame_size := design.frame_size(frame.doc)
	frame_w := frame_size.w
	frame_h := frame_size.h

	picked := make([dynamic]string, tick_alloc())
	tx_begin()

	if editing(frame.id) != nil {
		context.allocator = design_alloc()
		for image in images {
			scale := min(1, frame_w / image.w, frame_h / image.h)
			image_w := math.round(image.w * scale)
			image_h := math.round(image.h * scale)

			left_px := math.round((frame_w - image_w) / 2)
			top_px := math.round((frame_h - image_h) / 2)
			left := design.css_px(left_px)
			top := design.css_px(top_px)
			img_tag := tprintf(
				`<img data-name="%s" src="%s" style="position: absolute; left: %s; top: %s; width: %s; height: %s; object-fit: cover">`,
				design.escape_attr(image.name),
				image.url,
				left,
				top,
				design.css_px(image_w),
				design.css_px(image_h),
			)
			html := strings.clone(img_tag)

			into := design.Into {
				parent_id = frame.doc.root.id,
			}
			doc, inserted, err := design.insert_html(frame.doc, into, html, &app.designs.library)
			if !edited(frame, doc, err) {
				break
			}

			for id in inserted.ids {
				append(&picked, strings.clone(id, tick_alloc()))
			}
		}
	}

	tx_commit()
	if len(picked) > 0 {
		select_only(..picked[:])
	}
}

read_image_files :: proc(paths: []string) -> [dynamic]Image_In {
	images := make([dynamic]Image_In, tick_alloc())

	for path in paths {
		bytes, err := os.read_entire_file(path, tick_alloc())
		if err != nil {
			toast(tprintf("Can't read %s", filepath.base(path)))
			continue
		}

		image := Image_In {
			name  = image_name(path),
			bytes = bytes,
		}
		append(&images, image)
	}

	return images
}

install_font_files :: proc(paths: []string) -> [dynamic]string {
	other_paths := make([dynamic]string, tick_alloc())
	installed_families := make([dynamic]string, tick_alloc())

	for path in paths {
		if !is_font_path(path) {
			append(&other_paths, path)
			continue
		}

		bytes, err := os.read_entire_file(path, tick_alloc())
		if err != nil {
			toast(tprintf("Can't read %s", filepath.base(path)))
			continue
		}

		family, install_err := install_font(bytes)
		if install_err != "" {
			toast(tprintf("%s %s", filepath.base(path), install_err))
			continue
		}

		append(&installed_families, family)
	}

	if len(installed_families) > 0 {
		for family in installed_families {
			render.font_family_arrived(family)
		}

		family_list := strings.join(installed_families[:], ", ", tick_alloc())
		toast(tprintf("Installed %s", family_list))
		if app.screen == .Editor {
			reload_page()
		}
	}

	return other_paths
}

// Files dropped on the window or opened from the Finder or the Dock, and designobo:// links. Images
// go where they were dropped on the canvas.
take_drops :: proc() {
	ctx := dui_host.ctx
	dropped, dropped_at := dui.dropped_files(ctx)
	canvas_paths, canvas_at := dui.region_dropped_files(ctx, canvas)
	opened := dui.opened_files(ctx)
	links := dui.opened_urls(ctx)
	if len(dropped) + len(opened) + len(links) == 0 {
		return
	}

	busy := app.bare || dialog_state.kind != .None || app.screen == .Welcome
	if busy {
		return
	}

	paths := make([dynamic]string, tick_alloc())
	for dropped_path in dropped {
		if strings.has_prefix(dropped_path, "designobo://") {
			open_link(dropped_path)
			continue
		}
		append(&paths, dropped_path)
	}
	append(&paths, ..opened)
	for link in links {
		if strings.has_prefix(link, "designobo://") {
			open_link(link)
		}
	}

	if font_picker.open {
		font_picker_add(paths[:])
		return
	}

	image_paths := install_font_files(paths[:])
	if len(image_paths) == 0 || app.screen != .Editor {
		return
	}

	// Dropped on a panel or opened from the Dock: the middle of the canvas.
	drop_point := canvas_center()
	card, has_card := ctx.previous[empty_card_id]
	if len(canvas_paths) > 0 {
		drop_point = world_at(canvas_at + {canvas.rect.x, canvas.rect.y})
	} else if has_card && len(dropped) > 0 && dui.rect_contains(card.rect, dropped_at) {
		drop_point = world_at(dropped_at)
	}
	images := read_image_files(image_paths[:])
	place_images(images[:], drop_point)
}

canvas_center :: proc() -> [2]f64 {
	canvas := canvas_rect()
	screen_center := [2]f32{canvas.x + canvas.w / 2, canvas.y + canvas.h / 2}
	return world_at(screen_center)
}

paste_point :: proc() -> (at: [2]f64, at_pointer: bool) {
	canvas := canvas_rect()
	mouse := platform.state.mouse
	inside_x := mouse.x >= canvas.x && mouse.x < canvas.x + canvas.w
	inside_y := mouse.y >= canvas.y && mouse.y < canvas.y + canvas.h
	if inside_x && inside_y {
		return world_at(mouse), true
	}

	return canvas_center(), false
}

Clip_Frame :: struct {
	id:     i64,
	rev:    i64,
	name:   string,
	x, y:   f64,
	w, h:   f64,
	stored: design.Stored_Frame,
}

Clip :: struct {
	arena:  virtual.Arena,
	text:   string,
	page:   i64,
	frames: [dynamic]Clip_Frame,
	pastes: int,
}

clipboard: Clip

copy_selection :: proc() -> [dynamic]i64 {
	ids := make([dynamic]i64, tick_alloc())
	if app.designs == nil {
		return ids
	}

	end_text_edit()

	if len(app.selection) == 0 {
		copy_page_reference()
		return ids
	}

	reference := design_reference(app.selection[:])
	if reference == "" {
		return ids
	}

	groups := group_by_frame(app.selection[:])
	for group in groups {
		whole_frame := false
		for id in group.nodes {
			if is_root(id) {
				whole_frame = true
			}
		}

		frame := find_design(app.designs, group.frame)
		if whole_frame && frame != nil && read_design(app.designs, frame) {
			append(&ids, frame.id)
		}
	}

	clip_alloc := arena.reset(&clipboard.arena)
	clipboard.frames = make([dynamic]Clip_Frame, clip_alloc)
	clipboard.page = app.page
	clipboard.pastes = 0

	for id in ids {
		frame := find_design(app.designs, id)
		stored := clone_stored(frame.stored, clip_alloc)
		size := design.frame_size(frame.doc)
		clip_frame := Clip_Frame {
			id     = frame.id,
			rev    = frame.rev,
			name   = strings.clone(frame.name, clip_alloc),
			x      = frame.x,
			y      = frame.y,
			w      = size.w,
			h      = size.h,
			stored = stored,
		}
		append(&clipboard.frames, clip_frame)
	}

	clipboard.text = strings.clone(reference, clip_alloc)
	clipboard_set(clipboard.text)

	return ids
}

copy_page_reference :: proc() {
	if app.page == 0 {
		return
	}

	builder := strings.builder_make(tick_alloc())
	fmt.sbprintf(&builder, "designobo project: %d", app.project.id)
	for page in app.pages {
		if page.id == app.page && page.name != "" {
			fmt.sbprintf(&builder, "\npage: %s", page.name)
		}
	}

	clipboard_set(strings.to_string(builder))
}

design_reference :: proc(selection: []string) -> string {
	ids := make([dynamic]string, tick_alloc())
	for id in selection {
		frame_id := frame_of_node(id)
		if find_design(app.designs, frame_id) != nil {
			append(&ids, id)
		}
	}

	if len(ids) == 0 {
		return ""
	}

	builder := strings.builder_make(tick_alloc())
	fmt.sbprintf(&builder, "designobo project: %d\n", app.project.id)
	for page in app.pages {
		if page.id == app.page && page.name != "" {
			fmt.sbprintf(&builder, "page: %s\n", page.name)
		}
	}

	if len(ids) == 1 {
		id := ids[0]
		frame_id := frame_of_node(id)
		frame := find_design(app.designs, frame_id)
		fmt.sbprintf(&builder, "frame: %s\nframe id: %d", frame.name, frame.id)
		if !is_root(id) {
			layer_name, layer_kind := layer_ref(frame, id)
			fmt.sbprintf(
				&builder,
				"\nnode id: %s\nlayer: %s\ntype: %s",
				id,
				layer_name,
				layer_kind,
			)
		}

		return strings.to_string(builder)
	}

	strings.write_string(&builder, "layers:")
	for id in ids {
		frame_id := frame_of_node(id)
		frame := find_design(app.designs, frame_id)
		if is_root(id) {
			fmt.sbprintf(&builder, "\n- %s (frame, id %d)", frame.name, frame.id)
		} else {
			layer_name, layer_kind := layer_ref(frame, id)
			fmt.sbprintf(
				&builder,
				"\n- %s (%s, id %s, in frame %s)",
				layer_name,
				layer_kind,
				id,
				frame.name,
			)
		}
	}

	return strings.to_string(builder)
}

layer_ref :: proc(frame: ^Design, id: string) -> (name, kind: string) {
	name = id
	kind = "layer"
	if !read_design(app.designs, frame) {
		return name, kind
	}

	node := node_of(frame, id)
	if node == nil {
		return name, kind
	}

	if base_name := design.base_of(node).name; base_name != "" {
		name = base_name
	}
	kind = design.type_of(node)

	return name, kind
}

copied_badge_at: [2]f32
copied_shown_at: f64 = -1

show_copied :: proc() {
	mouse_on_canvas := contains(canvas_rect(), platform.state.mouse) && canvas.hovered
	if mouse_on_canvas {
		copied_badge_at = platform.state.mouse
	} else if len(app.selection) > 0 {
		last_selected := app.selection[len(app.selection) - 1]
		node_rect, _ := render.node_world_rect(last_selected)
		copied_badge_at = screen_of(node_rect[0], node_rect[1] + node_rect[3])
	} else {
		return
	}

	copied_shown_at = clock.time
}

COPIED_BADGE_SECONDS :: 0.7
COPIED_FADE_SECONDS :: 0.1

draw_copied :: proc() {
	if copied_shown_at < 0 {
		return
	}

	age := clock.time - copied_shown_at
	if age > COPIED_BADGE_SECONDS {
		return
	}

	wake_in(0.016)
	opacity := f32(clamp((COPIED_BADGE_SECONDS - age) / COPIED_FADE_SECONDS, 0, 1))

	ctx := dui_host.ctx
	badge := dui.Box {
		dir = .Row,
		position = .Absolute,
		offset = {copied_badge_at.x + 12, copied_badge_at.y + 12},
		height = dui.fixed(28),
		padding = {left = 8, right = 10},
		gap = 6,
		align = .Center,
		radius = 7,
		fill = theme.SURFACE_RAISED,
		border = theme.LINE,
		border_width = 1,
		shadow = {color = look.shade(theme.BLACK, 90), offset = {0, 6}, blur = 16},
		opacity = max(opacity, 0.01),
	}
	if dui.row(ctx, badge) {
		dk_icon(.Check, theme.INK, 14)
		dk_label("Copied", {variant = .Label})
	}
}

cut_selection :: proc() {
	if len(app.selection) == 0 {
		return
	}

	copy_selection()
	delete_selection()
}

paste :: proc() {
	if app.designs == nil || app.page == 0 || shown_page_gone() {
		return
	}

	if files := dui.clipboard_files(dui_host.ctx); len(files) > 0 {
		image_paths := install_font_files(files[:])
		images := read_image_files(image_paths[:])
		paste_images(images[:])
		return
	}

	copied_in_app := len(clipboard.frames) > 0 && clipboard_get(tick_alloc()) == clipboard.text
	if copied_in_app {
		paste_frames()
		return
	}

	if bytes, _ := dui.clipboard_image(dui_host.ctx); bytes != nil {
		image := Image_In {
			name  = "Image",
			bytes = bytes,
		}
		paste_images({image})
	}
}

paste_images :: proc(items: []Image_In) {
	if len(items) == 0 {
		return
	}

	if len(app.selection) == 1 {
		selected_frame_id := frame_of_node(app.selection[0])
		frame := find_design(app.designs, selected_frame_id)
		if frame != nil && read_design(app.designs, frame) && !is_image_frame(frame) {
			place_images_in_frame(frame, items)
			return
		}
	}

	at, at_pointer := paste_point()
	place_images(items, at, at_pointer)
}

paste_frames :: proc() {
	min_x := max(f64)
	min_y := max(f64)
	max_x := -max(f64)
	max_y := -max(f64)
	for clip_frame in clipboard.frames {
		min_x = min(min_x, clip_frame.x)
		min_y = min(min_y, clip_frame.y)
		max_x = max(max_x, clip_frame.x + clip_frame.w)
		max_y = max(max_y, clip_frame.y + clip_frame.h)
	}

	originals_on_page := false
	for clip_frame in clipboard.frames {
		original := find_design(app.designs, clip_frame.id)
		if original != nil && original.page == app.page {
			originals_on_page = true
		}
	}

	offset_x: f64
	offset_y: f64
	at, at_pointer := paste_point()
	if at_pointer {
		offset_x = math.round(at.x - min_x)
		offset_y = math.round(at.y - min_y)
	} else if originals_on_page {
		clipboard.pastes += 1
		offset_x = f64(clipboard.pastes) * (max_x - min_x + IMAGE_GAP)
	} else {
		canvas := canvas_rect()
		top_left := world_at({canvas.x, canvas.y})
		bottom_right := world_at({canvas.x + canvas.w, canvas.y + canvas.h})
		outside_x := max_x < top_left.x || min_x > bottom_right.x
		outside_y := max_y < top_left.y || min_y > bottom_right.y
		if outside_x || outside_y {
			centre := canvas_center()
			offset_x = math.round(centre.x - (min_x + max_x) / 2)
			offset_y = math.round(centre.y - (min_y + max_y) / 2)
		}
	}

	end_text_edit()

	picked := make([dynamic]string, tick_alloc())
	tx_begin()

	for clip_frame in clipboard.frames {
		context.allocator = design_alloc()

		doc: Maybe(design.Document)
		original := find_design(app.designs, clip_frame.id)
		original_unchanged :=
			original != nil &&
			original.rev == clip_frame.rev &&
			original.read == .Read &&
			!original.edited
		if original_unchanged {
			doc = original.doc
		}

		name := strings.clone(clip_frame.name)
		frame, err := new_design(
			app.designs,
			app.page,
			name,
			clip_frame.x + offset_x,
			clip_frame.y + offset_y,
			doc = doc,
			stored = clip_frame.stored,
		)
		if err != "" {
			toast(err)
			continue
		}

		tx_made(frame.id)
		append(&picked, frame_key(frame.id))
	}

	tx_commit()
	if len(picked) > 0 {
		select_only(..picked[:])
	}
}
