package designobo

import "app:arena"
import "app:db"
import "app:design"
import "app:look"
import "app:movie"
import "app:platform"
import "app:render"
import "app:theme"
import "base:runtime"
import "core:crypto/hash"
import "core:encoding/base64"
import "core:encoding/hex"
import "core:fmt"
import "core:log"
import "core:math"
import "core:mem/virtual"
import "core:net"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import "core:sync"
import "libs:dui"

IMAGE_MAX_SIDE :: 1600.0
IMAGE_GAP :: 40.0

store_image :: proc(file: []u8) -> (url: string, w, h: f64, err: string) {
	bytes := file
	if markup, _, is_svg := design.svg_file_markup(file); is_svg do bytes = transmute([]u8)markup

	size, density, is_image := dui.image_probe(bytes)
	if !is_image do return "", 0, 0, "isn't an image"
	pixel_width := size.x
	pixel_height := size.y

	digest := hash.hash_bytes(.SHA256, bytes, context.temp_allocator)
	sha := string(hex.encode(digest, context.temp_allocator))
	if put_err := db.image_hold(sha, bytes); put_err != nil {
		return "", 0, 0, fmt.tprintf("couldn't be saved: %s", cli_db_error(put_err))
	}

	url = strings.concatenate({"image:", sha}, context.temp_allocator)
	w, h = image_placed_size(f64(pixel_width) / f64(density), f64(pixel_height) / f64(density))
	return url, w, h, ""
}

Natural_Cache :: struct {
	mutex: sync.Mutex,
	sizes: map[string]design.Dimensions,
}

natural_cache: Natural_Cache

@(init)
image_natural_init :: proc "contextless" () {
	design.image_natural = image_natural
}

// image_natural is the size in px of the picture at image:<sha>, read once: what a sha names never
// changes. A video's still isn't one, as a video keeps the size it is given.
image_natural :: proc(url: string) -> (design.Dimensions, bool) {
	if !strings.has_prefix(url, db.IMAGE_PREFIX) do return {}, false

	context.allocator = runtime.heap_allocator()
	{
		sync.guard(&natural_cache.mutex)
		if size, cached := natural_cache.sizes[url]; cached do return size, true
	}

	if db.reader_ready() != nil do return {}, false
	bytes, err := db.image_bytes(url)
	if err != nil do return {}, false
	defer delete(bytes)

	pixels, _, is_image := dui.image_probe(bytes)
	if !is_image do return {}, false

	size := design.Dimensions{f64(pixels.x), f64(pixels.y)}
	sync.guard(&natural_cache.mutex)
	if url not_in natural_cache.sizes {
		natural_cache.sizes[strings.clone(url)] = size
	}
	return size, true
}

// image_placed_size is the size a new image is given on the canvas, IMAGE_MAX_SIDE at most.
image_placed_size :: proc(w, h: f64) -> (placed_w, placed_h: f64) {
	longest_side := max(w, h)
	if longest_side <= IMAGE_MAX_SIDE do return w, h

	scale := IMAGE_MAX_SIDE / longest_side
	return max(1, math.round(w * scale)), max(1, math.round(h * scale))
}

// import_images copies each image that HTML or CSS points at by a file path, file:// URL or http(s)
// URL into the database and points it at the copy, so the design depends on neither the file nor
// the network. An image:<sha> must name an image still there.
import_images :: proc(source: string) -> (string, string) {
	source, video_err := import_videos(source)
	if video_err != "" do return "", video_err

	spans := image_ref_spans(source)
	if len(spans) == 0 do return source, ""

	builder := strings.builder_make(context.temp_allocator)
	downloaded := make(map[string]string, context.temp_allocator)
	last := 0
	for span in spans {
		value := source[span[0]:span[1]]
		if span[0] < last do continue

		if err := image_gone(value); err != "" do return "", err

		url: string
		if remote_image_url(value) {
			known := value in downloaded
			if !known {
				fetched, fetch_err := fetch_remote_image(value)
				if fetch_err != "" do return "", fetch_err
				downloaded[value] = fetched
			}
			url = downloaded[value]
		} else {
			path := local_image_path(value) or_continue
			bytes, read_err := os.read_entire_file(path, context.temp_allocator)
			if read_err != nil do return "", fmt.aprintf("can't read %s: %v", path, read_err)

			stored, _, _, store_err := store_image(bytes)
			if store_err != "" do return "", fmt.aprintf("%s %s", path, store_err)
			url = stored
		}

		strings.write_string(&builder, source[last:span[0]])
		strings.write_string(&builder, url)
		last = span[1]
	}

	strings.write_string(&builder, source[last:])
	return strings.to_string(builder), ""
}

// image_gone is why value can't be drawn, when it's an image:<sha> the database doesn't have.
image_gone :: proc(value: string) -> string {
	if !strings.has_prefix(value, db.IMAGE_PREFIX) do return ""

	held, err := db.image_held(value[len(db.IMAGE_PREFIX):])
	if err != nil do return cli_db_error(err)
	if held do return ""

	return fmt.aprintf(
		"no image %s: an image is deleted with the last frame that uses it. Write the new frame before deleting the old one, or give the image's path or URL",
		value,
	)
}

remote_image_url :: proc(value: string) -> bool {
	lower := strings.to_lower(value, context.temp_allocator)
	return strings.has_prefix(lower, "https://") || strings.has_prefix(lower, "http://")
}

fetch_remote_image :: proc(value: string) -> (string, string) {
	url, _ := strings.replace_all(value, "&amp;", "&", context.temp_allocator)
	bytes, ok := http_get(url, context.temp_allocator)
	if !ok do return "", fmt.aprintf("can't download %s", url)

	stored, _, _, store_err := store_image(bytes)
	if store_err != "" do return "", fmt.aprintf("%s %s", url, store_err)

	return stored, ""
}

local_image_path :: proc(value: string) -> (string, bool) {
	if strings.has_prefix(value, "/") && !strings.has_prefix(value, "//") do return value, true

	scheme :: "file://"
	if len(value) > len(scheme) && strings.equal_fold(value[:len(scheme)], scheme) {
		path, ok := net.percent_decode(value[len(scheme):], context.temp_allocator)
		if ok && strings.has_prefix(path, "/") do return path, true
	}

	return "", false
}

// image_ref_spans finds the [start, end) of each url(...) and src=... value in source, in order.
image_ref_spans :: proc(source: string) -> [dynamic][2]int {
	spans := make([dynamic][2]int, context.temp_allocator)
	lower := strings.clone(source, context.temp_allocator)
	for &c in transmute([]u8)lower {
		if 'A' <= c && c <= 'Z' do c += 'a' - 'A'
	}

	for at := 0; true; {
		found := strings.index(lower[at:], "url(")
		if found < 0 do break

		start := skip_spaces(source, at + found + len("url("))
		close: u8 = ')'
		if start < len(source) && (source[start] == '"' || source[start] == '\'') {
			close = source[start]
			start += 1
		}
		end := start
		for end < len(source) && source[end] != close do end += 1

		append(&spans, image_ref_trimmed(source, start, end))
		at = end
	}

	for at := 0; true; {
		found := strings.index(lower[at:], "src")
		if found < 0 do break

		name := at + found
		at = name + len("src")
		if name > 0 && !strings.contains_rune(" \t\n\r\"'<", rune(source[name - 1])) do continue

		start := skip_spaces(source, at)
		if start >= len(source) || source[start] != '=' do continue

		start = skip_spaces(source, start + 1)
		end := start
		if start < len(source) && (source[start] == '"' || source[start] == '\'') {
			close := source[start]
			start += 1
			end = start
			for end < len(source) && source[end] != close do end += 1
		} else {
			for end < len(source) && !strings.contains_rune(" \t\n\r>", rune(source[end])) do end += 1
		}

		append(&spans, image_ref_trimmed(source, start, end))
		at = end
	}

	// A video's file stays where it is; its poster is an image.
	for video in db.video_tags(source) {
		#reverse for span, i in spans {
			if span[0] == video.src[0] do ordered_remove(&spans, i)
		}
		if video.poster != {} do append(&spans, video.poster)
	}

	slice.sort_by(spans[:], proc(a, b: [2]int) -> bool {
		return a[0] < b[0]
	})
	return spans
}

skip_spaces :: proc(text: string, at: int) -> int {
	i := at
	for i < len(text) && strings.contains_rune(" \t\n\r", rune(text[i])) do i += 1
	return i
}

image_ref_trimmed :: proc(source: string, start, end: int) -> [2]int {
	text := source[start:end]
	lead := len(text) - len(strings.trim_left_space(text))
	return {start + lead, start + lead + len(strings.trim_space(text))}
}

data_url_bytes :: proc(url: string, allocator := context.allocator) -> []u8 {
	comma := strings.index_byte(url, ',')
	if comma < 0 do return nil

	header := url[:comma]
	payload := url[comma + 1:]
	if strings.has_suffix(header, ";base64") {
		bytes, err := base64.decode(payload, allocator = allocator)
		if err != nil do return nil

		return bytes
	}

	text, ok := net.percent_decode(payload, allocator)
	if !ok do return nil

	return transmute([]u8)text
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
	if name == "" do return "Image"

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


// Image_In is a picture to add, or a video, whose bytes are its still.
Image_In :: struct {
	name:  string,
	bytes: []u8,
	video: string, // the video file's path
	file:  db.Video_File,
	size:  [2]int, // of the video, in px
}

Stored_Image :: struct {
	name, url: string,
	w, h:      f64,
	video:     string,
}

// store_item takes in a picture or a video. A video has no url: its path names it.
store_item :: proc(item: Image_In) -> (url: string, w, h: f64, err: string) {
	if item.video == "" do return store_image(item.bytes)

	if err = video_store(item); err != "" do return "", 0, 0, err

	w, h = image_placed_size(f64(item.size.x), f64(item.size.y))
	return "", w, h, ""
}

store_images :: proc(items: []Image_In) -> [dynamic]Stored_Image {
	stored := make([dynamic]Stored_Image, tick_alloc())
	for item in items {
		url, w, h, store_err := store_item(item)
		if store_err != "" {
			toast(tprintf("%s %s", item.name, store_err))
			continue
		}

		stored_image := Stored_Image {
			name  = strings.clone(item.name, design_alloc()),
			url   = strings.clone(url, design_alloc()),
			w     = w,
			h     = h,
			video = strings.clone(item.video, design_alloc()),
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
	if len(images) == 0 do return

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
		if image.video != "" do styles = video_frame_styles(image.w, image.h)
		frame_x := math.round(x)
		frame_y := math.round(y)
		frame, err := new_design(app.designs, app.page, image.name, frame_x, frame_y, styles)
		x += image.w + IMAGE_GAP

		if err != "" {
			toast(err)
			continue
		}

		if image.video != "" {
			doc, insert_err := video_fill_frame(frame.doc, &app.designs.library, image)
			_ = edited(frame, doc, insert_err)
		}

		tx_made(frame.id)
		append(&picked, frame_key(frame.id))
	}

	tx_commit()
	if len(picked) > 0 do select_only(..picked[:])
}

place_images_in_frame :: proc(frame: ^Design, items: []Image_In) {
	end_text_edit()
	images := store_images(items)
	if len(images) == 0 do return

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
			style := tprintf(
				"position: absolute; left: %s; top: %s; width: %s; height: %s",
				left,
				top,
				design.css_px(image_w),
				design.css_px(image_h),
			)
			img_tag := tprintf(
				`<img data-name="%s" src="%s" style="%s; object-fit: cover">`,
				design.escape_attr(image.name),
				image.url,
				style,
			)
			if image.video != "" do img_tag = video_tag(image, style)
			html := strings.clone(img_tag)

			into := design.Into {
				parent_id = frame.doc.root.id,
			}
			doc, inserted, err := design.insert_html(frame.doc, into, html, &app.designs.library)
			if !edited(frame, doc, err) do break

			for id in inserted.ids {
				append(&picked, strings.clone(id, tick_alloc()))
			}
		}
	}

	tx_commit()
	if len(picked) > 0 do select_only(..picked[:])
}

read_image_files :: proc(paths: []string) -> [dynamic]Image_In {
	images := make([dynamic]Image_In, tick_alloc())

	for path in paths {
		if movie.path_is_video(path) {
			video, video_err := video_in(path)
			if video_err != nil {
				toast(video_problem(path, video_err))
				continue
			}
			append(&images, video)
			continue
		}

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
		if app.screen == .Editor do reload_page()
	}

	return other_paths
}

// Files dropped on the window or opened from the Finder or the Dock, and designobo: links. Images
// go where they were dropped on the canvas.
take_drops :: proc() {
	ui := dui_host.ui
	dropped, dropped_at := dui.dropped_files(ui)
	canvas_paths, canvas_at := dui.region_dropped_files(ui, canvas)
	opened := dui.opened_files(ui)
	links := dui.opened_urls(ui)
	if len(dropped) + len(opened) + len(links) == 0 {
		return
	}

	busy := dialog_state.kind != .None || app.screen == .Welcome
	if busy do return

	paths := make([dynamic]string, tick_alloc())
	for dropped_path in dropped {
		if strings.has_prefix(dropped_path, REFERENCE_PREFIX) {
			open_link(dropped_path)
			continue
		}
		append(&paths, dropped_path)
	}
	for opened_path in opened {
		// dui takes a link without :// for a path.
		if strings.has_prefix(opened_path, REFERENCE_PREFIX) {
			open_link(opened_path)
			continue
		}
		append(&paths, opened_path)
	}
	for link in links {
		if strings.has_prefix(link, REFERENCE_PREFIX) {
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
	card, has_card := dui.prev_get(ui, empty_card_id)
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
	if inside_x && inside_y do return world_at(mouse), true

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
	arena:   virtual.Arena,
	text:    string,
	project: i64,
	page:    i64,
	frames:  [dynamic]Clip_Frame,
	// cut are frames cut while other frames place them, left where they are until a paste
	// moves them, so what places them keeps doing so.
	cut:     [dynamic]i64,
	pastes:  int,
}

clipboard: Clip

copy_selection :: proc() -> [dynamic]i64 {
	ids := make([dynamic]i64, tick_alloc())
	if app.designs == nil do return ids

	end_text_edit()

	if len(app.selection) == 0 {
		copy_page_reference(app.page)
		return ids
	}

	reference := design_reference(app.selection[:])
	if reference == "" do return ids

	groups := group_by_frame(app.selection[:])
	for group in groups {
		whole_frame := false
		for id in group.nodes {
			if is_root(id) do whole_frame = true
		}

		frame := find_design(app.designs, group.frame)
		if whole_frame && frame != nil && read_design(app.designs, frame) {
			append(&ids, frame.id)
		}
	}

	frames := make([dynamic]^Design, tick_alloc())
	for id in ids {
		append(&frames, find_design(app.designs, id))
	}
	clip_fill(app.project.id, frames[:], reference)
	clipboard_set(clipboard.text)

	return ids
}

// clip_fill makes the in-app clipboard hold frames, read, of project, with reference as its text.
clip_fill :: proc(project: i64, frames: []^Design, reference: string) {
	clip_alloc := arena.reset(&clipboard.arena)
	clipboard.frames = make([dynamic]Clip_Frame, clip_alloc)
	clipboard.cut = make([dynamic]i64, clip_alloc)
	clipboard.project = project
	clipboard.page = app.page
	clipboard.pastes = 0

	for frame in frames {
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

		// An agent may delete the frame, and its images with it, before the paste.
		if err := db.images_hold(stored.html); err != nil {
			log.warn("copied images not kept:", err)
		}
		if err := db.videos_hold(stored.html); err != nil {
			log.warn("copied videos not kept:", err)
		}
	}

	clipboard.text = strings.clone(reference, clip_alloc)
}

copy_page_reference :: proc(page_id: i64) {
	if page_id == 0 do return

	clipboard_set(reference_text({project = app.project.id, page = page_id}))
}

design_reference :: proc(selection: []string) -> string {
	items := make([dynamic]string, tick_alloc())
	for id in selection {
		frame_id := frame_of_node(id)
		if find_design(app.designs, frame_id) == nil do continue

		item := id
		if is_root(id) do item = tprintf("%d", frame_id)
		append(&items, item)
	}

	if len(items) == 0 do return ""

	return reference_text({app.project.id, app.page, items[:]})
}

copied_badge_at: [2]f32
copied_shown_at: f64 = -1

show_copied :: proc() {
	mouse_on_canvas := contains(canvas_rect(), platform.state.mouse) && canvas.hovered
	if mouse_on_canvas {
		show_copied_at(platform.state.mouse)
	} else if len(app.selection) > 0 {
		last_selected := app.selection[len(app.selection) - 1]
		node_rect, _ := render.node_world_rect(last_selected)
		show_copied_at(screen_of(node_rect[0], node_rect[1] + node_rect[3]))
	}
}

show_copied_at :: proc(point: [2]f32) {
	copied_badge_at = point
	copied_shown_at = clock.time
}

COPIED_BADGE_SECONDS :: 0.7
COPIED_FADE_SECONDS :: 0.1

draw_copied :: proc() {
	if copied_shown_at < 0 do return

	age := clock.time - copied_shown_at
	if age > COPIED_BADGE_SECONDS do return

	wake_in(0.016)
	opacity := f32(clamp((COPIED_BADGE_SECONDS - age) / COPIED_FADE_SECONDS, 0, 1))

	ui := dui_host.ui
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
	if dui.row(ui, badge) {
		dk_icon(.Check, theme.INK, 14)
		dk_label("Copied", {variant = .Label})
	}
}

// cut_selection copies the selection and deletes it, but for frames other frames place: those
// stay until a paste moves them.
cut_selection :: proc() {
	if len(app.selection) == 0 do return

	cut := copy_selection()
	users, users_err := users_of(app.designs, cut[:])
	if users_err != "" {
		toast(tprintf("Can't cut: %s", users_err))
		return
	}
	for id in cut {
		for user in users {
			if slice.contains(placed_files(user), id) {
				append(&clipboard.cut, id)
				break
			}
		}
	}

	if len(clipboard.cut) > 0 {
		kept := make([dynamic]string, tick_alloc())
		for id in app.selection {
			if !slice.contains(clipboard.cut[:], frame_of_node(id)) do append(&kept, id)
		}
		select_only(..kept[:])

		frame := find_design(app.designs, clipboard.cut[0])
		toast(tprintf("%s is placed in other frames, so it moves when you paste", frame.name))
	}

	if len(app.selection) > 0 do delete_selection()
}

// placed_files are the frames frame id places.
placed_files :: proc(id: i64) -> []i64 {
	frame := find_design(app.designs, id)
	if frame == nil || !read_design(app.designs, frame) do return nil

	return design.uses(frame.doc)[:]
}

paste :: proc() {
	if app.designs == nil || app.page == 0 || shown_page_gone() {
		return
	}

	if files := dui.clipboard_files(dui_host.ui); len(files) > 0 {
		image_paths := install_font_files(files[:])
		images := read_image_files(image_paths[:])
		paste_images(images[:])
		return
	}

	text := clipboard_get(tick_alloc())
	copied_in_app := len(clipboard.frames) > 0 && text == clipboard.text
	if copied_in_app {
		paste_frames()
		return
	}

	if bytes, _ := dui.clipboard_image(dui_host.ui); bytes != nil {
		image := Image_In {
			name  = "Image",
			bytes = bytes,
		}
		paste_images({image})
		return
	}

	if _, is_reference := reference_parse(text, tick_alloc()); is_reference {
		paste_reference(text)
	} else {
		paste_note(text)
	}
}

// paste_reference pastes the frames a copied reference names, read from the database, as if they
// were copied in the app. Text that isn't a reference to frames pastes nothing.
paste_reference :: proc(text: string) {
	project, ids, ok := reference_frames(text)
	if !ok do return

	designs := app.designs
	if project != app.project.id {
		context.allocator = tick_alloc()
		designs = load_designs(project)
	}

	frames := make([dynamic]^Design, tick_alloc())
	for id in ids {
		frame := find_design(designs, id)
		if frame == nil || !read_design(designs, frame) do continue
		append(&frames, frame)
	}

	if len(frames) == 0 {
		if len(ids) == 1 {
			toast("The copied frame no longer exists")
		} else {
			toast("The copied frames no longer exist")
		}
		return
	}
	if len(frames) < len(ids) do toast("Some copied frames no longer exist")

	clip_fill(project, frames[:], text)
	paste_frames()
}

// reference_frames reads the project and frame ids a copied reference names. A reference to a
// layer names none, as the web version doesn't paste those either.
reference_frames :: proc(text: string) -> (project: i64, ids: [dynamic]i64, ok: bool) {
	ids = make([dynamic]i64, tick_alloc())
	reference, is_reference := reference_parse(text, tick_alloc())
	if !is_reference do return 0, ids, false

	project = reference.project
	for item in reference.items {
		if reference_is_layer(item) do return 0, ids, false

		id, _ := reference_item_frame(item)
		append(&ids, id)

		if project == 0 {
			frame_project, _, err := db.frame_place(id)
			if err == nil do project = frame_project
		}
	}

	// Frames that are all gone have no project; pasting then says they're gone.
	if project == 0 do project = app.project.id

	return project, ids, len(ids) > 0
}

paste_images :: proc(items: []Image_In) {
	if len(items) == 0 do return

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

// paste_frames pastes the copied frames as new frames, placing each other as the originals did.
// A frame cut while placed moves instead, keeping its id. From another project, instances of
// frames left there are detached; moving a frame out of one asks first, as it detaches it there.
paste_frames :: proc() {
	elsewhere := clipboard.project != app.project.id
	if elsewhere && len(cut_frames()) > 0 {
		moving := cut_frames()
		source := new_designs(clipboard.project)
		names := make([dynamic]string, tick_alloc())
		for clip_frame in clipboard.frames {
			if slice.contains(moving, clip_frame.id) do append(&names, clip_frame.name)
		}
		users, users_err := users_of(source, moving)
		if users_err != "" {
			toast(tprintf("Can't move: %s", users_err))
			return
		}
		open_dialog(
			.Move_Frames,
			clipboard.project,
			strings.join(names[:], ", ", tick_alloc()),
			len(users),
		)
		return
	}

	paste_clip()
}

// cut_frames are the frames cut while placed that still exist, to move.
cut_frames :: proc() -> []i64 {
	ids := make([dynamic]i64, tick_alloc())
	for id in clipboard.cut {
		project, _, err := db.frame_place(id)
		if err == nil && project == clipboard.project do append(&ids, id)
	}

	return ids[:]
}

paste_clip :: proc() {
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

	elsewhere := clipboard.project != app.project.id
	moving := cut_frames()
	clear(&clipboard.cut)
	if elsewhere && len(moving) > 0 {
		if err := move_from_project(clipboard.project, moving, offset_x, offset_y); err != "" {
			toast(tprintf("Can't move: %s", err))
			return
		}
	}

	picked := make([dynamic]string, tick_alloc())
	copies := make(map[i64]i64, allocator = tick_alloc())
	made := make([dynamic]^Design, tick_alloc())
	tx_begin()

	for clip_frame in clipboard.frames {
		context.allocator = design_alloc()

		if slice.contains(moving, clip_frame.id) {
			if !elsewhere do move_to_page(clip_frame.id, app.page, clip_frame.x + offset_x, clip_frame.y + offset_y)
			copies[clip_frame.id] = clip_frame.id
			append(&picked, frame_key(clip_frame.id))
			continue
		}

		doc: Maybe(design.Document)
		original := find_design(app.designs, clip_frame.id)
		original_unchanged :=
			original != nil &&
			original.rev == clip_frame.rev &&
			original.read == .Read &&
			!original.edited
		if original_unchanged do doc = original.doc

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
		copies[clip_frame.id] = frame.id
		append(&made, frame)
		append(&picked, frame_key(frame.id))
	}

	if err := place_copies(made[:], copies, elsewhere); err != "" {
		toast(err)
	}

	tx_commit()
	if len(picked) > 0 do select_only(..picked[:])
}

// place_copies makes pasted frames place the copies pasted with them, as the originals placed
// each other. Pasted from another project, they get the layers of the frames left there.
place_copies :: proc(made: []^Design, copies: map[i64]i64, elsewhere: bool) -> string {
	context.allocator = design_alloc()

	for frame in made {
		if !read_design(app.designs, frame) do continue

		renumbered := false
		for file in design.uses(frame.doc) {
			if new_file, ok := copies[file]; ok && new_file != file do renumbered = true
		}
		if !renumbered do continue

		doc, err := design.with_file_id(frame.doc, frame.id, copies)
		if err != "" do return err

		frame.doc = doc
		uses_gen += 1
		frame.edited = true
	}

	if !elsewhere do return ""

	source := load_designs(clipboard.project)
	for frame in made {
		if !read_design(app.designs, frame) do continue

		for _ in 0 ..< design.MAX_NODES {
			instance_id, found := foreign_instance(app.designs, frame.doc)
			if !found do break

			detached, err := design.detach(frame.doc, instance_id, &source.library)
			if err != "" {
				return fmt.aprintf("frame %q: detaching %s: %s", frame.name, instance_id, err)
			}
			frame.doc = detached.doc
			uses_gen += 1
			frame.edited = true
		}
	}

	return ""
}

// foreign_instance is an instance in doc of a frame that isn't in designs' project.
foreign_instance :: proc(designs: ^Designs, doc: design.Document) -> (string, bool) {
	for visited in design.all_nodes(doc.root) {
		instance, ok := visited.node.(^design.Instance)
		if ok && instance.at != {} && find_design(designs, instance.component) == nil {
			return instance.id, true
		}
	}

	return "", false
}

// move_to_page moves frame id and the notes on it to page, at x,y, in the open change.
move_to_page :: proc(id: i64, page: i64, x, y: f64) {
	frame := find_design(app.designs, id)
	if frame == nil do return

	position: i64 = 0
	for other in app.designs.frames {
		if other.page == page && other.id != id do position = max(position, other.position + 1)
	}

	dx := x - frame.x
	dy := y - frame.y
	for other in app.designs.frames {
		if other.id != id && other.parent != id do continue

		tx_touch(other.id)
		other.x += dx
		other.y += dy
		if other.page != page {
			other.page = page
			other.position = position
			position += 1
		}
	}
}

// move_from_project moves frames ids of project from, and the notes on them, to the page open
// at an offset. The frames there that place them, and their own instances of frames left
// there, are detached. It can't be undone.
move_from_project :: proc(from: i64, ids: []i64, offset_x, offset_y: f64) -> string {
	context.allocator = design_alloc()
	source := load_designs(from)

	moving := make([dynamic]^Design, tick_alloc())
	for frame in source.frames {
		if slice.contains(ids, frame.id) || slice.contains(ids, frame.parent) {
			append(&moving, frame)
		}
	}

	staying := make([dynamic]i64, tick_alloc())
	for frame in source.frames {
		if !slice.contains(moving[:], frame) do append(&staying, frame.id)
	}

	detaching: Detaching
	if err := detach_users(source, ids, &detaching); err != "" do return err
	for frame in moving {
		if !read_design(source, frame) do continue

		for _ in 0 ..< design.MAX_NODES {
			doc := detaching.docs[frame.id] or_else frame.doc
			instance_id, found := placed_instance(doc, staying[:])
			if !found do break

			if err := detach_in(source, frame, instance_id, &detaching); err != "" do return err
		}
	}

	position: i64 = 0
	for frame in app.designs.frames {
		if frame.page == app.page do position = max(position, frame.position + 1)
	}

	if err := db.begin(); err != nil do return cli_db_error(err)
	committed := false
	defer if !committed {
		db.rollback()
		load_project_designs(app.project.id)
	}

	if err := move_detached_arrows(detaching); err != "" do return err

	changed := make([dynamic]^Design, tick_alloc())
	append(&changed, ..detached_frames(detaching))
	moving_ids := make([dynamic]i64, tick_alloc())
	for frame in moving {
		if err := db.arrow_delete_by_frame(frame.id); err != nil do return cli_db_error(err)
		frame.page = app.page
		frame.x += offset_x
		frame.y += offset_y
		frame.position = position
		position += 1
		append(&moving_ids, frame.id)
		if !slice.contains(changed[:], frame) do append(&changed, frame)
	}

	if err := save_designs(source, changed[:], deleted_next = moving_ids[:]); err != "" {
		return err
	}
	if err := db.project_touch(app.project.id); err != nil do return cli_db_error(err)
	if err := db.commit(); err != nil do return cli_db_error(err)
	committed = true

	load_project_designs(app.project.id)
	page_frames()
	return ""
}
