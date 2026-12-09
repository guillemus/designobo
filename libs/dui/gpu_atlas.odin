#+build !js
#+private
package dui

import "core:c"
import "core:math"
import freetype "libs/freetype"
import harfbuzz "libs/harfbuzz"

ATLAS_SIZE :: 2048
MAX_PAGES :: 8
MAX_ENTRIES :: 100_000
BUCKET_LINEAR_MAX :: 48
RASTER_CAP :: 1024
SUBPIXEL_MAX :: 48
SUBPIXEL_BINS :: 4
NO_CELL :: max(u16)
// While zooming, a cached raster within this scale of the wanted size is drawn scaled instead of
// rasterising a new one; the exact size follows once the zoom settles.
ZOOM_REUSE :: 1.5

Shelf :: struct {
	y, h, x: i32,
}

Shelf_Page :: struct {
	texture:    u32,
	size:       i32,
	gen:        u32,
	shelves:    [dynamic]Shelf,
	shelf_y:    i32,
	last_frame: u64,
	data:       []u8,
	dirty_y0:   i32,
	dirty_y1:   i32,
}

Glyph_Entry :: struct {
	page:               u16,
	gen:                u32,
	x, y:               u16,
	w, h:               u16,
	offset_x, offset_y: i16,
	size:               f32,
}

Atlas :: struct {
	pages:     [dynamic]Shelf_Page,
	entries:   map[u64]Glyph_Entry,
	latest:    map[u64]u64,
	format:    i32,
	max_pages: int,
}

Outline :: struct {
	outline: ^freetype.FT_Outline,
}

Cell_Box :: struct {
	x0, y0, x1, y1: i32,
}

atlas_init :: proc(atlas: ^Atlas, format: i32 = TEX_R8, max_pages := MAX_PAGES) {
	atlas.format = format
	atlas.max_pages = max_pages
	atlas.pages = make([dynamic]Shelf_Page, 0, max_pages)
	atlas.entries = make(map[u64]Glyph_Entry, 4096)
	atlas.latest = make(map[u64]u64, 1024)
}

atlas_pixel_bytes :: #force_inline proc(atlas: ^Atlas) -> i32 {
	if atlas.format == TEX_RGBA8 do return 4

	return 1
}

atlas_destroy :: proc(atlas: ^Atlas) {
	for &page in atlas.pages {
		delete(page.shelves)
		delete(page.data)
	}
	delete(atlas.pages)
	delete(atlas.entries)
	delete(atlas.latest)
}

atlas_reset :: proc(renderer: ^Renderer, atlas: ^Atlas) {
	clear(&atlas.entries)
	clear(&atlas.latest)
	for &page in atlas.pages {
		page_reset(renderer, &page)
	}
}

atlas_begin_frame :: proc(renderer: ^Renderer, atlas: ^Atlas) {
	if len(atlas.entries) > MAX_ENTRIES {
		atlas_reset(renderer, atlas)
	}
}

@(private)
page_reset :: proc(renderer: ^Renderer, page: ^Shelf_Page) {
	clear(&page.shelves)
	page.shelf_y = 0
	page.gen += 1
	gpu_texture_bump(renderer, page.texture)
}

@(private)
page_alloc :: proc(page: ^Shelf_Page, w, h: i32) -> (x, y: i32, ok: bool) {
	for &shelf in page.shelves {
		fits_height := h <= shelf.h && h + h / 4 + 8 >= shelf.h
		fits_width := shelf.x + w <= page.size
		if fits_height && fits_width {
			cell_x := shelf.x
			shelf.x += w + 1
			return cell_x, shelf.y, true
		}
	}

	shelf_h := (h + 7) &~ 7
	if page.shelf_y + shelf_h > page.size do return 0, 0, false

	append(&page.shelves, Shelf{y = page.shelf_y, h = shelf_h, x = w + 1})
	cell_y := page.shelf_y
	page.shelf_y += shelf_h + 1
	return 0, cell_y, true
}

@(private)
shelf_alloc :: proc(
	renderer: ^Renderer,
	atlas: ^Atlas,
	w, h: i32,
) -> (
	page: int,
	x, y: i32,
	ok: bool,
) {
	for page_idx in 0 ..< len(atlas.pages) {
		if x, y, ok = page_alloc(&atlas.pages[page_idx], w, h); ok {
			return page_idx, x, y, true
		}
	}

	if len(atlas.pages) < atlas.max_pages {
		texture := gpu_create_texture(renderer, ATLAS_SIZE, ATLAS_SIZE, atlas.format)
		if texture == 0 do return 0, 0, 0, false

		new_page := Shelf_Page {
			texture  = texture,
			size     = ATLAS_SIZE,
			shelves  = make([dynamic]Shelf, 0, 64),
			data     = make([]u8, ATLAS_SIZE * ATLAS_SIZE * int(atlas_pixel_bytes(atlas))),
			dirty_y0 = max(i32),
		}
		append(&atlas.pages, new_page)
		page = len(atlas.pages) - 1
		x, y, ok = page_alloc(&atlas.pages[page], w, h)
		return page, x, y, ok
	}

	oldest := -1
	for &candidate, page_idx in atlas.pages {
		if candidate.last_frame >= renderer.frame do continue

		if oldest < 0 || candidate.last_frame < atlas.pages[oldest].last_frame {
			oldest = page_idx
		}
	}
	if oldest < 0 do return 0, 0, 0, false

	page_reset(renderer, &atlas.pages[oldest])
	x, y, ok = page_alloc(&atlas.pages[oldest], w, h)
	return oldest, x, y, ok
}

glyph_bucket :: proc(em: f32) -> (size: f32, bucket: u32) {
	if em <= BUCKET_LINEAR_MAX {
		size = max(math.round(em * 2) / 2, 1)
	} else {
		steps := math.round(math.log2(em / BUCKET_LINEAR_MAX) * 12)
		size = min(BUCKET_LINEAR_MAX * math.pow(2, steps / 12), RASTER_CAP)
	}

	bucket = u32(size * 16 + 0.5)
	return size, bucket
}

atlas_glyph :: proc(
	renderer: ^Renderer,
	face_idx: int,
	glyph: u32,
	em: f32,
	bin: u32,
) -> (
	entry: Glyph_Entry,
	ok: bool,
) {
	atlas := &renderer.atlas
	size, bucket := glyph_bucket(em)
	key := u64(face_idx) << 48 | u64(glyph) << 32 | u64(bucket) << 2 | u64(bin)

	if cached, found := atlas.entries[key]; found {
		if cached.page == NO_CELL do return {}, false

		cached_page := &atlas.pages[cached.page]
		if cached_page.gen == cached.gen {
			cached_page.last_frame = renderer.frame
			return cached, true
		}
	}

	// The newest raster of the glyph at any size stands in, scaled, while zooming or over budget.
	glyph_key := u64(face_idx) << 32 | u64(glyph)
	latest: Glyph_Entry
	has_latest := false
	if latest_key, found := atlas.latest[glyph_key]; found {
		cached, has_cached := atlas.entries[latest_key]
		if has_cached && cached.page != NO_CELL && atlas.pages[cached.page].gen == cached.gen {
			latest = cached
			has_latest = true
		}
	}

	zoom_reuse :=
		renderer.zooming && size <= latest.size * ZOOM_REUSE && latest.size <= size * ZOOM_REUSE
	if has_latest && zoom_reuse {
		atlas.pages[latest.page].last_frame = renderer.frame
		renderer.partial = true
		return latest, true
	}

	if raster_budget_spent(renderer) {
		if has_latest do atlas.pages[latest.page].last_frame = renderer.frame
		return latest, has_latest
	}

	sched_unit_begin(&renderer.sched, UNIT_GLYPH)
	defer sched_unit_end(&renderer.sched)

	face := &renderer.fonts.faces[face_idx]
	outline, has_outline := glyph_outline(face, glyph)
	if !has_outline {
		atlas.entries[key] = Glyph_Entry {
			page = NO_CELL,
		}
		return {}, false
	}

	scale := size * face.em_per_unit
	shift_x := f32(bin) / SUBPIXEL_BINS
	box := outline_box(outline, scale, shift_x)
	w := min(box.x1 - box.x0, ATLAS_SIZE)
	h := min(box.y1 - box.y0, ATLAS_SIZE)
	if w <= 0 || h <= 0 {
		atlas.entries[key] = Glyph_Entry {
			page = NO_CELL,
		}
		return {}, false
	}

	page_idx, x, y := shelf_alloc(renderer, atlas, w, h) or_return

	page := &atlas.pages[page_idx]
	raster_outline(renderer, page, outline, scale, shift_x, box.x0, box.y0, x, y, w, h)
	page.last_frame = renderer.frame

	entry = Glyph_Entry {
		page     = u16(page_idx),
		gen      = page.gen,
		x        = u16(x),
		y        = u16(y),
		w        = u16(w),
		h        = u16(h),
		offset_x = i16(box.x0),
		offset_y = i16(box.y0),
		size     = size,
	}
	atlas.entries[key] = entry
	atlas.latest[glyph_key] = key
	return entry, true
}

raster_budget_spent :: proc(renderer: ^Renderer) -> bool {
	if sched_room(&renderer.sched, UNIT_GLYPH) do return false

	renderer.partial = true
	return true
}

atlas_upload :: proc(renderer: ^Renderer, atlas: ^Atlas) {
	for &page in atlas.pages {
		if page.dirty_y0 >= page.dirty_y1 do continue

		rows := page.dirty_y1 - page.dirty_y0
		first_dirty_byte := int(page.dirty_y0 * page.size * atlas_pixel_bytes(atlas))
		first_dirty_pixel := &page.data[first_dirty_byte]
		gpu_texture_upload(
			renderer,
			page.texture,
			0,
			page.dirty_y0,
			page.size,
			rows,
			atlas.format,
			first_dirty_pixel,
		)
		page.dirty_y0 = max(i32)
		page.dirty_y1 = 0
	}
}

glyph_outline :: proc(face: ^Face, glyph: u32) -> (Outline, bool) {
	load_flags: i32 =
		freetype.FT_LOAD_NO_SCALE |
		freetype.FT_LOAD_NO_HINTING |
		freetype.FT_LOAD_NO_BITMAP |
		freetype.FT_LOAD_IGNORE_TRANSFORM
	if freetype.FT_Load_Glyph(face.face, c.uint(glyph), load_flags) != 0 {
		return {}, false
	}

	slot := face.face.glyph
	is_outline := slot.format == harfbuzz.hb_tag("outl")
	is_empty := slot.outline.n_points == 0 || slot.outline.n_contours == 0
	if !is_outline || is_empty {
		return {}, false
	}

	outline := Outline {
		outline = &slot.outline,
	}
	if face.embolden > 0 {
		strength := c.long(face.embolden)
		_ = freetype.FT_Outline_EmboldenXY(outline.outline, strength, strength)
		freetype.FT_Outline_Translate(outline.outline, strength / 2, 0)
	}
	if face.italic {
		skew := freetype.FT_Matrix{1 << 16, c.long(SYNTHETIC_SKEW * (1 << 16)), 0, 1 << 16}
		freetype.FT_Outline_Transform(outline.outline, &skew)
	}

	return outline, true
}

outline_box :: proc(glyph: Outline, scale, shift_x: f32) -> Cell_Box {
	lo := [2]f32{max(f32), max(f32)}
	hi := [2]f32{min(f32), min(f32)}

	points := glyph.outline.points[:glyph.outline.n_points]
	for point in points {
		lo = {min(lo.x, f32(point.x)), min(lo.y, f32(point.y))}
		hi = {max(hi.x, f32(point.x)), max(hi.y, f32(point.y))}
	}

	return {
		x0 = i32(math.floor(lo.x * scale + shift_x)) - 1,
		x1 = i32(math.ceil(hi.x * scale + shift_x)) + 2,
		y0 = i32(math.floor(-hi.y * scale)) - 1,
		y1 = i32(math.ceil(-lo.y * scale)) + 1,
	}
}

raster_outline :: proc(
	renderer: ^Renderer,
	page: ^Shelf_Page,
	glyph: Outline,
	scale, shift_x: f32,
	x0, y0, x, y, w, h: i32,
) {
	scratch := &renderer.raster_scratch
	source := glyph.outline
	point_count := int(source.n_points)

	resize(&scratch.points, point_count)
	resize(&scratch.tags, point_count)
	resize(&scratch.contours, int(source.n_contours))

	offset_x := (shift_x - f32(x0)) * 64
	offset_y := f32(y0 + h) * 64
	scale_26_6 := scale * 64

	for point_idx in 0 ..< point_count {
		point := source.points[point_idx]
		scaled_x := c.long(math.round(f32(point.x) * scale_26_6 + offset_x))
		scaled_y := c.long(math.round(f32(point.y) * scale_26_6 + offset_y))
		scratch.points[point_idx] = {scaled_x, scaled_y}
	}

	copy(scratch.tags[:], source.tags[:point_count])
	copy(scratch.contours[:], source.contours[:source.n_contours])

	outline := freetype.FT_Outline {
		n_contours = source.n_contours,
		n_points   = source.n_points,
		points     = raw_data(scratch.points),
		tags       = raw_data(scratch.tags),
		contours   = raw_data(scratch.contours),
	}

	for row in y ..< y + h {
		row_start := int(row * page.size + x)
		for &pixel in page.data[row_start:][:w] {
			pixel = 0
		}
	}

	cell_start := int(y * page.size + x)
	target := freetype.FT_Bitmap {
		rows       = c.uint(h),
		width      = c.uint(w),
		pitch      = c.int(page.size),
		buffer     = raw_data(page.data[cell_start:]),
		num_grays  = 256,
		pixel_mode = freetype.FT_PIXEL_MODE_GRAY,
	}

	params := freetype.FT_Raster_Params {
		target = &target,
		source = &outline,
		flags  = freetype.FT_RASTER_FLAG_AA,
	}

	_ = freetype.FT_Outline_Render(renderer.fonts.library, &outline, &params)
	page.dirty_y0 = min(page.dirty_y0, y)
	page.dirty_y1 = max(page.dirty_y1, y + h)
}

Raster_Scratch :: struct {
	points:   [dynamic]freetype.FT_Vector,
	tags:     [dynamic]u8,
	contours: [dynamic]u16,
}

raster_scratch_destroy :: proc(scratch: ^Raster_Scratch) {
	delete(scratch.points)
	delete(scratch.tags)
	delete(scratch.contours)
}
