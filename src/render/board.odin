package renderer

import "base:runtime"
import "core:math"
import "core:strings"

plain: map[string]bool

set_plain :: proc(keys: []string) {
	same := len(keys) == len(plain)
	if same do for k in keys do if k not_in plain {
		same = false
		break
	}
	if same do return

	for k in plain do delete(k, runtime.default_allocator())
	clear(&plain)
	if plain == nil do plain = make(map[string]bool, runtime.default_allocator())
	for k in keys do plain[strings.clone(k, runtime.default_allocator())] = true
	scene_changed()
}

frame_plain :: proc(fr: ^Frame) -> bool {
	return len(plain) > 0 && len(fr.nodes) > 0 && frame_id(fr) in plain
}

Arrow_Draw :: struct {
	pts:        [][2]f64,
	color:      Color,
	dashed:     bool,
	head_start: bool,
	head_end:   bool,
	dot_start:  bool,
	dot_end:    bool,
	label:      string,
	label_at:   [2]f64,
	selected:   bool,
}

ARROW_PX :: 1.5
ARROW_HEAD_PX :: 9.0
ARROW_HEAD_HALF_PX :: 4.5
ARROW_DASH_PX :: 6.0
ARROW_GAP_PX :: 4.0
ARROW_LABEL_PX :: 12.0

draw_arrow :: proc(a: Arrow_Draw) {
	if len(a.pts) < 2 do return
	d := st.dpr
	w := max(ARROW_PX * d, 1)
	if a.selected do w = max(2.5 * d, 2)

	pts := make([][2]f32, len(a.pts), context.temp_allocator)
	for p, i in a.pts do pts[i] = {dev_x(p.x), dev_y(p.y)}

	head := ARROW_HEAD_PX * d
	if a.head_end do pts[len(pts) - 1] = pull_back(pts[len(pts) - 2], pts[len(pts) - 1], head * 0.8)
	if a.head_start do pts[0] = pull_back(pts[1], pts[0], head * 0.8)

	carry: f32
	for i in 0 ..< len(pts) - 1 {
		carry = arrow_segment(pts[i], pts[i + 1], w, a.color, a.dashed, carry)
	}

	if a.head_end do arrow_head(a.pts[len(a.pts) - 2], a.pts[len(a.pts) - 1], a.color)
	if a.head_start do arrow_head(a.pts[1], a.pts[0], a.color)
	if a.dot_start do arrow_dot(a.pts[0], a.color)
	if a.dot_end do arrow_dot(a.pts[len(a.pts) - 1], a.color)

	if a.label != "" do arrow_label(a.label, dev_x(a.label_at.x), dev_y(a.label_at.y), a.color)
}

@(private = "file")
arrow_dot :: proc(at: [2]f64, color: Color) {
	p := [2]f32{dev_x(at.x), dev_y(at.y)}
	r := 3.5 * st.dpr
	fill_rect({p.x - r, p.y - r, 2 * r, 2 * r}, color, r)
}

@(private = "file")
pull_back :: proc(from, to: [2]f32, by: f32) -> [2]f32 {
	dx, dy := to.x - from.x, to.y - from.y
	n := math.sqrt(dx * dx + dy * dy)
	if n <= by do return from
	return {to.x - dx / n * by, to.y - dy / n * by}
}

@(private = "file")
arrow_segment :: proc(a, b: [2]f32, w: f32, color: Color, dashed: bool, carry: f32) -> f32 {
	horizontal := abs(b.y - a.y) < abs(b.x - a.x)
	length := horizontal ? abs(b.x - a.x) : abs(b.y - a.y)
	if !dashed {
		piece(a, b, horizontal, 0, length, w, color)
		return 0
	}

	dash, gap := ARROW_DASH_PX * st.dpr, ARROW_GAP_PX * st.dpr
	period := dash + gap
	for t := -carry; t < length; t += period {
		s, e := max(t, 0), min(t + dash, length)
		if e > s do piece(a, b, horizontal, s, e, w, color)
	}
	return math.mod(carry + length, period)
}

@(private = "file")
piece :: proc(a, b: [2]f32, horizontal: bool, s, e, w: f32, color: Color) {
	if horizontal {
		dir: f32 = b.x >= a.x ? 1 : -1
		x0, x1 := a.x + dir * s, a.x + dir * e
		fill_gapped({min(x0, x1) - w * 0.5, a.y - w * 0.5, abs(x1 - x0) + w, w}, true, color)
	} else {
		dir: f32 = b.y >= a.y ? 1 : -1
		y0, y1 := a.y + dir * s, a.y + dir * e
		fill_gapped({a.x - w * 0.5, min(y0, y1) - w * 0.5, w, abs(y1 - y0) + w}, false, color)
	}
}

@(private = "file")
label_gaps: [dynamic]Rect

arrow_gaps_begin :: proc() {
	if label_gaps == nil do label_gaps = make([dynamic]Rect, runtime.default_allocator())
	clear(&label_gaps)
	d := st.dpr
	pad := 6 * d
	sw, sh := st.css_w * d, st.css_h * d
	for _, ai in st.frames {
		band, ok := label_box(ai)
		if !ok do continue
		x0, x1 := dev_x(band.x0) - pad, dev_x(band.x1) + pad
		bottom := dev_y(band.y1) - 6 * d
		top := bottom - (LABEL_PX + 6) * d
		if x1 < 0 || x0 > sw || bottom < 0 || top > sh do continue
		if !label_clear(ai, band) do continue
		append(&label_gaps, Rect{x0, top, x1 - x0, bottom - top})
	}
}

@(private = "file")
fill_gapped :: proc(r: Rect, horizontal: bool, color: Color) {
	for g in label_gaps {
		if g.x >= r.x + r.w || r.x >= g.x + g.w || g.y >= r.y + r.h || r.y >= g.y + g.h do continue
		if horizontal {
			if g.x > r.x do fill_gapped({r.x, r.y, g.x - r.x, r.h}, true, color)
			if e := g.x + g.w; e < r.x + r.w do fill_gapped({e, r.y, r.x + r.w - e, r.h}, true, color)
		} else {
			if g.y > r.y do fill_gapped({r.x, r.y, r.w, g.y - r.y}, false, color)
			if e := g.y + g.h; e < r.y + r.h do fill_gapped({r.x, e, r.w, r.y + r.h - e}, false, color)
		}
		return
	}
	fill_rect(r, color)
}

@(private = "file")
arrow_head :: proc(from, to: [2]f64, color: Color) {
	d := st.dpr
	tip := [2]f32{dev_x(to.x), dev_y(to.y)}
	dx, dy := f32(to.x - from.x), f32(to.y - from.y)
	length := ARROW_HEAD_PX * d
	half := ARROW_HEAD_HALF_PX * d
	step := max(d * 0.5, 0.5)

	if abs(dx) >= abs(dy) {
		dir: f32 = dx >= 0 ? 1 : -1
		for t: f32 = 0; t < length; t += step {
			hw := half * t / length
			x := tip.x - dir * t
			fill_rect({x - step * 0.5, tip.y - hw, step + 0.5, 2 * hw}, color)
		}
	} else {
		dir: f32 = dy >= 0 ? 1 : -1
		for t: f32 = 0; t < length; t += step {
			hw := half * t / length
			y := tip.y - dir * t
			fill_rect({tip.x - hw, y - step * 0.5, 2 * hw, step + 0.5}, color)
		}
	}
}

@(private = "file")
ARROW_LABEL_WRAP :: 20
ARROW_LABEL_LINE :: 16.0

label_lines :: proc(text: string) -> []string {
	out := make([dynamic]string, context.temp_allocator)
	line := ""
	for word in strings.fields(text, context.temp_allocator) {
		if line != "" && len(line) + 1 + len(word) > ARROW_LABEL_WRAP {
			append(&out, line)
			line = ""
		}
		line = line == "" ? word : strings.concatenate({line, " ", word}, context.temp_allocator)
	}
	if line != "" do append(&out, line)
	return out[:]
}

arrow_label :: proc(text: string, cx, cy: f32, color: Color) {
	if !font_drawable(st.ui_font) do return

	d := st.dpr
	px := ARROW_LABEL_PX * d
	lines := label_lines(text)
	tw: f32
	for l in lines do tw = max(tw, ui_text_width(l, px))
	step := f32(ARROW_LABEL_LINE) * d
	h := 22 * d + step * f32(len(lines) - 1)
	r := Rect{math.round(cx - tw * 0.5 - 8 * d), math.round(cy - h * 0.5), math.round(tw + 16 * d), h}
	radius := min(h, 22 * d) * 0.5
	fill_rect(r, st.background, radius)
	stroke_rect(r, d, with_alpha(color, 0.35), {radius, radius, radius, radius})

	cur := Clip_Frame {
		clip    = NO_CLIP,
		opacity = 1,
	}

	for l, i in lines {
		lw := ui_text_width(l, px)
		x := math.round(cx - lw * 0.5)
		baseline := math.round(r.y + 11 * d + step * f32(i) + px * 0.36)
		for g in shaped_glyphs(shape_plain(st.ui_font, l)) {
			if .Hidden not_in g.flags && .Space not_in g.flags {
				push_glyph(int(g.font), g.id, px, x + g.ox * px, baseline - g.oy * px, color, &cur, 1)
			}
			x += g.adv * px
		}
	}
}

arrow_label_w :: proc(text: string) -> f64 {
	if text == "" || !font_drawable(st.ui_font) do return 0
	w: f32
	for l in label_lines(text) do w = max(w, ui_text_width(l, ARROW_LABEL_PX))
	return f64(w + 16)
}

arrow_label_h :: proc(text: string) -> f64 {
	return 22 + ARROW_LABEL_LINE * f64(max(len(label_lines(text)), 1) - 1)
}

canvas_light :: proc() -> bool {
	c := st.background
	return 0.299 * f32(c.r) + 0.587 * f32(c.g) + 0.114 * f32(c.b) > 140
}

frame_text_px :: proc(key: string) -> (lo, hi: f32) {
	i := frame_slot(key)
	if i < 0 do return
	for t in st.frames[i].texts {
		if t.font_size <= 0 do continue
		lo = lo == 0 ? t.font_size : min(lo, t.font_size)
		hi = max(hi, t.font_size)
	}
	return
}

frame_label_shown :: proc(key: string) -> bool {
	i := frame_slot(key)
	if i < 0 do return false
	_, shown := label_band(i)
	return shown
}

frame_label_span :: proc(key: string) -> (Span4, bool) {
	i := frame_slot(key)
	if i < 0 do return {}, false
	return label_box(i)
}

frame_content_extent :: proc(key: string) -> (top, bottom, height: f64, cropped, ok: bool) {
	i := frame_slot(key)
	if i < 0 do return
	layout_dirty_frames()
	fr := &st.frames[i]
	if len(fr.nodes) < 2 do return
	for c := 1; c < int(fr.nodes[0].end); c = int(fr.nodes[c].end) {
		b := paint_box(&fr.nodes[c])
		if b.x < -1 || b.y < -1 do cropped = true
	}
	height = f64(paint_box(&fr.nodes[0]).h)
	top, bottom = math.F64_MAX, -math.F64_MAX
	for c := 1; c < len(fr.nodes); {
		n := &fr.nodes[c]
		b := paint_box(n)
		if b.w > 0 && b.h > 0 {
			top = min(top, f64(b.y))
			bottom = max(bottom, f64(b.y + b.h))
		}
		c = n.clip ? int(n.end) : c + 1
	}
	ok = bottom > top
	return
}
