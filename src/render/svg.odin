package renderer

import "app:design"
import "app:prof"
import "base:runtime"
import "core:math"
import "core:mem"
import "core:strings"
import "libs:dui"
import "libs:dui/libs/resvg"

// SVG nodes are parsed once by resvg and rasterised at the size they cover on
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
// Pixels rasterised per unit of scheduler weight.
SVG_PIXELS_PER_WEIGHT :: 4096
// A key ends in a zero byte and the four color bytes.
SVG_KEY_TAIL :: 5

Svg :: struct {
	key:       string, // owned: markup + '\x00' + color, also the intern key
	color:     Color, // currentColor
	doc:       resvg.Doc, // parsed on first draw; nil before and when the markup failed
	failed:    bool,
	used:      bool, // sweep mark
	latest:    u64, // newest raster, drawn scaled while over the raster budget
	pinned:    bool, // the app's chrome draws it: no frame holds it, the sweep keeps it
	band_ms:   f32,
	text:      design.Svg_Text, // read on first draw (svg_text_read)
	text_read: bool,
	view:      [2]f32, // the viewBox's size, which the drawing keeps the ratio of; 0 to fill the box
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

// A raster for an atlas page, waiting in Svg_Cache.upload_pixels for the frame's flush.
Svg_Upload :: struct {
	texture:      u32,
	x, y, w, h:   i32,
	pixels_start: int,
}

Svg_Cache :: struct {
	using shelf:   Shelf_Pages,
	entries:       map[u64]Svg_Raster,
	big_bytes:     int,
	uploads:       [dynamic]Svg_Upload,
	upload_pixels: [dynamic]u8,
}

svg_cache_init :: proc(cache: ^Svg_Cache) {
	allocator := context.allocator
	shelf_pages_init(&cache.shelf, SVG_MAX_PAGES, SVG_PAGE_SIZE, TEX_RGBA8, false, allocator)
	cache.entries = make(map[u64]Svg_Raster, 256, allocator)
	cache.uploads = make([dynamic]Svg_Upload, 0, 64, allocator)
	cache.upload_pixels = make([dynamic]u8, 0, 1 << 20, allocator)
}

svg_intern :: proc(markup: string, color: Color) -> int {
	main_only()

	buf: [8]u8
	tail := [SVG_KEY_TAIL]u8{0, color.r, color.g, color.b, color.a}
	copy(buf[:], tail[:])

	parse_allocator := mem.dynamic_arena_allocator(&state.parse_arena)
	key := strings.concatenate({markup, string(buf[:SVG_KEY_TAIL])}, parse_allocator)

	if id, ok := state.svg_ids[key]; ok {
		state.svgs[id].used = true
		return id
	}

	owned := strings.clone(key, state.allocator)
	svg := Svg {
		key   = owned,
		color = color,
		used  = true,
	}

	id: int
	if free_count := len(state.svg_free); free_count > 0 {
		id = state.svg_free[free_count - 1]
		pop(&state.svg_free)
		state.svgs[id] = svg
	} else {
		id = len(state.svgs)
		append(&state.svgs, svg)
	}

	state.svg_ids[owned] = id

	return id
}

svg_markup :: proc(svg: ^Svg) -> string {
	return svg.key[:len(svg.key) - SVG_KEY_TAIL]
}

svg_release :: proc(id: int) {
	main_only()

	svg := &state.svgs[id]
	svg_forget_rasters(u64(id))

	if svg.doc != nil do resvg.free(svg.doc)
	svg_text_release(svg)

	delete_key(&state.svg_ids, svg.key)
	delete(svg.key, state.allocator)
	svg^ = {}
	append(&state.svg_free, id)
}

@(private = "file")
svg_forget_rasters :: proc(id: u64) {
	cache := &state.svg_cache

	for {
		keys: [64]u64
		key_count := 0

		for key in cache.entries {
			if key >> 40 == id {
				keys[key_count] = key
				key_count += 1
				if key_count == len(keys) {
					break
				}
			}
		}

		for key in keys[:key_count] {
			raster := cache.entries[key]
			if raster.page < 0 {
				gpu_delete_texture(raster.texture)
				cache.big_bytes -= int(raster.w * raster.h * 4)
			}
			delete_key(&cache.entries, key)
		}

		if key_count < len(keys) do return
	}
}

// Raster size for a box of box_w*box_h device px: exact pixels for icon sizes so they map 1:1
// onto the screen, then 2^(1/8) steps rounded up (at most ~9% minification), capped.
svg_raster_size :: proc(box_w, box_h: f32) -> (raster_w, raster_h: i32, exact: bool) {
	longest_side := max(box_w, box_h)
	if longest_side <= SVG_EXACT_MAX {
		exact_w := max(i32(math.round(box_w)), 1)
		exact_h := max(i32(math.round(box_h)), 1)
		return exact_w, exact_h, true
	}

	steps := math.ceil(math.log2(longest_side / SVG_EXACT_MAX) * 8)
	target := min(SVG_EXACT_MAX * math.pow(2, steps / 8), SVG_RASTER_CAP)
	scale := target / longest_side
	scaled_w := max(i32(math.round(box_w * scale)), 1)
	scaled_h := max(i32(math.round(box_h * scale)), 1)

	return scaled_w, scaled_h, false
}

// Returns a raster of the svg at raster_w*raster_h, drawing it if needed. While over the
// per-frame raster budget, or while a new big raster is still being drawn, it falls back to the
// newest complete raster of any size and asks for another frame.
svg_raster :: proc(id: int, raster_w, raster_h: i32) -> (Svg_Raster, bool) {
	main_only()

	cache := &state.svg_cache
	svg := &state.svgs[id]
	key := u64(id) << 40 | u64(raster_w) << 20 | u64(raster_h)
	latest, has_latest := &cache.entries[svg.latest]
	has_latest = has_latest && svg.latest != 0 && svg_raster_valid(latest)

	cached, found := &cache.entries[key]
	if found && svg_raster_valid(cached) {
		svg_touch(cached)

		if cached.rows == cached.h {
			return cached^, true
		}

		fallback: ^Svg_Raster = nil
		if has_latest do fallback = latest

		return svg_draw_bands(svg, key, cached, fallback)
	}

	if has_latest && zoom_reuse(f32(raster_w), f32(latest.w)) {
		svg_touch(latest)
		state.more_frames = true
		return latest^, true
	}

	// The app's own icons are few and cheap, and a stale size of one that's growing is a blur.
	if !svg.pinned && raster_budget_spent(dui.UNIT_SVG) {
		if has_latest {
			svg_touch(latest)
			return latest^, true
		}

		state.cell_gap = true
		return {}, false
	}

	if raster_w > SVG_ATLAS_MAX || raster_h > SVG_ATLAS_MAX {
		raster_bytes := int(raster_w * raster_h * 4)
		svg_evict_big(raster_bytes)

		big_raster := Svg_Raster {
			texture    = gpu_create_texture(raster_w, raster_h, TEX_RGBA8),
			page       = -1,
			w          = raster_w,
			h          = raster_h,
			last_frame = state.frame_index,
		}
		cache.entries[key] = big_raster
		cache.big_bytes += raster_bytes

		// Eviction may have taken the old raster.
		latest, has_latest = &cache.entries[svg.latest]
		latest_valid := has_latest && svg.latest != 0 && svg_raster_valid(latest)
		new_raster := &cache.entries[key]
		if svg.pinned {
			svg_draw_rows(svg, new_raster, raster_h)
			svg.latest = key
			return new_raster^, true
		}
		if latest_valid {
			return svg_draw_bands(svg, key, new_raster, latest)
		}

		return svg_draw_bands(svg, key, new_raster, nil)
	}

	page, x, y, allocated := shelf_alloc(&cache.shelf, raster_w, raster_h)
	if !allocated do return {}, false

	shelf_page := &cache.pages[page]
	shelf_page.last_frame = state.frame_index

	raster := Svg_Raster {
		texture    = shelf_page.texture,
		page       = i32(page),
		gen        = shelf_page.gen,
		x          = x,
		y          = y,
		w          = raster_w,
		h          = raster_h,
		last_frame = state.frame_index,
	}

	svg_draw_rows(svg, &raster, raster_h)
	cache.entries[key] = raster
	svg.latest = key

	return raster, true
}

// Draws bands of an unfinished raster while the frame has room and returns it once complete,
// `latest` until then, or nothing when there is no older raster.
@(private = "file")
svg_draw_bands :: proc(svg: ^Svg, key: u64, raster, latest: ^Svg_Raster) -> (Svg_Raster, bool) {
	ESTIMATE_MARGIN :: 1.25

	band_rows := max(SVG_BAND_PX / raster.w, 1)

	for raster.rows < raster.h {
		estimated_ms := svg.band_ms
		if raster.band_ms > 0 do estimated_ms = raster.band_ms

		has_room := false
		if estimated_ms > 0 {
			has_room = dui.sched_room_ms(sched, dui.UNIT_SVG, f64(estimated_ms) * ESTIMATE_MARGIN)
		} else {
			has_room = dui.sched_room(
				sched,
				dui.UNIT_SVG,
				int(band_rows * raster.w) / SVG_PIXELS_PER_WEIGHT,
			)
		}

		if !has_room do break

		svg_draw_rows(svg, raster, band_rows)
	}

	if raster.rows == raster.h {
		svg.latest = key
		return raster^, true
	}

	state.more_frames = true
	state.partial = true
	if latest == nil {
		state.cell_gap = true
		return {}, false
	}

	svg_touch(latest)

	return latest^, true
}

// Uploads the atlas rasters of the frame together. An upload to a page waits for the GPU to finish
// the last frame that reads it, a wait the scheduler would otherwise take for the cost of a raster.
svg_uploads_flush :: proc() {
	cache := &state.svg_cache
	for upload in cache.uploads {
		size := int(upload.w * upload.h * 4)
		pixels := cache.upload_pixels[upload.pixels_start:][:size]
		gpu_texture_upload(
			upload.texture,
			upload.x,
			upload.y,
			upload.w,
			upload.h,
			TEX_RGBA8,
			raw_data(pixels),
			size,
		)
	}

	clear(&cache.uploads)
	clear(&cache.upload_pixels)
}

// Rasterises the next `rows` rows of raster and uploads them, atlas ones with the frame's flush.
@(private = "file")
svg_draw_rows :: proc(svg: ^Svg, raster: ^Svg_Raster, rows: i32) {
	BAND_MS_DECAY :: 0.8

	row_count := min(rows, raster.h - raster.rows)
	start_time := real_ms()
	dui.sched_unit_begin(sched, dui.UNIT_SVG)
	defer dui.sched_unit_end(sched, int(row_count * raster.w) / SVG_PIXELS_PER_WEIGHT)

	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	pixels := make([]u8, int(raster.w * row_count * 4), context.temp_allocator)
	{
		prof.zone("svg raster")
		drawn := resvg.render(
			svg.doc,
			u32(raster.w),
			u32(raster.h),
			u32(raster.rows),
			u32(row_count),
			raw_data(pixels),
		)
		svg.failed ||= !drawn
	}

	upload_y := raster.y + raster.rows
	if raster.page >= 0 {
		cache := &state.svg_cache
		upload := Svg_Upload {
			texture      = raster.texture,
			x            = raster.x,
			y            = upload_y,
			w            = raster.w,
			h            = row_count,
			pixels_start = len(cache.upload_pixels),
		}
		append(&cache.uploads, upload)
		append(&cache.upload_pixels, ..pixels)
	} else {
		gpu_texture_upload(
			raster.texture,
			raster.x,
			upload_y,
			raster.w,
			row_count,
			TEX_RGBA8,
			raw_data(pixels),
			len(pixels),
		)
	}

	raster.rows += row_count
	raster.band_ms = f32(real_ms() - start_time)
	svg.band_ms = max(svg.band_ms * BAND_MS_DECAY, raster.band_ms)
	state.stats.raster_us += u32((real_ms() - start_time) * 1000)
	state.stats.raster_px += u32(raster.w * row_count)

	if raster.rows == raster.h {
		state.stats.svgs_rastered += 1
	}
}

@(private = "file")
svg_raster_valid :: #force_inline proc(raster: ^Svg_Raster) -> bool {
	return raster.page < 0 || state.svg_cache.pages[raster.page].gen == raster.gen
}

@(private = "file")
svg_touch :: #force_inline proc(raster: ^Svg_Raster) {
	raster.last_frame = state.frame_index
	if raster.page >= 0 {
		state.svg_cache.pages[raster.page].last_frame = state.frame_index
	}
}

// Deletes the least recently drawn dedicated rasters until `need` more bytes fit the budget.
@(private = "file")
svg_evict_big :: proc(need: int) {
	cache := &state.svg_cache

	for cache.big_bytes + need > SVG_BIG_BUDGET {
		oldest: u64
		found := false
		oldest_frame := state.frame_index

		for key, raster in cache.entries {
			if raster.page < 0 && raster.last_frame < oldest_frame {
				oldest = key
				oldest_frame = raster.last_frame
				found = true
			}
		}

		if !found do return

		oldest_raster := cache.entries[oldest]
		gpu_delete_texture(oldest_raster.texture)
		cache.big_bytes -= int(oldest_raster.w * oldest_raster.h * 4)
		delete_key(&cache.entries, oldest)
	}
}

// Entries whose page was recycled are dead; drop them all once the map gets large.
svg_cache_begin_frame :: proc() {
	MAX_ENTRIES :: 20_000
	IDLE_SWEEP_EVERY :: 30

	cache := &state.svg_cache
	if len(cache.entries) > MAX_ENTRIES {
		for _, raster in cache.entries {
			if raster.page < 0 do gpu_delete_texture(raster.texture)
		}

		clear(&cache.entries)
		cache.big_bytes = 0
		shelf_pages_reset(&cache.shelf)

		for &svg in state.svgs {
			svg.latest = 0
		}
	}

	sweep_frame := state.frame_index % IDLE_SWEEP_EVERY == 0
	if state.zooming || cache.big_bytes <= SVG_BIG_KEEP || !sweep_frame {
		return
	}

	idle := make([dynamic]u64, 0, 64, context.temp_allocator)
	for key, raster in cache.entries {
		is_idle := raster.page < 0 && raster.last_frame + SVG_BIG_IDLE < state.frame_index
		if is_idle do append(&idle, key)
	}

	for key in idle {
		raster := cache.entries[key]
		gpu_delete_texture(raster.texture)
		cache.big_bytes -= int(raster.w * raster.h * 4)
		delete_key(&cache.entries, key)
	}
}

draw_svg :: proc(node: ^Node, box: Rect, clip_frame: ^Clip_Frame, opacity: f32) {
	if node.svg < 0 do return

	// It is laid out in the box's exact size, then stretched to that size in whole px from the
	// box's corner, as Chrome does: the box itself can end a px off.
	content := box
	fit := [2]f32{box.w, box.h}
	drawn_w := edge_snapped(node.box.x + node.box.w) - edge_snapped(node.box.x)
	drawn_h := edge_snapped(node.box.y + node.box.h) - edge_snapped(node.box.y)
	if drawn_w > 0 && drawn_h > 0 {
		inner := inset_rect(node.box, node.padding)
		scale := [2]f32 {
			box.w / drawn_w * edge_snapped(node.box.w) / node.box.w,
			box.h / drawn_h * edge_snapped(node.box.h) / node.box.h,
		}
		content = {
			box.x + node.padding[3] * scale.x,
			box.y + node.padding[0] * scale.y,
			inner.w * scale.x,
			inner.h * scale.y,
		}
		fit = {inner.w, inner.h}
	}
	if content.w <= 0 || content.h <= 0 do return

	draw_svg_id(int(node.svg), content, clip_frame, opacity, fit)
	draw_svg_text(int(node.svg), content, clip_frame, opacity)
}

// svg_sizeless is an svg's markup without its width and height, which resvg then draws at the size
// of its viewBox. Only when the drawing goes centred and whole into its box, the default.
@(private = "file")
svg_sizeless :: proc(markup: string) -> (string, [2]f32) {
	tag_end := strings.index_byte(markup, '>')
	if tag_end < 0 do return markup, {}

	tag := markup[:tag_end]
	if strings.contains(tag, "preserveAspectRatio=") do return markup, {}

	VIEW_BOX :: ` viewBox="`
	view_at := strings.index(tag, VIEW_BOX)
	if view_at < 0 do return markup, {}

	value := tag[view_at + len(VIEW_BOX):]
	value = value[:max(strings.index_byte(value, '"'), 0)]
	view, ok := design.view_box_size(value)
	if !ok do return markup, {}

	for prefix in ([2]string{` width="`, ` height="`}) {
		at := strings.index(tag, prefix)
		if at < 0 do continue

		end := strings.index_byte(tag[at + len(prefix):], '"')
		if end < 0 do continue
		tag = strings.concatenate(
			{tag[:at], tag[at + len(prefix) + end + 1:]},
			context.temp_allocator,
		)
	}

	sizeless := strings.concatenate({tag, markup[tag_end:]}, context.temp_allocator)
	return sizeless, {f32(view.w), f32(view.h)}
}

// draw_svg_id draws an svg into box, which stretches one of the size `fit` it is laid out in.
draw_svg_id :: proc(id: int, box: Rect, clip_frame: ^Clip_Frame, opacity: f32, fit: [2]f32 = {}) {
	svg := &state.svgs[id]

	if svg.doc == nil && !svg.failed {
		markup: string
		markup, svg.view = svg_sizeless(svg_markup(svg))
		svg.doc = resvg.parse(raw_data(markup), len(markup), color_u32(svg.color))
		svg.failed = svg.doc == nil
	}

	if svg.doc == nil || svg.failed {
		return
	}

	whole :: proc(value: f32) -> bool {
		return abs(value - math.round(value)) < 0.05
	}

	in_whole_box := whole(box.x) && whole(box.y) && whole(box.w) && whole(box.h)
	box := box
	if svg.view.x > 0 && svg.view.y > 0 {
		fit := fit
		if fit == {} do fit = {box.w, box.h}
		scale := min(fit.x / svg.view.x, fit.y / svg.view.y)
		w := svg.view.x * scale * box.w / fit.x
		h := svg.view.y * scale * box.h / fit.y
		box = {box.x + (box.w - w) / 2, box.y + (box.h - h) / 2, w, h}
	}

	raster_w, raster_h, exact := svg_raster_size(box.w, box.h)
	raster, ok := svg_raster(id, raster_w, raster_h)

	if !ok do return

	draw_rect := box
	if state.recording && raster.w > 0 {
		magnification := f32(raster_w) / f32(raster.w)
		state.cell_magnification = max(state.cell_magnification, magnification)
	}
	// A drawing that ends between px in a box that doesn't is left there, as an edge is.
	between_px := in_whole_box && !(whole(box.x) && whole(box.y) && whole(box.w) && whole(box.h))
	same_size := exact && raster.w == raster_w && raster.h == raster_h
	if same_size && !between_px {
		// Same size as the screen: snap to device pixels so the raster is not resampled.
		draw_rect = {math.round(box.x), math.round(box.y), f32(raster_w), f32(raster_h)}
	} else if same_size {
		// Only moved, by whole steps of the sampler's weights: it draws the same from anywhere on
		// its page.
		w := f32(raster.w)
		h := f32(raster.h)
		draw_rect = {
			math.round((box.x + (box.w - w) / 2) * 64) / 64,
			math.round((box.y + (box.h - h) / 2) * 64) / 64,
			w,
			h,
		}
	}

	texture_w := f32(SVG_PAGE_SIZE)
	texture_h := f32(SVG_PAGE_SIZE)
	if raster.page < 0 {
		texture_w = f32(raster.w)
		texture_h = f32(raster.h)
	}

	slot := batch_slot(&state.batch, raster.texture)

	uv := [4]f32 {
		f32(raster.x) / texture_w,
		f32(raster.y) / texture_h,
		f32(raster.x + raster.w) / texture_w,
		f32(raster.y + raster.h) / texture_h,
	}
	instance := Instance {
		rect         = {draw_rect.x, draw_rect.y, draw_rect.w, draw_rect.h},
		clip         = clip_frame.clip,
		clip_radii   = clip_frame.radii,
		clip_radii_y = clip_frame.radii_y,
		uv           = uv,
		params       = {1, 0, 0, opacity},
		meta         = {u8(Instance_Kind.Rect), u8(Instance_Fill.Image), slot, 0},
	}
	batch_push(&state.batch, instance)
}

color_u32 :: proc(color: Color) -> u32 {
	return u32(color.r) << 24 | u32(color.g) << 16 | u32(color.b) << 8 | u32(color.a)
}
