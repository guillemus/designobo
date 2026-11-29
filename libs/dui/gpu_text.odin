#+build !js
#+private
package dui

import "core:math"
import sdl "libs/sdl3"

text_init :: proc(renderer: ^Renderer) -> bool {
	if !fonts_init(&renderer.fonts) do return false

	shaper_init(&renderer.shaper)
	atlas_init(&renderer.atlas)
	atlas_init(&renderer.emoji, TEX_RGBA8, EMOJI_PAGES)
	glyph_store_init(&renderer.store)
	return true
}

text_destroy :: proc(renderer: ^Renderer) {
	shaper_destroy(&renderer.shaper)
	atlas_destroy(&renderer.atlas)
	atlas_destroy(&renderer.emoji)
	glyph_store_destroy(&renderer.store)
	raster_scratch_destroy(&renderer.raster_scratch)
	fonts_destroy(&renderer.fonts)
}

text_begin_frame :: proc(renderer: ^Renderer) {
	renderer.frame += 1
	shape_cache_trim(&renderer.shaper)
	atlas_begin_frame(renderer, &renderer.atlas)
	atlas_begin_frame(renderer, &renderer.emoji)
	glyph_store_begin_frame(&renderer.store)
}

text_end_frame :: proc(renderer: ^Renderer) {
}

text_upload :: proc(renderer: ^Renderer) {
	atlas_upload(renderer, &renderer.atlas)
	atlas_upload(renderer, &renderer.emoji)
	glyph_store_upload(renderer, &renderer.store)
}

set_density :: proc(renderer: ^Renderer, density: f32) {
	if density == renderer.density do return

	renderer.density = density
	atlas_reset(renderer, &renderer.atlas)
	atlas_reset(renderer, &renderer.emoji)
}

gpu_storage_upload :: proc(renderer: ^Renderer, which: i32, offset: int, data: rawptr, size: int, capacity: int) {
	if which < 0 || which > 1 do return

	buffer := &renderer.storage[which]
	if buffer^ == nil || renderer.storage_cap[which] < capacity {
		if buffer^ != nil {
			append(&renderer.doomed_buffers, buffer^)
		}

		aligned_size := u32((capacity + 3) / 4 * 4)
		buffer^ = sdl.CreateGPUBuffer(renderer.device, {usage = {.GRAPHICS_STORAGE_READ}, size = aligned_size})
		renderer.storage_cap[which] = capacity
	}

	bytes := ([^]u8)(data)[:size]
	stage_buffer(renderer, buffer^, u32(offset), bytes, offset == 0)
}

@(private)
gpu_draw_text :: proc(renderer: ^Renderer, command: Command) {
	zone(.Render_Text)

	if command.color.a == 0 || len(command.text) == 0 {
		return
	}

	fonts := &renderer.fonts
	if primary_face(fonts, command.font) == NO_FACE do return

	shaped := shape_line(renderer, command.font, command.text, command.rtl)
	glyphs := pool_glyphs(&renderer.shaper, shaped)
	ascent, _, _ := font_metrics(fonts, command.font)

	density := renderer.density
	em := command.size * density
	if em <= 0 do return

	clip := renderer.clip
	baseline := (command.rect.y + ascent * command.size) * density
	if baseline + em < clip.y || baseline - 2 * em > clip.y + clip.w {
		return
	}

	pen_x := command.rect.x * density
	clip_right := clip.x + clip.z
	for visual_idx in 0 ..< len(glyphs) {
		glyph := glyphs[len(glyphs) - 1 - visual_idx] if command.rtl else glyphs[visual_idx]
		glyph_x := pen_x
		pen_x += glyph.advance * em

		if .Hidden in glyph.flags do continue
		if glyph_x > clip_right do break
		if glyph_x + em * 1.5 < clip.x do continue

		x := glyph_x + glyph.offset_x * em
		y := baseline - glyph.offset_y * em
		push_glyph(renderer, int(glyph.face), glyph.id, em, x, y, command.color)
	}
}

@(private)
push_glyph :: proc(renderer: ^Renderer, face_idx: int, glyph: u32, em, pen_x, baseline: f32, color: Color) {
	if renderer.fonts.faces[face_idx].png {
		entry, ok, pending := emoji_glyph(renderer, face_idx, glyph, em)
		if pending do return

		if ok {
			push_emoji(renderer, entry, em, pen_x, baseline, color)
			return
		}
	}

	if renderer.fonts.faces[face_idx].colr {
		program, ok, pending := color_glyph(renderer, face_idx, glyph)
		if pending do return

		if ok {
			x := math.round(pen_x)
			y := math.round(baseline)
			bbox := program.bbox
			color_instance := Instance {
				rect   = {x + bbox[0] * em, y - bbox[3] * em, (bbox[2] - bbox[0]) * em, (bbox[3] - bbox[1]) * em},
				clip   = renderer.clip,
				uv     = {bbox[0], bbox[3], bbox[2], bbox[1]},
				color0 = color,
				params = {1, 0, 0, 1},
				meta   = {u8(Instance_Kind.Color), 0, 0, 0},
				extra  = {u16(program.base), u16(program.base >> 16)},
			}
			batch_push(&renderer.batch, color_instance)
			return
		}
	}

	if em >= VECTOR_MIN_EM {
		vector, ok, _ := vector_glyph(renderer, face_idx, glyph)
		if !ok do return

		bbox := vector.bbox
		y := baseline
		if em <= SUBPIXEL_MAX do y = math.round(baseline)

		vector_instance := Instance {
			rect   = {pen_x + bbox[0] * em, y - bbox[3] * em, (bbox[2] - bbox[0]) * em, (bbox[3] - bbox[1]) * em},
			clip   = renderer.clip,
			uv     = {bbox[0], bbox[3], bbox[2], bbox[1]},
			color0 = color,
			params = {1, 0, 0, 1},
			meta   = {u8(Instance_Kind.Vector), 0, 0, 0},
			extra  = {u16(vector.base), u16(vector.base >> 16)},
		}
		batch_push(&renderer.batch, vector_instance)
		return
	}

	bin: u32
	x := pen_x
	y := baseline
	if em <= SUBPIXEL_MAX {
		pixel_x := math.floor(pen_x)
		subpixel_bin := u32((pen_x - pixel_x) * SUBPIXEL_BINS + 0.5)
		if subpixel_bin == SUBPIXEL_BINS {
			pixel_x += 1
			subpixel_bin = 0
		}

		bin = subpixel_bin
		x = pixel_x
		y = math.round(baseline)
	}

	entry, ok := atlas_glyph(renderer, face_idx, glyph, em, bin)
	if !ok do return

	ratio := em / entry.size
	page := &renderer.atlas.pages[entry.page]
	slot := batch_slot(&renderer.batch, page.texture)
	texel: f32 = 1.0 / ATLAS_SIZE

	magnify: f32 = 0
	if ratio > 1.05 do magnify = ratio

	glyph_instance := Instance {
		rect   = {
			x + f32(entry.offset_x) * ratio,
			y + f32(entry.offset_y) * ratio,
			f32(entry.w) * ratio,
			f32(entry.h) * ratio,
		},
		clip   = renderer.clip,
		uv     = {
			f32(entry.x) * texel,
			f32(entry.y) * texel,
			f32(entry.x + entry.w) * texel,
			f32(entry.y + entry.h) * texel,
		},
		color0 = color,
		params = {0, 0, magnify, 1},
		meta   = {u8(Instance_Kind.Glyph), 0, slot, 0},
	}
	batch_push(&renderer.batch, glyph_instance)
}
