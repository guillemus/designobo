package renderer

import "../prof"
import "base:runtime"
import "core:math"
import "core:mem"
import "core:strings"

// SVG nodes are parsed once by resvg (svgr.odin) and rasterised at the size they cover on
// screen. Small rasters share RGBA atlas pages so a screen full of icons stays one draw
// call; large ones get their own texture under a byte budget. Both are evictable.
SVG_PAGE_SIZE :: 1024
SVG_MAX_PAGES :: 6 // 6 RGBA pages = 24 MiB
SVG_ATLAS_MAX :: 256 // rasters with a side above this get a dedicated texture
SVG_EXACT_MAX :: 128 // up to here rasters match the on-screen size to the device pixel
SVG_RASTER_CAP :: 2048 // above this the raster is magnified
SVG_BIG_BUDGET :: 64 << 20
SVG_BIG_KEEP :: 16 << 20
SVG_BIG_IDLE :: 60
// A new dedicated raster that replaces an older size is drawn in bands of about this many pixels,
// as many as the frame has room for; the old raster stays up meanwhile.
// One full-screen svg with gradients takes tens of ms, which made zooming stutter.
SVG_BAND_PX :: 32 << 10

Svg :: struct {
	key:     string, // owned: markup + '\x00' + color, also the intern key
	color:   Color, // currentColor
	doc:     Svgr_Doc, // parsed on first draw; nil before and when the markup failed
	failed:  bool,
	used:    bool, // sweep mark
	latest:  u64, // newest raster, drawn scaled while over the raster budget
	pinned:  bool, // the app's chrome draws it: no frame holds it, the sweep keeps it
	band_ms: f32,
}

Svg_Raster :: struct {
	texture:    u32,
	page:       i32, // -1 = dedicated texture
	gen:        u32,
	x, y, w, h: i32,
	rows:       i32, // rows drawn so far; the raster is complete at h
	last_frame: u64,
	band_ms:    f32,
}

Svg_Cache :: struct {
	using shelf: Shelf_Pages,
	entries:     map[u64]Svg_Raster,
	big_bytes:   int,
}

svg_cache_init :: proc(c: ^Svg_Cache) {
	a := context.allocator
	shelf_pages_init(&c.shelf, SVG_MAX_PAGES, SVG_PAGE_SIZE, TEX_RGBA8, false, a)
	c.entries = make(map[u64]Svg_Raster, 256, a)
}

svg_intern :: proc(markup: string, color: Color) -> int {
	buf: [8]u8
	tail := [5]u8{0, color.r, color.g, color.b, color.a}
	copy(buf[:], tail[:])
	key := strings.concatenate({markup, string(buf[:5])}, mem.dynamic_arena_allocator(&st.parse_arena))

	if id, ok := st.svg_ids[key]; ok {
		st.svgs[id].used = true
		return id
	}

	owned := strings.clone(key, st.alloc)
	rec := Svg {
		key   = owned,
		color = color,
		used  = true,
	}

	id: int
	if n := len(st.svg_free); n > 0 {
		id = st.svg_free[n - 1]
		pop(&st.svg_free)
		st.svgs[id] = rec
	} else {
		id = len(st.svgs)
		append(&st.svgs, rec)
	}

	st.svg_ids[owned] = id
	return id
}

svg_markup :: proc(s: ^Svg) -> string {
	return s.key[:len(s.key) - 5]
}

svg_release :: proc(id: int) {
	s := &st.svgs[id]
	svg_forget_rasters(u64(id))

	if s.doc != nil {
		svgr_free(s.doc)
	}

	delete_key(&st.svg_ids, s.key)
	delete(s.key, st.alloc)
	s^ = {}
	append(&st.svg_free, id)
}

@(private = "file")
svg_forget_rasters :: proc(id: u64) {
	c := &st.svg_cache

	for {
		keys: [64]u64
		k := 0

		for key in c.entries {
			if key >> 40 == id {
				keys[k] = key
				k += 1
				if k == len(keys) {
					break
				}
			}
		}

		for key in keys[:k] {
			e := c.entries[key]
			if e.page < 0 {
				gpu_delete_texture(e.texture)
				c.big_bytes -= int(e.w * e.h * 4)
			}
			delete_key(&c.entries, key)
		}

		if k < len(keys) {
			return
		}
	}
}

// Raster size for a box of bw*bh device px: exact pixels for icon sizes so they map 1:1 onto
// the screen, then 2^(1/8) steps rounded up (at most ~9% minification), capped.
svg_raster_size :: proc(bw, bh: f32) -> (pw, ph: i32, exact: bool) {
	big := max(bw, bh)
	if big <= SVG_EXACT_MAX {
		return max(i32(math.round(bw)), 1), max(i32(math.round(bh)), 1), true
	}

	steps := math.ceil(math.log2(big / SVG_EXACT_MAX) * 8)
	target := min(SVG_EXACT_MAX * math.pow(2, steps / 8), SVG_RASTER_CAP)
	k := target / big
	return max(i32(math.round(bw * k)), 1), max(i32(math.round(bh * k)), 1), false
}

// Returns a raster of the svg at pw*ph, drawing it if needed. While over the per-frame raster
// budget, or while a new big raster is still being drawn, it falls back to the newest complete
// raster of any size and asks for another frame.
svg_raster :: proc(id: int, pw, ph: i32) -> (e: Svg_Raster, ok: bool) {
	c := &st.svg_cache
	s := &st.svgs[id]
	key := u64(id) << 40 | u64(pw) << 20 | u64(ph)
	latest, has_latest := &c.entries[s.latest]
	has_latest = has_latest && s.latest != 0 && svg_raster_valid(latest)

	if cached, found := &c.entries[key]; found && svg_raster_valid(cached) {
		svg_touch(cached)

		if cached.rows == cached.h {
			return cached^, true
		}

		return svg_draw_bands(s, key, cached, has_latest ? latest : nil)
	}

	if has_latest && zoom_reuse(f32(pw), f32(latest.w)) {
		svg_touch(latest)
		st.more_frames = true
		return latest^, true
	}

	if raster_budget_spent(.Svg) {
		if has_latest {
			svg_touch(latest)
			return latest^, true
		}
		st.cell_gap = true
		return {}, false
	}

	if pw > SVG_ATLAS_MAX || ph > SVG_ATLAS_MAX {
		svg_evict_big(int(pw * ph * 4))
		c.entries[key] = Svg_Raster {
			texture    = gpu_create_texture(pw, ph, TEX_RGBA8),
			page       = -1,
			w          = pw,
			h          = ph,
			last_frame = st.frame_index,
		}

		c.big_bytes += int(pw * ph * 4)

		// Eviction may have taken the old raster.
		latest, has_latest = &c.entries[s.latest]
		if has_latest && s.latest != 0 && svg_raster_valid(latest) {
			return svg_draw_bands(s, key, &c.entries[key], latest)
		}

		return svg_draw_bands(s, key, &c.entries[key], nil)
	}

	page, x, y, allocated := shelf_alloc(&c.shelf, pw, ph)
	if !allocated {
		return {}, false
	}

	p := &c.pages[page]
	p.last_frame = st.frame_index

	e = Svg_Raster {
		texture    = p.texture,
		page       = i32(page),
		gen        = p.gen,
		x          = x,
		y          = y,
		w          = pw,
		h          = ph,
		last_frame = st.frame_index,
	}

	svg_draw_rows(s, &e, ph)
	c.entries[key] = e
	s.latest = key
	return e, true
}

// Draws bands of an unfinished raster while the frame has room and returns it once complete,
// `latest` until then, or nothing when there is no older raster.
@(private = "file")
svg_draw_bands :: proc(s: ^Svg, key: u64, e, latest: ^Svg_Raster) -> (Svg_Raster, bool) {
	band := max(SVG_BAND_PX / e.w, 1)

	for e.rows < e.h {
		est := e.band_ms > 0 ? e.band_ms : s.band_ms
		room := est > 0 ? sched_room_ms(.Svg, f64(est) * 1.25) : sched_room(.Svg, int(band * e.w) / 4096)
		if !room do break
		svg_draw_rows(s, e, band)
	}

	if e.rows == e.h {
		s.latest = key
		return e^, true
	}

	st.more_frames = true
	st.partial = true
	if latest == nil {
		st.cell_gap = true
		return {}, false
	}
	svg_touch(latest)
	return latest^, true
}

// Rasterises and uploads the next `rows` rows of e.
@(private = "file")
svg_draw_rows :: proc(s: ^Svg, e: ^Svg_Raster, rows: i32) {
	n := min(rows, e.h - e.rows)
	t0 := host_now()
	sched_unit_begin(.Svg)
	defer sched_unit_end(int(n * e.w) / 4096)

	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	pixels := make([]u8, int(e.w * n * 4), context.temp_allocator)
	{
		prof.zone("svg raster")
		svgr_render(s.doc, u32(e.w), u32(e.h), u32(e.rows), u32(n), raw_data(pixels))
	}
	gpu_texture_upload(e.texture, e.x, e.y + e.rows, e.w, n, TEX_RGBA8, raw_data(pixels), len(pixels))

	e.rows += n
	e.band_ms = f32(host_now() - t0)
	s.band_ms = max(s.band_ms * 0.8, e.band_ms)
	st.stats.raster_us += u32((host_now() - t0) * 1000)
	st.stats.raster_px += u32(e.w * n)

	if e.rows == e.h {
		st.stats.svgs_rastered += 1
	}
}

@(private = "file")
svg_raster_valid :: #force_inline proc(e: ^Svg_Raster) -> bool {
	return e.page < 0 || st.svg_cache.pages[e.page].gen == e.gen
}

@(private = "file")
svg_touch :: #force_inline proc(e: ^Svg_Raster) {
	e.last_frame = st.frame_index
	if e.page >= 0 {
		st.svg_cache.pages[e.page].last_frame = st.frame_index
	}
}

// Deletes the least recently drawn dedicated rasters until `need` more bytes fit the budget.
@(private = "file")
svg_evict_big :: proc(need: int) {
	c := &st.svg_cache

	for c.big_bytes + need > SVG_BIG_BUDGET {
		oldest: u64
		found := false
		oldest_frame := st.frame_index

		for key, e in c.entries {
			if e.page < 0 && e.last_frame < oldest_frame {
				oldest, oldest_frame, found = key, e.last_frame, true
			}
		}

		if !found {
			return
		}

		e := c.entries[oldest]
		gpu_delete_texture(e.texture)
		c.big_bytes -= int(e.w * e.h * 4)
		delete_key(&c.entries, oldest)
	}
}

// Entries whose page was recycled are dead; drop them all once the map gets large.
svg_cache_begin_frame :: proc() {
	c := &st.svg_cache
	if len(c.entries) > 20_000 {
		for _, e in c.entries {
			if e.page < 0 {
				gpu_delete_texture(e.texture)
			}
		}

		clear(&c.entries)
		c.big_bytes = 0
		shelf_pages_reset(&c.shelf)

		for &s in st.svgs {
			s.latest = 0
		}
	}

	if st.zooming || c.big_bytes <= SVG_BIG_KEEP || st.frame_index % 30 != 0 do return
	idle := make([dynamic]u64, 0, 64, context.temp_allocator)
	for key, e in c.entries do if e.page < 0 && e.last_frame + SVG_BIG_IDLE < st.frame_index do append(&idle, key)
	for key in idle {
		e := c.entries[key]
		gpu_delete_texture(e.texture)
		c.big_bytes -= int(e.w * e.h * 4)
		delete_key(&c.entries, key)
	}
}

draw_svg :: proc(n: ^Node, box: Rect, cur: ^Clip_Frame, op: f32) {
	if n.svg < 0 {
		return
	}
	draw_svg_id(int(n.svg), box, cur, op)
}

draw_svg_id :: proc(id: int, box: Rect, cur: ^Clip_Frame, op: f32) {
	s := &st.svgs[id]

	if s.doc == nil && !s.failed {
		markup := svg_markup(s)
		s.doc = svgr_parse(raw_data(markup), len(markup), color_u32(s.color))
		s.failed = s.doc == nil
	}

	if s.doc == nil {
		return
	}

	pw, ph, exact := svg_raster_size(box.w, box.h)
	e, ok := svg_raster(id, pw, ph)

	if !ok {
		return
	}

	r := box
	if st.recording && e.w > 0 do st.cell_mag = max(st.cell_mag, f32(pw) / f32(e.w))
	if exact && e.w == pw && e.h == ph {
		// Same size as the screen: snap to device pixels so the raster is not resampled.
		r = {math.round(box.x), math.round(box.y), f32(pw), f32(ph)}
	}

	tex_w := e.page < 0 ? f32(e.w) : f32(SVG_PAGE_SIZE)
	tex_h := e.page < 0 ? f32(e.h) : f32(SVG_PAGE_SIZE)

	slot := batch_slot(&st.batch, e.texture)

	batch_push(
		&st.batch,
		Instance {
			rect = {r.x, r.y, r.w, r.h},
			clip = cur.clip,
			clip_radii = cur.radii,
			uv = {f32(e.x) / tex_w, f32(e.y) / tex_h, f32(e.x + e.w) / tex_w, f32(e.y + e.h) / tex_h},
			params = {1, 0, 0, op},
			meta = {u8(Instance_Kind.Rect), u8(Instance_Fill.Image), slot, 0},
		},
	)
}

color_u32 :: proc(c: Color) -> u32 {
	return u32(c.r) << 24 | u32(c.g) << 16 | u32(c.b) << 8 | u32(c.a)
}
