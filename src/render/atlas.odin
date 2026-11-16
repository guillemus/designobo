package renderer

import "core:math"
import "core:mem"

ATLAS_SIZE :: 2048
MAX_PAGES :: 8 // 8 R8 pages = 32 MiB of GPU memory at most
MAX_ENTRIES :: 100_000

// Glyphs are rasterised in wasm (FreeType) at the on-screen size, quantised into buckets:
// half-pixel steps up to 48px, then 2^(1/12) steps up to RASTER_CAP. Above the cap a bitmap is
// magnified and sharpened in the shader.
BUCKET_LINEAR_MAX :: 48
RASTER_CAP :: 1024
SUBPIXEL_MAX :: 48 // horizontal subpixel variants only where they are visible
SUBPIXEL_BINS :: 4
GLYPH_BUDGET_MS :: 6.0
// While the zoom is moving, a cached raster within this scale of the wanted size is drawn
// scaled instead of rasterising a new one; the exact size follows once the zoom settles.
ZOOM_REUSE :: 1.5
// A frame always rasterises this many glyphs and svgs, however slow it already was, so a slow
// frame cannot starve text of ever appearing.
RASTER_MIN_PER_FRAME :: 32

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
	// Glyph pages keep their pixels in wasm memory (rasterised straight into them) and upload the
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
	sp: ^Shelf_Pages,
	max_pages: int,
	size: i32,
	format: i32,
	mirror: bool,
	allocator: mem.Allocator,
) {
	sp^ = {
		pages     = make([dynamic]Shelf_Page, 0, max_pages, allocator),
		max_pages = max_pages,
		size      = size,
		format    = format,
		mirror    = mirror,
		allocator = allocator,
	}
}

// Forgets every page without deleting textures (used after a lost GPU device).
shelf_pages_drop :: proc(sp: ^Shelf_Pages) {
	for &p in sp.pages {
		delete(p.shelves)
		delete(p.data, sp.allocator)
	}
	clear(&sp.pages)
}

shelf_pages_reset :: proc(sp: ^Shelf_Pages) {
	for &p in sp.pages {
		page_reset(&p)
	}
}

@(private = "file")
page_alloc :: proc(p: ^Shelf_Page, w, h: i32) -> (x, y: i32, ok: bool) {
	for &s in p.shelves {
		if h <= s.h && h + h / 4 + 8 >= s.h && s.x + w <= p.size {
			x, y = s.x, s.y
			s.x += w + 1
			return x, y, true
		}
	}
	sh := (h + 7) &~ 7
	if p.shelf_y + sh > p.size {
		return
	}
	append(&p.shelves, Shelf{y = p.shelf_y, h = sh, x = w + 1})
	y = p.shelf_y
	p.shelf_y += sh + 1
	return 0, y, true
}

@(private = "file")
page_reset :: proc(p: ^Shelf_Page) {
	clear(&p.shelves)
	p.shelf_y = 0
	p.gen += 1
}

// Finds room for a w*h cell, growing to max_pages and then evicting the least recently used
// page that the current frame has not touched.
shelf_alloc :: proc(sp: ^Shelf_Pages, w, h: i32) -> (page: int, x, y: i32, ok: bool) {
	for &p, i in sp.pages {
		if x, y, ok = page_alloc(&p, w, h); ok {
			return i, x, y, true
		}
	}
	if len(sp.pages) < sp.max_pages {
		append(
			&sp.pages,
			Shelf_Page {
				texture = gpu_create_texture(sp.size, sp.size, sp.format),
				size = sp.size,
				shelves = make([dynamic]Shelf, 0, 64, sp.allocator),
				data = sp.mirror ? make([]u8, int(sp.size * sp.size), sp.allocator) : nil,
				dirty_y0 = max(i32),
			},
		)
		page = len(sp.pages) - 1
		x, y, ok = page_alloc(&sp.pages[page], w, h)
		return
	}
	oldest := -1
	for &p, i in sp.pages {
		if p.last_frame < st.frame_index && (oldest < 0 || p.last_frame < sp.pages[oldest].last_frame) {
			oldest = i
		}
	}
	if oldest < 0 {
		return
	}
	page_reset(&sp.pages[oldest])
	x, y, ok = page_alloc(&sp.pages[oldest], w, h)
	return oldest, x, y, ok
}

Glyph_Entry :: struct {
	page:   u16,
	gen:    u32,
	x, y:   u16,
	w, h:   u16,
	ox, oy: i16, // cell top-left relative to the pen at the baseline, in bucket px
	size:   f32, // em size the cell was rasterised at
}

Atlas :: struct {
	using shelf: Shelf_Pages,
	entries:     map[u64]Glyph_Entry,
	latest:      map[u64]u64, // (font, glyph) -> key of the newest raster, used while over budget
}

atlas_init :: proc(a: ^Atlas, allocator: mem.Allocator) {
	shelf_pages_init(&a.shelf, MAX_PAGES, ATLAS_SIZE, TEX_R8, true, allocator)
	a.entries = make(map[u64]Glyph_Entry, 4096, allocator)
	a.latest = make(map[u64]u64, 1024, allocator)
}

atlas_drop :: proc(a: ^Atlas) {
	shelf_pages_drop(&a.shelf)
	clear(&a.entries)
	clear(&a.latest)
}

glyph_bucket :: proc(em: f32) -> (size: f32, q: u32) {
	if em <= BUCKET_LINEAR_MAX {
		size = max(math.round(em * 2) / 2, 1)
	} else {
		steps := math.round(math.log2(em / BUCKET_LINEAR_MAX) * 12)
		size = min(BUCKET_LINEAR_MAX * math.pow(2, steps / 12), RASTER_CAP)
	}
	return size, u32(size * 16 + 0.5)
}

atlas_begin_frame :: proc(a: ^Atlas) {
	if len(a.entries) > MAX_ENTRIES {
		clear(&a.entries)
		clear(&a.latest)
		shelf_pages_reset(&a.shelf)
	}
}

NO_CELL :: max(u16) // cached marker: the glyph has no outline (blanks), nothing to draw

// Returns the cell for a glyph at `em` device px, rasterising it if needed. While over the
// per-frame budget it returns the newest cell of any size (the caller scales it) and asks for
// another frame, so zooming stays smooth and sharpens progressively.
atlas_glyph :: proc(a: ^Atlas, font: int, glyph: u32, em: f32, bin: u32) -> (e: Glyph_Entry, ok: bool) {
	size, q := glyph_bucket(em)
	key := u64(font) << 48 | u64(glyph) << 32 | u64(q) << 2 | u64(bin)
	if cached, found := a.entries[key]; found {
		if cached.page == NO_CELL {
			return {}, false
		}
		if a.pages[cached.page].gen == cached.gen {
			a.pages[cached.page].last_frame = st.frame_index
			return cached, true
		}
	}

	latest, has_latest := Glyph_Entry{}, false
	if key, found := a.latest[u64(font) << 32 | u64(glyph)]; found {
		if cached, found2 := a.entries[key];
		   found2 && cached.page != NO_CELL && a.pages[cached.page].gen == cached.gen {
			latest, has_latest = cached, true
		}
	}
	if has_latest && st.zooming && size <= latest.size * ZOOM_REUSE && latest.size <= size * ZOOM_REUSE {
		a.pages[latest.page].last_frame = st.frame_index
		st.more_frames = true
		return latest, true
	}
	if raster_budget_spent() {
		if has_latest {
			a.pages[latest.page].last_frame = st.frame_index
		}
		return latest, has_latest
	}

	t0 := host_now()
	defer st.stats.raster_us += u32((host_now() - t0) * 1000)
	f := &st.fonts[font]
	if f.state != .Ready {
		return {}, false
	}
	outline, has_outline := glyph_outline(f, glyph)
	if !has_outline {
		a.entries[key] = Glyph_Entry {
			page = NO_CELL,
		}
		return {}, false
	}

	scale := size * f.inv_upem
	shift_x := f32(bin) / SUBPIXEL_BINS
	box := outline_box(outline, scale, shift_x)
	w, h := min(box.x1 - box.x0, ATLAS_SIZE), min(box.y1 - box.y0, ATLAS_SIZE)
	if w <= 0 || h <= 0 {
		a.entries[key] = Glyph_Entry {
			page = NO_CELL,
		}
		return {}, false
	}

	page, x, y, allocated := shelf_alloc(&a.shelf, w, h)
	if !allocated {
		return {}, false
	}
	p := &a.pages[page]
	raster_outline(p, outline, scale, shift_x, box.x0, box.y0, x, y, w, h)
	p.last_frame = st.frame_index
	st.stats.glyphs_rastered += 1
	st.stats.raster_px += u32(w * h)
	st.stats.max_glyph_px = max(st.stats.max_glyph_px, u32(size))
	raster_noted()

	e = Glyph_Entry {
		page = u16(page),
		gen  = p.gen,
		x    = u16(x),
		y    = u16(y),
		w    = u16(w),
		h    = u16(h),
		ox   = i16(box.x0),
		oy   = i16(box.y0),
		size = size,
	}
	a.entries[key] = e
	a.latest[u64(font) << 32 | u64(glyph)] = key
	return e, true
}

// Uploads the rows of every glyph page that were rasterised into since the last call.
atlas_upload :: proc(a: ^Atlas) {
	for &p in a.pages {
		if p.dirty_y0 >= p.dirty_y1 {
			continue
		}
		rows := p.dirty_y1 - p.dirty_y0
		gpu_texture_upload(
			p.texture,
			0,
			p.dirty_y0,
			p.size,
			rows,
			TEX_R8,
			&p.data[int(p.dirty_y0 * p.size)],
			int(rows * p.size),
		)
		p.dirty_y0, p.dirty_y1 = max(i32), 0
	}
}

// Drops every raster of a font, e.g. when more of its glyphs arrived; they are drawn again on
// demand. The cells they held come back when their page is recycled.
atlas_forget_font :: proc(a: ^Atlas, font: int) {
	delete_font_keys(&a.entries, 48, font)
	delete_font_keys(&a.latest, 32, font)
}

// Rasterising shares one time budget per frame (glyphs and svgs), counted from the first
// raster, with a floor of RASTER_MIN_PER_FRAME so a frame that was slow before it got here
// still makes progress. Over budget, callers draw what they already have and a frame is asked.
raster_budget_spent :: proc() -> bool {
	if st.raster_count < RASTER_MIN_PER_FRAME || host_now() - st.raster_start <= GLYPH_BUDGET_MS {
		return false
	}
	st.glyph_budget_hit = true
	st.more_frames = true
	return true
}

raster_noted :: proc() {
	if st.raster_count == 0 {
		st.raster_start = host_now()
	}
	st.raster_count += 1
}

cache_bytes :: proc() -> int {
	n := len(st.atlas.entries) * (size_of(u64) + size_of(Glyph_Entry)) + len(st.atlas.latest) * 16
	for &file in st.files {
		n += len(file.data)
	}
	n += len(st.shaper.pool) * size_of(Shaped_Glyph) + len(st.shaper.cache) * 24
	for &p in st.atlas.pages {
		n += len(p.data)
	}
	n += cap(st.batch.instances) * size_of(Instance)
	n += len(st.svg_cache.entries) * (size_of(u64) + size_of(Svg_Raster))
	n += cap(st.glyph_store.curves) * size_of([4]f32) + cap(st.glyph_store.bands) * size_of(u32)
	n += (len(st.glyph_store.glyphs) + len(st.glyph_store.colors)) * (size_of(u64) + size_of(Vector_Glyph))
	return n
}
