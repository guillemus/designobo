package ui

import r "../render"
import "../theme"
import "core:math"

NO_CLIP :: Rect{-1e9, -1e9, 2e9, 2e9}

paint_clip := NO_CLIP

dpr :: #force_inline proc() -> f32 {
	return r.st.dpr
}

rgb :: proc(hex: u32, a: u8 = 255) -> Color {
	return {u8(hex >> 16), u8(hex >> 8), u8(hex), a}
}

shade :: proc(c: Color, a: u8) -> Color {
	return {c.r, c.g, c.b, a}
}

fade :: proc(c: Color, k: f32) -> Color {
	return {c.r, c.g, c.b, u8(f32(c.a) * clamp(k, 0, 1))}
}

inset :: proc(a: Rect, d: f32) -> Rect {
	return {a.x + d, a.y + d, a.w - 2 * d, a.h - 2 * d}
}

intersect :: proc(a, b: Rect) -> Rect {
	x0, y0 := max(a.x, b.x), max(a.y, b.y)
	x1, y1 := min(a.x + a.w, b.x + b.w), min(a.y + a.h, b.y + b.h)
	return {x0, y0, max(x1 - x0, 0), max(y1 - y0, 0)}
}

clip_dev :: proc() -> [4]f32 {
	c := paint_clip
	if c.w >= 1e8 do return r.NO_CLIP
	d := dpr()
	return {c.x * d, c.y * d, c.w * d, c.h * d}
}

paint_rect :: proc(a: Rect, color: Color, radius: f32 = 0) {
	if color.a == 0 do return
	d := dpr()
	r.batch_push(
		&r.st.batch,
		r.Instance {
			rect = {a.x * d, a.y * d, a.w * d, a.h * d},
			radii = radius * d,
			clip = clip_dev(),
			color0 = color,
			params = {1, 0, 0, 1},
			meta = {u8(r.Instance_Kind.Rect), u8(r.Instance_Fill.Solid), 0, 0},
		},
	)
}

paint_stroke :: proc(a: Rect, color: Color, radius: f32 = 0, width: f32 = 1) {
	if color.a == 0 do return
	d := dpr()
	r.batch_push(
		&r.st.batch,
		r.Instance {
			rect = {a.x * d, a.y * d, a.w * d, a.h * d},
			radii = radius * d,
			clip = clip_dev(),
			color1 = color,
			params = {1, width * d, 0, 1},
			meta = {u8(r.Instance_Kind.Rect), u8(r.Instance_Fill.None), 0, u8(r.Stroke_Align.Inside)},
		},
	)
}

paint_dashed :: proc(a: Rect, color: Color, radius: f32 = 8, width: f32 = 1.5) {
	if color.a == 0 do return
	d := dpr()
	r.batch_push(
		&r.st.batch,
		r.Instance {
			rect = {a.x * d, a.y * d, a.w * d, a.h * d},
			radii = radius * d,
			clip = clip_dev(),
			color1 = color,
			params = {1, width * d, 0, 1},
			meta = {u8(r.Instance_Kind.Rect), u8(r.Instance_Fill.None), 0, u8(r.Stroke_Align.Inside)},
			extra = {0, u16(r.Stroke_Style.Dashed) | r.STROKE_THIN},
		},
	)
}

paint_shadow :: proc(a: Rect, s: theme.Shadow, radius: f32 = 0) {
	if s.color.a == 0 || s.blur <= 0 do return
	d := dpr()
	sigma := s.blur * 0.5 * d
	box := [4]f32{a.x * d, a.y * d, a.w * d, a.h * d}
	r.batch_push(
		&r.st.batch,
		r.Instance {
			rect = {box.x + s.offset.x * d, box.y + s.offset.y * d, box.z, box.w},
			radii = radius * d,
			clip = clip_dev(),
			uv = box,
			color0 = s.color,
			params = {3 * sigma + 1, 0, sigma, 1},
			meta = {u8(r.Instance_Kind.Shadow), 0, 0, 0},
		},
	)
}

paint_hline :: proc(x0, x1, y: f32, color: Color) {
	paint_rect({x0, y, x1 - x0, 1 / dpr()}, color)
}

paint_vline :: proc(x, y0, y1: f32, color: Color) {
	paint_rect({x, y0, 1 / dpr(), y1 - y0}, color)
}

paint_icon :: proc(ic: Icon, a: Rect, color: Color) {
	if ic == .None do return
	id := r.svg_intern(ICON_SVG[ic], color)
	r.st.svgs[id].pinned = true
	d := dpr()
	cur := r.Clip_Frame {
		clip    = clip_dev(),
		opacity = 1,
	}
	r.draw_svg_id(id, {a.x * d, a.y * d, a.w * d, a.h * d}, &cur, 1)
}

paint_icon_in :: proc(ic: Icon, a: Rect, color: Color, size: f32 = 16) {
	paint_icon(ic, {a.x + (a.w - size) / 2, a.y + (a.h - size) / 2, size, size}, color)
}

paint_glyphs :: proc(font: int, shaped: r.Shaped, from, to: int, x, baseline, size: f32, color: Color) -> f32 {
	d := dpr()
	px := size * d
	cur := r.Clip_Frame {
		clip    = clip_dev(),
		opacity = 1,
	}
	pen := math.round(x * d)
	base := math.round(baseline * d)
	start := pen
	glyphs := r.shaped_glyphs(shaped)
	for g in glyphs[from:to] {
		if .Hidden not_in g.flags && .Space not_in g.flags {
			r.push_glyph(int(g.font), g.id, px, pen + g.ox * px, base - g.oy * px, color, &cur, 1)
		}
		pen += g.adv * px
	}
	return (pen - start) / d
}

paint_text :: proc(x, cy: f32, s: string, t := Text{}) -> f32 {
	if s == "" do return 0
	st := resolve(t)
	f := font_of(st.weight)
	shaped := r.shape_plain(f, s)
	if !r.font_drawable(f) || shaped.pending do busy = true
	if !r.font_drawable(f) do return measure(s, t)
	return paint_glyphs(f, shaped, 0, int(shaped.count), x, cy + st.size * 0.36, st.size, st.color)
}
