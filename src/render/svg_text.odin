package renderer

import "app:design"
import "core:mem"
import "core:strings"

// svg_text_read takes the labels out of an svg's markup once; they are drawn with the app's fonts
// over the raster, which resvg draws without text.
@(private = "file")
svg_text_read :: proc(svg: ^Svg) {
	if svg.text_read do return
	svg.text_read = true

	markup := svg_markup(svg)
	if !strings.contains(markup, "<text") do return

	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena, state.allocator, state.allocator)
	defer mem.dynamic_arena_destroy(&arena)

	read: design.Svg_Text
	{
		context.allocator = mem.dynamic_arena_allocator(&arena)
		read = design.svg_text(markup)
	}

	svg.text = read
	svg.text.labels = make([dynamic]design.Svg_Label, 0, len(read.labels), state.allocator)
	for label in read.labels {
		owned := label
		owned.text = strings.clone(label.text, state.allocator)
		owned.family = strings.clone(label.family, state.allocator)
		append(&svg.text.labels, owned)
	}
}

svg_text_release :: proc(svg: ^Svg) {
	for label in svg.text.labels {
		delete(label.text, state.allocator)
		delete(label.family, state.allocator)
	}
	delete(svg.text.labels)
}

draw_svg_text :: proc(id: int, box: Rect, clip_frame: ^Clip_Frame, opacity: f32) {
	svg := &state.svgs[id]
	svg_text_read(svg)
	text := &svg.text
	if len(text.labels) == 0 do return

	// User units to the box, as the svg's viewBox and preserveAspectRatio place them.
	scale: [2]f32 = 1
	offset := [2]f32{box.x, box.y}
	if text.view[2] > 0 && text.view[3] > 0 {
		view := [4]f32{f32(text.view[0]), f32(text.view[1]), f32(text.view[2]), f32(text.view[3])}
		scale = {box.w / view[2], box.h / view[3]}
		if !text.stretch {
			uniform := max(scale.x, scale.y) if text.slice else min(scale.x, scale.y)
			scale = uniform
		}
		offset.x += (box.w - view[2] * scale.x) * f32(text.align[0]) - view[0] * scale.x
		offset.y += (box.h - view[3] * scale.y) * f32(text.align[1]) - view[1] * scale.y
	} else if text.size[0] > 0 && text.size[1] > 0 {
		scale = {box.w / f32(text.size[0]), box.h / f32(text.size[1])}
	}

	widths := make([]f32, len(text.labels), context.temp_allocator)
	fonts := make([]int, len(text.labels), context.temp_allocator)
	for label, i in text.labels {
		fonts[i] = font_intern(label.family, i32(label.weight), label.italic)
		em := f32(label.size) * scale.y
		shaped := shape_plain(fonts[i], label.text)
		glyphs := shaped_glyphs(shaped)
		for _, glyph_idx in glyphs {
			widths[i] += glyph_adv(glyphs, glyph_idx, em, f32(label.letter_spacing) * scale.x, 0)
		}
	}

	pen_x: f32
	for chunk_start := 0; chunk_start < len(text.labels); {
		chunk_end := chunk_start + 1
		chunk_width := widths[chunk_start]
		for chunk_end < len(text.labels) && text.labels[chunk_end].follows {
			chunk_width += widths[chunk_end] + f32(text.labels[chunk_end].x) * scale.x
			chunk_end += 1
		}

		first := text.labels[chunk_start]
		pen_x = offset.x + f32(first.x) * scale.x
		switch first.anchor {
		case .Start:
		case .Middle:
			pen_x -= chunk_width / 2
		case .End:
			pen_x -= chunk_width
		}

		for i in chunk_start ..< chunk_end {
			label := text.labels[i]
			if label.follows do pen_x += f32(label.x) * scale.x
			pen_x = draw_label(
				label,
				fonts[i],
				pen_x,
				offset.y,
				scale,
				svg.color,
				clip_frame,
				opacity,
			)
		}
		chunk_start = chunk_end
	}
}

@(private = "file")
draw_label :: proc(
	label: design.Svg_Label,
	font: int,
	pen_x, offset_y: f32,
	scale: [2]f32,
	current: Color,
	clip_frame: ^Clip_Frame,
	opacity: f32,
) -> f32 {
	em := f32(label.size) * scale.y
	letter_spacing := f32(label.letter_spacing) * scale.x
	shaped := shape_plain(font, label.text)
	glyphs := shaped_glyphs(shaped)
	if shaped.pending ||
	   state.styles[font].state == .Loading ||
	   state.styles[font].state == .Idle {
		state.unready += 1
	}

	color := current
	if fill, ok := label.color.?; ok do color = {fill.r, fill.g, fill.b, fill.a}

	ascent, descent, _ := font_metrics(font)
	baseline := offset_y + f32(label.y) * scale.y
	switch label.baseline {
	case .Auto:
	case .Middle, .Central:
		baseline += (ascent - descent) / 2 * em
	case .Hanging:
		baseline += ascent * 0.8 * em
	case .Text_Top:
		baseline += ascent * em
	case .Text_Bottom:
		baseline -= descent * em
	}

	pen_x := pen_x
	for glyph, glyph_idx in glyphs {
		if .Hidden not_in glyph.flags && .Space not_in glyph.flags {
			glyph_x := pen_x + glyph.offset_x * em
			glyph_y := baseline - glyph.offset_y * em
			push_glyph(
				int(glyph.font),
				glyph.id,
				em,
				glyph_x,
				glyph_y,
				color,
				clip_frame,
				opacity * f32(label.opacity),
			)
		}
		pen_x += glyph_adv(glyphs, glyph_idx, em, letter_spacing, 0)
	}
	return pen_x
}
