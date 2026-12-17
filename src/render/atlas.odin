package renderer

import "app:prof"
import "core:math"
import "core:mem"
import "libs:dui"

ATLAS_SIZE :: 2048
MAX_PAGES :: 8 // 8 R8 pages = 32 MiB of GPU memory at most
MAX_ENTRIES :: 100_000

// Glyphs are rasterised by FreeType at the on-screen size, quantised into buckets:
// half-pixel steps up to 48px, then 2^(1/12) steps up to RASTER_CAP. Above the cap a bitmap is
// magnified and sharpened in the shader.
BUCKET_LINEAR_MAX :: 48
RASTER_CAP :: 1024
SUBPIXEL_MAX :: 48 // horizontal subpixel variants only where they are visible
SUBPIXEL_BINS :: 4
// While the zoom is moving, a cached raster within this scale of the wanted size is drawn
// scaled instead of rasterising a new one; the exact size follows once the zoom settles.
ZOOM_REUSE :: 1.5

Shelf :: struct {
	y, h, x: i32,
}

// A texture filled with shelf packing. Glyph and SVG atlases evict whole pages (LRU), never a
// page used by the current frame because its cells are already in the batch.
Shelf_Page :: struct {
	texture:    u32,
	size:       i32,
	gen:        u32,
	shelves:    [dynamic]Shelf,
	shelf_y:    i32,
	last_frame: u64,
	// Glyph pages keep their pixels in memory (rasterised straight into them) and upload the
	// rows that changed once per frame.
	data:       []u8,
	dirty_y0:   i32,
	dirty_y1:   i32,
}

Shelf_Pages :: struct {
	pages:     [dynamic]Shelf_Page,
	max_pages: int,
	size:      i32,
	format:    i32,
	mirror:    bool, // pages hold a CPU copy of their pixels
	allocator: mem.Allocator,
}

shelf_pages_init :: proc(
	shelf_pages: ^Shelf_Pages,
	max_pages: int,
	size: i32,
	format: i32,
	mirror: bool,
	allocator: mem.Allocator,
) {
	shelf_pages^ = {
		pages     = make([dynamic]Shelf_Page, 0, max_pages, allocator),
		max_pages = max_pages,
		size      = size,
		format    = format,
		mirror    = mirror,
		allocator = allocator,
	}
}

// Forgets every page without deleting textures (used after a lost GPU device).
shelf_pages_drop :: proc(shelf_pages: ^Shelf_Pages) {
	for &page in shelf_pages.pages {
		delete(page.shelves)
		delete(page.data, shelf_pages.allocator)
	}

	clear(&shelf_pages.pages)
}

shelf_pages_reset :: proc(shelf_pages: ^Shelf_Pages) {
	for &page in shelf_pages.pages {
		page_reset(&page)
	}
}

@(private = "file")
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
	if page.shelf_y + shelf_h > page.size {
		return 0, 0, false
	}

	new_shelf := Shelf {
		y = page.shelf_y,
		h = shelf_h,
		x = w + 1,
	}
	append(&page.shelves, new_shelf)

	cell_y := page.shelf_y
	page.shelf_y += shelf_h + 1

	return 0, cell_y, true
}

@(private = "file")
page_reset :: proc(page: ^Shelf_Page) {
	clear(&page.shelves)
	page.shelf_y = 0
	page.gen += 1
	gpu_texture_bump(page.texture)
	resources_changed()
}

// Finds room for a w*h cell, growing to max_pages and then evicting the least recently used
// page that the current frame has not touched.
shelf_alloc :: proc(
	shelf_pages: ^Shelf_Pages,
	w, h: i32,
	lo := 0,
	hi := -1,
) -> (
	page: int,
	x, y: i32,
	ok: bool,
) {
	hi := hi
	if hi < 0 do hi = shelf_pages.max_pages

	for i in lo ..< min(hi, len(shelf_pages.pages)) {
		if x, y, ok = page_alloc(&shelf_pages.pages[i], w, h); ok {
			return i, x, y, true
		}
	}

	for len(shelf_pages.pages) < hi {
		texture := gpu_create_texture(shelf_pages.size, shelf_pages.size, shelf_pages.format)
		shelves := make([dynamic]Shelf, 0, 64, shelf_pages.allocator)
		data: []u8
		if shelf_pages.mirror {
			data = make([]u8, int(shelf_pages.size * shelf_pages.size), shelf_pages.allocator)
		}

		new_page := Shelf_Page {
			texture  = texture,
			size     = shelf_pages.size,
			shelves  = shelves,
			data     = data,
			dirty_y0 = max(i32),
		}
		append(&shelf_pages.pages, new_page)

		page = len(shelf_pages.pages) - 1
		if page >= lo {
			x, y, ok = page_alloc(&shelf_pages.pages[page], w, h)
			return page, x, y, ok
		}
	}

	oldest := -1
	for i in lo ..< hi {
		candidate := &shelf_pages.pages[i]
		if candidate.last_frame >= state.frame_index {
			continue
		}

		if oldest < 0 || candidate.last_frame < shelf_pages.pages[oldest].last_frame {
			oldest = i
		}
	}

	if oldest < 0 do return 0, 0, 0, false

	oldest_page := &shelf_pages.pages[oldest]
	page_reset(oldest_page)
	x, y, ok = page_alloc(oldest_page, w, h)

	return oldest, x, y, ok
}

Glyph_Entry :: struct {
	page:               u16,
	gen:                u32,
	x, y:               u16,
	w, h:               u16,
	offset_x, offset_y: i16, // cell top-left relative to the pen at the baseline, in bucket px
	size:               f32, // em size the cell was rasterised at
}

// Direct-mapped front for Atlas.entries: the key's low bits (bucket and bin) and glyph bits
// spread through a multiply; empty slots have key 0 (real keys are never 0, bucket >= 16).
GLYPH_CACHE_BITS :: 12
GLYPH_CACHE_SIZE :: 1 << GLYPH_CACHE_BITS

Glyph_Cache_Entry :: struct {
	key:   u64,
	entry: Glyph_Entry,
}

Atlas :: struct {
	using shelf: Shelf_Pages,
	entries:     map[u64]Glyph_Entry,
	latest:      map[u64]u64, // (font, glyph) -> key of the newest raster, used while over budget
	cache:       []Glyph_Cache_Entry,
}

atlas_init :: proc(atlas: ^Atlas, allocator: mem.Allocator) {
	shelf_pages_init(&atlas.shelf, MAX_PAGES, ATLAS_SIZE, TEX_R8, true, allocator)
	atlas.entries = make(map[u64]Glyph_Entry, 4096, allocator)
	atlas.latest = make(map[u64]u64, 1024, allocator)
	atlas.cache = make([]Glyph_Cache_Entry, GLYPH_CACHE_SIZE, allocator)
}

@(private = "file")
glyph_cache_slot :: #force_inline proc(
	cache: []Glyph_Cache_Entry,
	key: u64,
) -> ^Glyph_Cache_Entry {
	index := int((key * 0x9E3779B97F4A7C15) >> (64 - GLYPH_CACHE_BITS))
	return &cache[index]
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

note_cell :: proc(em, size: f32) {
	want, _ := glyph_bucket(em)
	state.cell_magnification = max(state.cell_magnification, want / size)
}

zoom_reuse :: proc(want, have: f32) -> bool {
	max_magnify: f32 = ZOOM_REUSE
	if state.recording do max_magnify = LIVE_MAGNIFY

	return(
		state.zooming &&
		!state.picturing &&
		want <= have * max_magnify &&
		have <= want * ZOOM_REUSE \
	)
}

atlas_begin_frame :: proc(atlas: ^Atlas) {
	if len(atlas.entries) > MAX_ENTRIES {
		clear(&atlas.entries)
		clear(&atlas.latest)
		for &slot in atlas.cache do slot = {}
		shelf_pages_reset(&atlas.shelf)
	}
}

NO_CELL :: max(u16) // cached marker: the glyph has no outline (blanks), nothing to draw

// Returns the cell for a glyph at `em` device px, rasterising it if needed. While over the
// per-frame budget it returns the newest cell of any size (the caller scales it) and asks for
// another frame, so zooming stays smooth and sharpens progressively.
atlas_glyph :: proc(
	atlas: ^Atlas,
	font: int,
	glyph: u32,
	em: f32,
	bin: u32,
) -> (
	entry: Glyph_Entry,
	ok: bool,
) {
	size, bucket := glyph_bucket(em)
	key := u64(font) << 48 | u64(glyph) << 32 | u64(bucket) << 2 | u64(bin)
	slot := glyph_cache_slot(atlas.cache, key)

	if slot.key == key {
		cached := slot.entry
		if cached.page == NO_CELL do return {}, false

		cached_page := &atlas.pages[cached.page]
		if cached_page.gen == cached.gen {
			cached_page.last_frame = state.frame_index
			return cached, true
		}
	}

	if cached, found := atlas.entries[key]; found {
		if cached.page == NO_CELL {
			slot^ = {key, cached}
			return {}, false
		}

		cached_page := &atlas.pages[cached.page]
		if cached_page.gen == cached.gen {
			cached_page.last_frame = state.frame_index
			slot^ = {key, cached}
			return cached, true
		}
	}

	font_glyph_key := u64(font) << 32 | u64(glyph)
	latest: Glyph_Entry
	has_latest := false
	if latest_key, found := atlas.latest[font_glyph_key]; found {
		latest_cached, has_cached := atlas.entries[latest_key]
		if has_cached &&
		   latest_cached.page != NO_CELL &&
		   atlas.pages[latest_cached.page].gen == latest_cached.gen {
			latest = latest_cached
			has_latest = true
		}
	}

	if has_latest && zoom_reuse(size, latest.size) {
		atlas.pages[latest.page].last_frame = state.frame_index
		state.more_frames = true
		return latest, true
	}

	if !state.ui_text && raster_budget_spent(dui.UNIT_GLYPH) {
		if has_latest {
			atlas.pages[latest.page].last_frame = state.frame_index
		}

		state.cell_gap ||= !has_latest
		return latest, has_latest
	}

	prof.zone("glyph raster")
	raster_start := host_now()
	defer state.stats.raster_us += u32((host_now() - raster_start) * 1000)
	dui.sched_unit_begin(sched, dui.UNIT_GLYPH)
	defer dui.sched_unit_end(sched)

	font_face := &state.fonts[font]
	if font_face.state != .Ready do return {}, false

	outline, has_outline := glyph_outline(font_face, glyph)
	if !has_outline {
		blank := Glyph_Entry {
			page = NO_CELL,
		}
		atlas.entries[key] = blank
		slot^ = {key, blank}
		return {}, false
	}

	scale := size * font_face.em_per_unit
	shift_x := f32(bin) / SUBPIXEL_BINS
	box := outline_box(outline, scale, shift_x)
	w := min(box.x1 - box.x0, ATLAS_SIZE)
	h := min(box.y1 - box.y0, ATLAS_SIZE)
	if w <= 0 || h <= 0 {
		blank := Glyph_Entry {
			page = NO_CELL,
		}
		atlas.entries[key] = blank
		slot^ = {key, blank}
		return {}, false
	}

	page_idx, x, y := shelf_alloc(&atlas.shelf, w, h) or_return

	page := &atlas.pages[page_idx]
	raster_outline(page, outline, scale, shift_x, box.x0, box.y0, x, y, w, h)
	page.last_frame = state.frame_index
	state.stats.glyphs_rastered += 1
	state.stats.raster_px += u32(w * h)
	state.stats.max_glyph_px = max(state.stats.max_glyph_px, u32(size))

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
	atlas.latest[font_glyph_key] = key
	slot^ = {key, entry}

	return entry, true
}

// Uploads the rows of every glyph page that were rasterised into since the last call.
atlas_upload :: proc(atlas: ^Atlas) {
	for &page in atlas.pages {
		if page.dirty_y0 >= page.dirty_y1 {
			continue
		}

		rows := page.dirty_y1 - page.dirty_y0
		first_dirty_pixel := &page.data[int(page.dirty_y0 * page.size)]
		gpu_texture_upload(
			page.texture,
			0,
			page.dirty_y0,
			page.size,
			rows,
			TEX_R8,
			first_dirty_pixel,
			int(rows * page.size),
		)

		page.dirty_y0 = max(i32)
		page.dirty_y1 = 0
	}
}

// Rasters are deferrable: without room in the frame, callers draw what they already have and a
// frame is asked.
raster_budget_spent :: proc(kind: dui.Unit_Kind) -> bool {
	if dui.sched_room(sched, kind) do return false

	state.glyph_budget_hit = true
	state.more_frames = true
	state.partial = true
	return true
}

cache_bytes :: proc() -> int {
	total :=
		len(state.atlas.entries) * (size_of(u64) + size_of(Glyph_Entry)) +
		len(state.atlas.latest) * 16 +
		len(state.atlas.cache) * size_of(Glyph_Cache_Entry)
	for &file in state.files {
		total += len(file.data)
	}

	total += len(state.shaper.pool) * size_of(Shaped_Glyph) + len(state.shaper.cache) * 24
	for &page in state.atlas.pages {
		total += len(page.data)
	}

	total += cap(state.batch.instances) * size_of(Instance)
	total += len(state.svg_cache.entries) * (size_of(u64) + size_of(Svg_Raster))
	total +=
		cap(state.glyph_store.curves) * size_of([4]f32) +
		cap(state.glyph_store.bands) * size_of(u32)
	total +=
		(len(state.glyph_store.glyphs) + len(state.glyph_store.colors)) *
		(size_of(u64) + size_of(Vector_Glyph))

	return total
}
