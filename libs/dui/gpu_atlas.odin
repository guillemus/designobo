#+build !js
#+private
package dui

import "core:c"
import "core:math"
import "core:slice"
import freetype "libs/freetype"
import harfbuzz "libs/harfbuzz"

ATLAS_SIZE :: 2048
// Cells keep a blank px on every side: one drawn turned or scaled samples it at its edges.
CELL_MAX :: ATLAS_SIZE - 8
FIRST_PAGE_SIZE :: 512
ATLAS_FAST_SIZE :: 1024
ATLAS_FAST_MASK :: ATLAS_FAST_SIZE - 1
ASCII_GLYPH_BUCKETS :: 8
// Past ATLAS_PAGES, glyphs on the screen still get a page, up to MAX_PAGES (Ascii_Bucket.pages_mask
// has a bit for each). atlas_trim gives the extra pages back.
ATLAS_PAGES :: 8
MAX_PAGES :: 16
PAGE_IDLE_FRAMES :: 600
PAGE_SWEEP_EVERY :: 30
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
	gen:                u32,
	size:               f32,
	page:               u16,
	x, y:               u16,
	w, h:               u16,
	offset_x, offset_y: i16,
}

Atlas_Fast_Slot :: struct {
	key:   u64,
	entry: Glyph_Entry,
}

Ascii_Glyph :: struct {
	uv:    [4]f32,
	off_x: f32,
	off_y: f32,
	w:     f32,
	h:     f32,
	page:  i16, // -1 = uncached, >= 0 = page index
	_:     i16,
}

Ascii_Bucket :: struct {
	face_idx:    int,
	bucket:      u32,
	gen:         u32,
	pages_mask:  u16,
	single_page: i16, // -1 = none yet, -2 = multiple pages, >= 0 = sole page index
	glyphs:      [ASCII_COUNT][SUBPIXEL_BINS]Ascii_Glyph,
}

Atlas :: struct {
	pages:         [dynamic]Shelf_Page,
	entries:       map[u64]Glyph_Entry,
	latest:        map[u64]u64,
	fast:          []Atlas_Fast_Slot,
	ascii_buckets: [ASCII_GLYPH_BUCKETS]^Ascii_Bucket,
	ascii_used:    int,
	gen:           u32,
	format:        i32,
	// Px of the first page; the next ones are up to 4 times that.
	first_size:    i32,
	keep_pages:    int,
	max_pages:     int,
	// The last frame that found no room for a glyph, and whether to start again with empty pages:
	// what is left of older screens may be what fills them.
	full_frame:    u64,
	repack:        bool,
	repacked:      bool,
}

ascii_bucket_reset :: proc(ab: ^Ascii_Bucket, gen: u32) {
	ab.gen = gen
	ab.pages_mask = 0
	ab.single_page = -1
	for &row in ab.glyphs {
		for &g in row {
			g.page = -1
		}
	}
}

atlas_ascii_bucket :: proc(atlas: ^Atlas, face_idx: int, bucket: u32) -> ^Ascii_Bucket {
	for i in 0 ..< atlas.ascii_used {
		ab := atlas.ascii_buckets[i]
		if ab.face_idx == face_idx && ab.bucket == bucket {
			if i > 0 {
				atlas.ascii_buckets[i] = atlas.ascii_buckets[0]
				atlas.ascii_buckets[0] = ab
			}
			if ab.gen != atlas.gen {
				ascii_bucket_reset(ab, atlas.gen)
			}
			return ab
		}
	}
	ab: ^Ascii_Bucket
	if atlas.ascii_used < ASCII_GLYPH_BUCKETS {
		ab = new(Ascii_Bucket)
		idx := atlas.ascii_used
		atlas.ascii_used += 1
		atlas.ascii_buckets[idx] = atlas.ascii_buckets[0]
		atlas.ascii_buckets[0] = ab
	} else {
		ab = atlas.ascii_buckets[ASCII_GLYPH_BUCKETS - 1]
		atlas.ascii_buckets[ASCII_GLYPH_BUCKETS - 1] = atlas.ascii_buckets[0]
		atlas.ascii_buckets[0] = ab
	}
	ab.face_idx = face_idx
	ab.bucket = bucket
	ascii_bucket_reset(ab, atlas.gen)
	return ab
}

atlas_fast_index :: #force_inline proc(face_idx: int, glyph, bucket, bin: u32) -> u32 {
	return (((glyph << 2) | bin) ~ (bucket * 7919) ~ (u32(face_idx) * 389)) & ATLAS_FAST_MASK
}

Outline :: struct {
	outline: ^freetype.FT_Outline,
}

Cell_Box :: struct {
	x0, y0, x1, y1: i32,
}

atlas_init :: proc(atlas: ^Atlas, format: i32 = TEX_R8, keep_pages := ATLAS_PAGES) {
	atlas.format = format
	atlas.first_size = FIRST_PAGE_SIZE
	atlas.keep_pages = keep_pages
	atlas.max_pages = MAX_PAGES
	atlas.pages = make([dynamic]Shelf_Page, 0, MAX_PAGES)
	if format == TEX_R8 {
		atlas.entries = make(map[u64]Glyph_Entry, 256)
		atlas.latest = make(map[u64]u64, 64)
		atlas.fast = make([]Atlas_Fast_Slot, ATLAS_FAST_SIZE)
	}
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
	delete(atlas.fast)
	for i in 0 ..< atlas.ascii_used {
		free(atlas.ascii_buckets[i])
		atlas.ascii_buckets[i] = nil
	}
	atlas.ascii_used = 0
}

atlas_reset :: proc(renderer: ^Renderer, atlas: ^Atlas) {
	atlas.gen += 1
	clear(&atlas.entries)
	clear(&atlas.latest)
	if len(atlas.fast) > 0 do slice.zero(atlas.fast)
	for &page in atlas.pages {
		page_reset(renderer, &page)
	}
}

atlas_begin_frame :: proc(renderer: ^Renderer, atlas: ^Atlas) {
	if len(atlas.entries) > MAX_ENTRIES {
		atlas_reset(renderer, atlas)
	}
	if atlas.repack {
		atlas.repack = false
		atlas.repacked = true
		atlas_reset(renderer, atlas)
	}
	if renderer.frame % PAGE_SWEEP_EVERY == 0 {
		atlas_trim(renderer, atlas, PAGE_IDLE_FRAMES)
	}
}

// Asks for one more frame, with empty pages, when this one found no room.
atlas_end_frame :: proc(renderer: ^Renderer, atlas: ^Atlas) {
	if atlas_full(renderer, atlas) {
		if !atlas.repacked {
			atlas.repack = true
			renderer.partial = true
		}
	} else if !renderer.partial {
		atlas.repacked = false
	}
}

// Whether this frame already found no room for a glyph.
atlas_full :: #force_inline proc(renderer: ^Renderer, atlas: ^Atlas) -> bool {
	return atlas.full_frame == renderer.frame
}

// Frees the pages past keep_pages that no frame drew from for that long. They keep their place in
// the list, empty.
atlas_trim :: proc(renderer: ^Renderer, atlas: ^Atlas, idle_frames: u64) {
	for page_idx in atlas.keep_pages ..< len(atlas.pages) {
		page := &atlas.pages[page_idx]
		if page.texture == 0 || page.last_frame + idle_frames >= renderer.frame do continue

		atlas.gen += 1
		page_reset(renderer, page)
		gpu_delete_texture(renderer, page.texture)
		delete(page.data)
		page.texture = 0
		page.size = 0
		page.data = nil
	}
}

@(private)
page_reset :: proc(renderer: ^Renderer, page: ^Shelf_Page) {
	clear(&page.shelves)
	page.shelf_y = 1
	page.gen += 1
	gpu_texture_bump(renderer, page.texture)
}

@(private)
page_alloc :: proc(
	renderer: ^Renderer,
	atlas: ^Atlas,
	page: ^Shelf_Page,
	w, h: i32,
) -> (
	x, y: i32,
	ok: bool,
) {
	for &shelf in page.shelves {
		fits_height := h <= shelf.h && h + h / 4 + 8 >= shelf.h
		fits_width := shelf.x + w < page.size
		if fits_height && fits_width {
			cell_x := shelf.x
			shelf.x += w + 1
			return cell_x, shelf.y, true
		}
	}

	shelf_h := (h + 7) &~ 7
	if w + 2 > page.size || page.shelf_y + shelf_h >= page.size do return 0, 0, false

	page_rows_clear(renderer, atlas, page, page.shelf_y - 1, shelf_h + 2)
	append(&page.shelves, Shelf{y = page.shelf_y, h = shelf_h, x = w + 2})
	cell_y := page.shelf_y
	page.shelf_y += shelf_h + 1
	return 1, cell_y, true
}

// What the page held before would show in the blank px around the cells.
@(private)
page_rows_clear :: proc(renderer: ^Renderer, atlas: ^Atlas, page: ^Shelf_Page, y, rows: i32) {
	invariant(y >= 0 && rows >= 0 && y + rows <= page.size, "dui: cleared rows are outside the glyph page")
	row_bytes := int(page.size * atlas_pixel_bytes(atlas))
	if len(page.data) > 0 {
		slice.zero(page.data[int(y) * row_bytes:][:int(rows) * row_bytes])
		page.dirty_y0 = min(page.dirty_y0, y)
		page.dirty_y1 = max(page.dirty_y1, y + rows)
		return
	}

	blank := make([]u8, int(rows) * row_bytes, context.temp_allocator)
	gpu_texture_upload(
		renderer,
		page.texture,
		0,
		y,
		page.size,
		rows,
		atlas.format,
		raw_data(blank),
	)
}

// Makes a page a w by h cell fits in, when there are fewer than limit.
@(private)
page_new :: proc(renderer: ^Renderer, atlas: ^Atlas, w, h: i32, limit: int) -> (int, bool) {
	page_idx := len(atlas.pages)
	for page, i in atlas.pages {
		if page.texture == 0 {
			page_idx = i
			break
		}
	}
	if page_idx >= limit do return 0, false

	page_size := atlas.first_size << u32(min(page_idx, 2))
	need := max(w, (h + 7) &~ 7) + 2
	for page_size < need && page_size < ATLAS_SIZE {
		page_size *= 2
	}
	invariant(page_size >= need, "dui: new glyph page is smaller than its cell")
	invariant(page_size <= ATLAS_SIZE, "dui: new glyph page is larger than the atlas size")
	texture := gpu_create_texture(renderer, page_size, page_size, atlas.format)
	if texture == 0 do return 0, false

	if page_idx == len(atlas.pages) {
		new_page := Shelf_Page {
			gen     = atlas.gen,
			shelves = make([dynamic]Shelf, 0, 32),
			shelf_y = 1,
		}
		append(&atlas.pages, new_page)
	}
	page := &atlas.pages[page_idx]
	page.texture = texture
	page.size = page_size
	page.last_frame = renderer.frame
	page.dirty_y0 = max(i32)
	page.dirty_y1 = 0
	if !gpu_texture_is_shared(renderer, texture) {
		page.data = make([]u8, int(page_size) * int(page_size) * int(atlas_pixel_bytes(atlas)))
	}
	return page_idx, true
}

// The page to empty for a w by h cell. A page this frame or the last one drew from is likely still
// on the screen.
@(private)
page_oldest :: proc(renderer: ^Renderer, atlas: ^Atlas, w, h: i32) -> (int, bool) {
	oldest := -1
	for candidate, page_idx in atlas.pages {
		if candidate.last_frame + 1 >= renderer.frame do continue
		if max(w, (h + 7) &~ 7) + 2 > candidate.size do continue

		if oldest < 0 || candidate.last_frame < atlas.pages[oldest].last_frame {
			oldest = page_idx
		}
	}
	return oldest, oldest >= 0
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
		if x, y, ok = page_alloc(renderer, atlas, &atlas.pages[page_idx], w, h); ok {
			return page_idx, x, y, true
		}
	}

	page, ok = page_new(renderer, atlas, w, h, atlas.keep_pages)
	if !ok {
		page, ok = page_oldest(renderer, atlas, w, h)
		if ok {
			atlas.gen += 1
			page_reset(renderer, &atlas.pages[page])
		}
	}
	if !ok {
		page, ok = page_new(renderer, atlas, w, h, atlas.max_pages)
	}
	if !ok {
		atlas.full_frame = renderer.frame
		return 0, 0, 0, false
	}

	x, y, ok = page_alloc(renderer, atlas, &atlas.pages[page], w, h)
	return page, x, y, ok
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
	size, bucket := glyph_bucket(em)
	return atlas_glyph_bucketed(renderer, face_idx, glyph, size, bucket, bin)
}

atlas_glyph_bucketed :: proc(
	renderer: ^Renderer,
	face_idx: int,
	glyph: u32,
	size: f32,
	bucket: u32,
	bin: u32,
) -> (
	entry: Glyph_Entry,
	ok: bool,
) {
	atlas := &renderer.atlas
	key := u64(face_idx) << 48 | u64(glyph) << 32 | u64(bucket) << 2 | u64(bin)
	fast_idx := atlas_fast_index(face_idx, glyph, bucket, bin)
	if len(atlas.fast) > 0 {
		slot := &atlas.fast[fast_idx]
		if slot.key == key && (slot.entry.page == NO_CELL || slot.entry.size != 0) {
			if slot.entry.page == NO_CELL do return {}, false
			invariant(int(slot.entry.page) < len(atlas.pages), "dui: fast glyph slot points past the glyph pages")
			cached_page := &atlas.pages[slot.entry.page]
			if cached_page.gen == slot.entry.gen {
				if cached_page.last_frame != renderer.frame {
					cached_page.last_frame = renderer.frame
				}
				return slot.entry, true
			}
		}
	}

	return atlas_glyph_slow(renderer, face_idx, glyph, size, key, fast_idx)
}

atlas_glyph_slow :: proc(
	renderer: ^Renderer,
	face_idx: int,
	glyph: u32,
	size: f32,
	key: u64,
	fast_idx: u32,
) -> (
	entry: Glyph_Entry,
	ok: bool,
) {
	atlas := &renderer.atlas
	bin := u32(key & 3)

	if cached, found := atlas.entries[key]; found {
		if cached.page == NO_CELL {
			if len(atlas.fast) > 0 do atlas.fast[fast_idx] = {key, cached}
			return {}, false
		}

		invariant(int(cached.page) < len(atlas.pages), "dui: cached glyph entry points past the glyph pages")
		cached_page := &atlas.pages[cached.page]
		if cached_page.gen == cached.gen {
			cached_page.last_frame = renderer.frame
			if len(atlas.fast) > 0 do atlas.fast[fast_idx] = {key, cached}
			return cached, true
		}
	}

	// The newest raster of the glyph at any size stands in, scaled, while zooming or over budget.
	glyph_key := u64(face_idx) << 32 | u64(glyph)
	latest: Glyph_Entry
	has_latest := false
	if latest_key, found := atlas.latest[glyph_key]; found {
		cached, has_cached := atlas.entries[latest_key]
		if has_cached && cached.page != NO_CELL {
			invariant(int(cached.page) < len(atlas.pages), "dui: latest glyph entry points past the glyph pages")
		}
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

	if atlas_full(renderer, atlas) do return {}, false

	if raster_budget_spent(renderer) {
		if has_latest do atlas.pages[latest.page].last_frame = renderer.frame
		return latest, has_latest
	}

	sched_unit_begin(&renderer.sched, UNIT_GLYPH)
	defer sched_unit_end(&renderer.sched)

	face := &renderer.fonts.faces[face_idx]
	outline, has_outline := glyph_outline(face, glyph)
	if !has_outline {
		empty := Glyph_Entry {
			page = NO_CELL,
		}
		atlas.entries[key] = empty
		if len(atlas.fast) > 0 do atlas.fast[fast_idx] = {key, empty}
		return {}, false
	}

	scale := size * face.em_per_unit
	shift_x := f32(bin) / SUBPIXEL_BINS
	box := outline_box(outline, scale, shift_x)
	w := min(box.x1 - box.x0, CELL_MAX)
	h := min(box.y1 - box.y0, CELL_MAX)
	if w <= 0 || h <= 0 {
		empty := Glyph_Entry {
			page = NO_CELL,
		}
		atlas.entries[key] = empty
		if len(atlas.fast) > 0 do atlas.fast[fast_idx] = {key, empty}
		return {}, false
	}

	page_idx, x, y := shelf_alloc(renderer, atlas, w, h) or_return

	invariant(page_idx >= 0 && page_idx < len(atlas.pages), "dui: glyph page index is out of range")
	page := &atlas.pages[page_idx]
	invariant(x >= 0 && y >= 0 && x + w <= page.size && y + h <= page.size, "dui: glyph cell does not fit in its page")
	raster_outline(renderer, page, outline, scale, shift_x, box.x0, box.y0, x, y, w, h)
	page.last_frame = renderer.frame

	entry = Glyph_Entry {
		gen      = page.gen,
		size     = size,
		page     = u16(page_idx),
		x        = u16(x),
		y        = u16(y),
		w        = u16(w),
		h        = u16(h),
		offset_x = i16(box.x0),
		offset_y = i16(box.y0),
	}
	invariant(int(entry.page) == page_idx && entry.gen == page.gen, "dui: glyph entry does not match its page")
	atlas.entries[key] = entry
	atlas.latest[glyph_key] = key
	if len(atlas.fast) > 0 do atlas.fast[fast_idx] = {key, entry}
	return entry, true
}

raster_budget_spent :: proc(renderer: ^Renderer) -> bool {
	if sched_room(&renderer.sched, UNIT_GLYPH) do return false

	renderer.partial = true
	return true
}

atlas_upload :: proc(renderer: ^Renderer, atlas: ^Atlas) {
	for &page in atlas.pages {
		if len(page.data) == 0 || page.dirty_y0 >= page.dirty_y1 do continue

		invariant(page.texture != 0, "dui: dirty glyph page has no texture")
		invariant(page.dirty_y0 >= 0 && page.dirty_y0 < page.dirty_y1 && page.dirty_y1 <= page.size, "dui: dirty rows are outside the glyph page")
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

	if len(page.data) == 0 {
		cell_bytes := int(w * h)
		if cap(scratch.pixels) < cell_bytes {
			reserve(&scratch.pixels, max(cell_bytes, 4096))
		}
		non_zero_resize(&scratch.pixels, cell_bytes)
		slice.zero(scratch.pixels[:cell_bytes])

		target := freetype.FT_Bitmap {
			rows       = c.uint(h),
			width      = c.uint(w),
			pitch      = c.int(w),
			buffer     = raw_data(scratch.pixels),
			num_grays  = 256,
			pixel_mode = freetype.FT_PIXEL_MODE_GRAY,
		}
		params := freetype.FT_Raster_Params {
			target = &target,
			source = &outline,
			flags  = freetype.FT_RASTER_FLAG_AA,
		}
		_ = freetype.FT_Outline_Render(renderer.fonts.library, &outline, &params)
		gpu_texture_upload(renderer, page.texture, x, y, w, h, TEX_R8, raw_data(scratch.pixels))
		return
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
	pixels:   [dynamic]u8,
}

raster_scratch_destroy :: proc(scratch: ^Raster_Scratch) {
	delete(scratch.points)
	delete(scratch.tags)
	delete(scratch.contours)
	delete(scratch.pixels)
}
