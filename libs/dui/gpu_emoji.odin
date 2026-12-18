#+build !js
#+private
package dui

import "base:runtime"
import "core:c"
import "core:math"
import harfbuzz "libs/harfbuzz"

EMOJI_PAGES :: 2
EMOJI_MAX_PX :: 256

emoji_glyph :: proc(
	renderer: ^Renderer,
	face_idx: int,
	glyph: u32,
	em: f32,
) -> (
	entry: Glyph_Entry,
	ok, pending: bool,
) {
	atlas := &renderer.emoji
	size, bucket := glyph_bucket(min(em, EMOJI_MAX_PX))
	key := u64(face_idx) << 48 | u64(glyph) << 32 | u64(bucket)
	if cached, found := atlas.entries[key]; found {
		if cached.page == NO_CELL do return {}, false, false

		invariant(int(cached.page) < len(atlas.pages), "dui: cached emoji entry points past the emoji pages")
		cached_page := &atlas.pages[cached.page]
		if cached_page.gen == cached.gen {
			cached_page.last_frame = renderer.frame
			return cached, true, false
		}
	}

	if atlas_full(renderer, atlas) do return {}, false, false

	face := &renderer.fonts.faces[face_idx]
	font := face.harfbuzz_font
	ppem := c.uint(math.ceil(size))
	harfbuzz.hb_font_set_ppem(font, ppem, ppem)
	defer harfbuzz.hb_font_set_ppem(font, 0, 0)

	extents: harfbuzz.Hb_Glyph_Extents
	has_extents := harfbuzz.hb_font_get_glyph_extents(font, glyph, &extents)
	if !has_extents || extents.width <= 0 || extents.height >= 0 {
		atlas.entries[key] = Glyph_Entry {
			page = NO_CELL,
		}
		return {}, false, false
	}

	scale := size * face.em_per_unit
	left := i32(math.round(f32(extents.x_bearing) * scale))
	top := i32(math.round(f32(extents.y_bearing) * scale))
	full_w := i32(math.round(f32(extents.width) * scale))
	full_h := i32(math.round(f32(-extents.height) * scale))
	w := min(full_w, CELL_MAX)
	h := min(full_h, CELL_MAX)
	if w <= 0 || h <= 0 {
		atlas.entries[key] = Glyph_Entry {
			page = NO_CELL,
		}
		return {}, false, false
	}

	weight := int(w * h) >> 10 + 1
	if !sched_room(&renderer.sched, UNIT_COLOR, weight) {
		renderer.partial = true
		return {}, false, true
	}

	sched_unit_begin(&renderer.sched, UNIT_COLOR)
	defer sched_unit_end(&renderer.sched, weight)

	blob := harfbuzz.hb_ot_color_glyph_reference_png(font, glyph)
	defer harfbuzz.hb_blob_destroy(blob)

	length: c.uint
	png := harfbuzz.hb_blob_get_data(blob, &length)
	heap := runtime.heap_allocator()
	pixels: []u8
	png_w, png_h: int
	decoded := false
	if length > 0 {
		pixels, png_w, png_h, decoded = decode_image(png[:length], 0, heap)
	}
	if !decoded {
		atlas.entries[key] = Glyph_Entry {
			page = NO_CELL,
		}
		return {}, false, false
	}
	defer delete(pixels, heap)

	page_idx, x, y, allocated := shelf_alloc(renderer, atlas, w, h)
	if !allocated {
		invariant(atlas_full(renderer, atlas), "dui: emoji allocation failed without marking the atlas full")
		return {}, false, false
	}

	cell_pixels := pixels
	if png_w != int(w) || png_h != int(h) {
		cell_pixels = make([]u8, int(w * h * 4), heap)
		scale_rgba(pixels, png_w, png_h, cell_pixels, int(w), int(h))
	}
	defer if raw_data(cell_pixels) != raw_data(pixels) {
		delete(cell_pixels, heap)
	}

	invariant(page_idx >= 0 && page_idx < len(atlas.pages), "dui: emoji page index is out of range")
	page := &atlas.pages[page_idx]
	if len(page.data) == 0 {
		gpu_texture_upload(renderer, page.texture, x, y, w, h, TEX_RGBA8, raw_data(cell_pixels))
	} else {
		invariant(len(cell_pixels) >= int(w * h * 4), "dui: emoji cell buffer is smaller than its cell")
		invariant(x >= 0 && y >= 0 && x + w <= page.size && y + h <= page.size, "dui: emoji cell does not fit in its page")
		invariant(len(page.data) >= int(page.size) * int(page.size) * 4, "dui: emoji page data is smaller than the page")
		row_bytes := int(w) * 4
		for row in 0 ..< int(h) {
			row_start := ((int(y) + row) * int(page.size) + int(x)) * 4
			copy(page.data[row_start:][:row_bytes], cell_pixels[row * row_bytes:][:row_bytes])
		}
		page.dirty_y0 = min(page.dirty_y0, y)
		page.dirty_y1 = max(page.dirty_y1, y + h)
	}
	page.last_frame = renderer.frame

	entry = Glyph_Entry {
		page     = u16(page_idx),
		gen      = page.gen,
		x        = u16(x),
		y        = u16(y),
		w        = u16(w),
		h        = u16(h),
		offset_x = i16(left),
		offset_y = i16(-top),
		size     = size,
	}
	atlas.entries[key] = entry
	return entry, true, false
}

push_emoji :: proc(
	renderer: ^Renderer,
	entry: Glyph_Entry,
	em, pen_x, baseline: f32,
	color: Color,
) {
	ratio := em / entry.size
	x := math.round(pen_x)
	y := math.round(baseline)
	page := &renderer.emoji.pages[entry.page]
	slot := batch_slot(&renderer.batch, page.texture)
	texel: f32 = 1.0 / f32(page.size)

	emoji_instance := Instance {
		rect       = {
			x + f32(entry.offset_x) * ratio,
			y + f32(entry.offset_y) * ratio,
			f32(entry.w) * ratio,
			f32(entry.h) * ratio,
		},
		clip       = renderer.clip,
		clip_radii = renderer.clip_radii,
		uv         = {
			f32(entry.x) * texel,
			f32(entry.y) * texel,
			f32(entry.x + entry.w) * texel,
			f32(entry.y + entry.h) * texel,
		},
		color0     = color,
		params     = {0, 0, 0, 1},
		meta       = {u8(Instance_Kind.Color_Cell), 0, slot, 0},
	}
	batch_push(&renderer.batch, emoji_instance)
}
