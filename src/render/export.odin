package renderer

import "core:math"
import "core:slice"
import "core:strings"

// Exporting one node (or frame) as a file. Raster: between export_begin and export_end a frame
// draws only the node's subtree at a scale, on a transparent background, into the host's
// offscreen target; the canvas' own view is saved and restored around it. SVG: export_svg writes
// the laid out subtree as vector shapes, with text as <text> lines in their font families.
Export_View :: struct {
	active:            bool,
	frame:             int,
	first, end:        int,
	cam:               Camera,
	css_w, css_h, dpr: f32,
	options:           Options,
	background:        Color,
}

ex: Export_View
ex_out: strings.Builder

// What an export covers, relative to the frame: a frame's own box, a node's painted area
// (shadows and overflowing children included).
export_area :: proc(fr: ^Frame, node: int) -> Rect {
	n := &fr.nodes[node]
	if node == 0 {
		return n.box
	}
	return n.bounds
}

export_begin :: proc(id: string, scale, max_px: f32) -> (size: [3]f32, ok: bool) {
	ref := st.node_ids[id] or_return
	layout_dirty_frames()
	fr := &st.frames[ref.frame]
	r := export_area(fr, int(ref.node))
	if r.w <= 0 || r.h <= 0 || scale <= 0 {
		return
	}
	s := min(scale, max_px / max(r.w, r.h))
	w := max(math.ceil(r.w * s - 0.01), 1)
	h := max(math.ceil(r.h * s - 0.01), 1)

	if !ex.active {
		ex.cam, ex.css_w, ex.css_h, ex.dpr = st.cam, st.css_w, st.css_h, st.dpr
		ex.options, ex.background = st.options, st.background
	}
	ex.active = true
	ex.frame = int(ref.frame)
	ex.first = int(ref.node)
	ex.end = int(fr.nodes[ref.node].end)
	st.cam = {fr.x + f64(r.x), fr.y + f64(r.y), f64(s)}
	st.css_w, st.css_h, st.dpr = w, h, 1
	st.options += {.Hide_Labels, .Hide_Highlights}
	st.background = {}
	st.dirty = true
	return {w, h, s}, true
}

export_end :: proc() {
	if !ex.active {
		return
	}
	st.cam, st.css_w, st.css_h, st.dpr = ex.cam, ex.css_w, ex.css_h, ex.dpr
	st.options, st.background = ex.options, ex.background
	ex.active = false
	st.dirty = true
}

draw_export :: proc() {
	fr := &st.frames[ex.frame]
	draw_frame(fr, frame_xform(fr), {0, 0, st.css_w, st.css_h}, ex.first, ex.end)
}

// ---------------------------------------------------------------- SVG

Svg_Writer :: struct {
	b:      ^strings.Builder,
	fr:     ^Frame,
	ox, oy: f32, // export origin in frame px
	ids:    int,
}

Svg_Close :: struct {
	end:     u32, // paint position one past the subtree
	clip:    bool,
	opacity: bool,
	stroke:  int, // node whose stroke paints after its subtree, -1 = none
}

// Writes the node's subtree as an SVG document into ex_out and returns its length.
export_svg :: proc(id: string) -> int {
	ref, ok := st.node_ids[id]
	if !ok {
		return -1
	}
	defer free_all(context.temp_allocator)
	layout_dirty_frames()
	if ex_out.buf.allocator.procedure == nil {
		ex_out = strings.builder_make(st.alloc)
	}
	strings.builder_reset(&ex_out)

	fr := &st.frames[ref.frame]
	first := int(ref.node)
	end := int(fr.nodes[first].end)
	area := export_area(fr, first)
	w := Svg_Writer {
		b  = &ex_out,
		fr = fr,
		ox = area.x,
		oy = area.y,
	}
	b := w.b

	strings.write_string(b, `<svg xmlns="http://www.w3.org/2000/svg" width="`)
	svg_num(b, area.w)
	strings.write_string(b, `" height="`)
	svg_num(b, area.h)
	strings.write_string(b, `" viewBox="0 0 `)
	svg_num(b, area.w)
	strings.write_byte(b, ' ')
	svg_num(b, area.h)
	strings.write_string(b, `" fill="none">`)
	svg_fonts(&w, first, end)

	// Walks the subtree in paint order, as draw_frame does.
	stack := make([dynamic]Svg_Close, 0, 32, context.temp_allocator)
	start := paint_index(fr, first)
	// Boxes painting after their negative z children (box_late): node, position, stack depth.
	late_boxes := make([dynamic][3]int, 0, 4, context.temp_allocator)
	for p := start; p < start + end - first; {
		for {
			if l := len(late_boxes) - 1; l >= 0 && p >= late_boxes[l][1] && len(stack) <= late_boxes[l][2] + 1 {
				svg_late_box(&w, &fr.nodes[pop(&late_boxes)[0]])
			} else if len(stack) > 0 && u32(p) >= stack[len(stack) - 1].end {
				svg_close(&w, pop(&stack))
			} else {
				break
			}
		}
		i := paint_node(fr, p)
		n := &fr.nodes[i]
		span := int(n.end) - i
		if n.opacity <= 0.002 {
			p += span
			continue
		}
		has_children := int(n.end) > i + 1
		faded := n.opacity < 0.999
		if faded {
			strings.write_string(b, `<g opacity="`)
			svg_num(b, n.opacity)
			strings.write_string(b, `">`)
		}
		late := has_children && n.kind == .Box && n.late_stroke
		if n.box_late {
			append(&late_boxes, [3]int{i, box_late_at(fr, i, p), len(stack)})
		} else {
			moved := svg_open_xform(&w, n)
			svg_node(&w, n, !late)
			if moved {
				strings.write_string(b, `</g>`)
			}
		}
		if has_children {
			c := Svg_Close {
				end     = u32(p + span),
				opacity = faded,
				stroke  = late ? i : -1,
			}
			if n.clip {
				clip := svg_clip(&w, svg_box(&w, n), n.radius, n.xf)
				strings.write_string(b, `<g clip-path="url(#`)
				strings.write_string(b, clip)
				strings.write_string(b, `)">`)
				c.clip = true
			}
			append(&stack, c)
		} else if faded {
			strings.write_string(b, `</g>`)
		}
		p += 1
	}
	for {
		if l := len(late_boxes) - 1; l >= 0 && len(stack) <= late_boxes[l][2] + 1 {
			svg_late_box(&w, &fr.nodes[pop(&late_boxes)[0]])
		} else if len(stack) > 0 {
			svg_close(&w, pop(&stack))
		} else {
			break
		}
	}
	strings.write_string(b, "</svg>\n")
	return strings.builder_len(ex_out)
}

// A box_late box, drawn inside its own subtree's groups: its clip, if any, cuts its shadow.
svg_late_box :: proc(w: ^Svg_Writer, n: ^Node) {
	moved := svg_open_xform(w, n)
	svg_node(w, n, !(n.kind == .Box && n.late_stroke))
	if moved {
		strings.write_string(w.b, `</g>`)
	}
}

svg_close :: proc(w: ^Svg_Writer, c: Svg_Close) {
	if c.clip {
		strings.write_string(w.b, `</g>`)
	}
	if c.stroke >= 0 {
		n := &w.fr.nodes[c.stroke]
		moved := svg_open_xform(w, n)
		svg_stroke(w, n, svg_box(w, n))
		if moved {
			strings.write_string(w.b, `</g>`)
		}
	}
	if c.opacity {
		strings.write_string(w.b, `</g>`)
	}
}

// Opens a group drawing the node where its transforms put it; svg_box stays its layout box.
svg_open_xform :: proc(w: ^Svg_Writer, n: ^Node) -> bool {
	if n.xf == XFORM_IDENTITY {
		return false
	}
	strings.write_string(w.b, `<g transform="`)
	svg_matrix(w, n.xf)
	strings.write_string(w.b, `">`)
	return true
}

// The node's paint transform in the writer's coordinates, which are offset by (w.ox, w.oy).
svg_matrix :: proc(w: ^Svg_Writer, xf: Xform) {
	o := xform_point(xf, w.ox, w.oy)
	strings.write_string(w.b, `matrix(`)
	for v, k in ([6]f32{xf.scale, xf.yx, xf.xy, xf.scale_y, o.x - w.ox, o.y - w.oy}) {
		if k > 0 {
			strings.write_byte(w.b, ' ')
		}
		svg_num(w.b, v)
	}
	strings.write_byte(w.b, ')')
}

svg_box :: proc(w: ^Svg_Writer, n: ^Node) -> Rect {
	return {n.box.x - w.ox, n.box.y - w.oy, n.box.w, n.box.h}
}

svg_node :: proc(w: ^Svg_Writer, n: ^Node, stroke: bool) {
	box := svg_box(w, n)
	// CSS paints the first shadow on top.
	#reverse for s in w.fr.shadows[n.shadow_first:][:n.shadow_count] {
		if !s.inset {
			svg_shadow(w, n, box, s)
		}
	}
	switch n.kind {
	case .Box, .Rect, .Svg:
		svg_fill(w, n, box)
		svg_inset_shadows(w, n, box)
		if stroke {
			svg_stroke(w, n, box)
		}
		if n.kind == .Svg && n.svg >= 0 {
			svg_inline(w, n, box)
		}
	case .Image:
		svg_inset_shadows(w, n, box)
		svg_image(w, n, box)
		if stroke {
			svg_stroke(w, n, box)
		}
	case .Text:
		svg_text(w, n, box)
	}
}

// The ring between box and inner, filled with c and clipped to clip when given.
svg_ring :: proc(b: ^strings.Builder, box: Rect, r: [4]f32, inner: Rect, inner_r: [4]f32, c: Color, clip: string) {
	strings.write_string(b, `<path fill-rule="evenodd" d="`)
	svg_rrect_path(b, box, r)
	if inner.w > 0 && inner.h > 0 {
		svg_rrect_path(b, inner, inner_r)
	}
	strings.write_byte(b, '"')
	svg_paint(b, "fill", c)
	if clip != "" {
		strings.write_string(b, ` clip-path="url(#`)
		strings.write_string(b, clip)
		strings.write_string(b, `)"`)
	}
	strings.write_string(b, "/>")
}

svg_inset_shadows :: proc(w: ^Svg_Writer, n: ^Node, box: Rect) {
	#reverse for s in w.fr.shadows[n.shadow_first:][:n.shadow_count] {
		if s.inset {
			svg_shadow(w, n, box, s)
		}
	}
}

svg_next_id :: proc(w: ^Svg_Writer, prefix: string) -> string {
	w.ids += 1
	return strings.concatenate({prefix, int_string(w.ids)}, context.temp_allocator)
}

int_string :: proc(v: int) -> string {
	b := strings.builder_make(context.temp_allocator)
	strings.write_int(&b, v)
	return strings.to_string(b)
}

svg_fill :: proc(w: ^Svg_Writer, n: ^Node, box: Rect) {
	b := w.b
	switch n.fill_kind {
	case .None:
	case .Solid:
		svg_shape(b, box, n.radius)
		svg_paint(b, "fill", n.fill)
		strings.write_string(b, "/>")
	case .Gradient:
		g := &w.fr.gradients[n.gradient]
		line := gradient_line(g.angle, box.w, box.h)
		id := svg_next_id(w, "g")
		strings.write_string(b, `<linearGradient id="`)
		strings.write_string(b, id)
		strings.write_string(b, `" gradientUnits="userSpaceOnUse" x1="`)
		svg_num(b, box.x + line[0])
		strings.write_string(b, `" y1="`)
		svg_num(b, box.y + line[1])
		strings.write_string(b, `" x2="`)
		svg_num(b, box.x + line[2])
		strings.write_string(b, `" y2="`)
		svg_num(b, box.y + line[3])
		strings.write_string(b, `">`)
		for stop in g.stops[:g.count] {
			strings.write_string(b, `<stop offset="`)
			svg_num(b, stop.pos)
			strings.write_byte(b, '"')
			svg_paint(b, "stop-color", stop.color)
			strings.write_string(b, "/>")
		}
		strings.write_string(b, `</linearGradient>`)
		svg_shape(b, box, n.radius)
		strings.write_string(b, ` fill="url(#`)
		strings.write_string(b, id)
		strings.write_string(b, `)"/>`)
	case .Image:
		svg_image(w, n, box)
	}
}

// Writes `<rect` or `<path` for a rounded box, without closing the element.
svg_shape :: proc(b: ^strings.Builder, r: Rect, radii: [4]f32) {
	if radii == 0 || (radii[0] == radii[1] && radii[1] == radii[2] && radii[2] == radii[3]) {
		strings.write_string(b, `<rect x="`)
		svg_num(b, r.x)
		strings.write_string(b, `" y="`)
		svg_num(b, r.y)
		strings.write_string(b, `" width="`)
		svg_num(b, max(r.w, 0))
		strings.write_string(b, `" height="`)
		svg_num(b, max(r.h, 0))
		strings.write_byte(b, '"')
		if radii[0] > 0 {
			strings.write_string(b, ` rx="`)
			svg_num(b, min(radii[0], r.w * 0.5, r.h * 0.5))
			strings.write_byte(b, '"')
		}
		return
	}
	strings.write_string(b, `<path d="`)
	svg_rrect_path(b, r, radii)
	strings.write_byte(b, '"')
}

// A rounded rect as path data; radii (tl, tr, br, bl) shrink together when they overlap, as in CSS.
svg_rrect_path :: proc(b: ^strings.Builder, r: Rect, radii: [4]f32) {
	f: f32 = 1
	sums := [4][2]f32 {
		{radii[0] + radii[1], r.w},
		{radii[3] + radii[2], r.w},
		{radii[0] + radii[3], r.h},
		{radii[1] + radii[2], r.h},
	}
	for s in sums {
		if s[0] > s[1] && s[0] > 0 {
			f = min(f, s[1] / s[0])
		}
	}
	k := radii * f
	x0, y0, x1, y1 := r.x, r.y, r.x + r.w, r.y + r.h
	pt :: proc(b: ^strings.Builder, cmd: string, x, y: f32) {
		strings.write_string(b, cmd)
		svg_num(b, x)
		strings.write_byte(b, ' ')
		svg_num(b, y)
	}
	arc :: proc(b: ^strings.Builder, rad, x, y: f32) {
		if rad <= 0 {
			pt(b, "L", x, y)
			return
		}
		strings.write_string(b, "A")
		svg_num(b, rad)
		strings.write_byte(b, ' ')
		svg_num(b, rad)
		strings.write_string(b, " 0 0 1 ")
		svg_num(b, x)
		strings.write_byte(b, ' ')
		svg_num(b, y)
	}
	pt(b, "M", x0 + k[0], y0)
	pt(b, "L", x1 - k[1], y0)
	arc(b, k[1], x1, y0 + k[1])
	pt(b, "L", x1, y1 - k[2])
	arc(b, k[2], x1 - k[2], y1)
	pt(b, "L", x0 + k[3], y1)
	arc(b, k[3], x0, y1 - k[3])
	pt(b, "L", x0, y0 + k[0])
	arc(b, k[0], x0 + k[0], y0)
	strings.write_byte(b, 'Z')
}

// A clip path of box, moved by xf (a node's paint transform) when given.
svg_clip :: proc(w: ^Svg_Writer, box: Rect, radii: [4]f32, xf := XFORM_IDENTITY) -> string {
	id := svg_next_id(w, "c")
	strings.write_string(w.b, `<clipPath id="`)
	strings.write_string(w.b, id)
	strings.write_string(w.b, `">`)
	svg_shape(w.b, box, radii)
	if xf != XFORM_IDENTITY {
		strings.write_string(w.b, ` transform="`)
		svg_matrix(w, xf)
		strings.write_byte(w.b, '"')
	}
	strings.write_string(w.b, `/></clipPath>`)
	return id
}

svg_stroke :: proc(w: ^Svg_Writer, n: ^Node, box: Rect) {
	sw := n.stroke_width
	if sw <= 0 || (n.stroke.a == 0 && !n.stroke_multi) {
		return
	}
	b := w.b
	if n.stroke_sides {
		// Per-side borders are the ring between the box and the box inset by each width.
		s := n.stroke_widths
		inner := Rect{box.x + s[3], box.y + s[0], box.w - s[1] - s[3], box.h - s[0] - s[2]}
		r := n.radius
		inner_r := [4]f32 {
			max(r[0] - max(s[0], s[3]), 0),
			max(r[1] - max(s[0], s[1]), 0),
			max(r[2] - max(s[2], s[1]), 0),
			max(r[3] - max(s[2], s[3]), 0),
		}
		if !n.stroke_multi {
			svg_ring(b, box, r, inner, inner_r, n.stroke, "")
			return
		}
		// A colour's sides are the trapezoids from the box's edges to where the corner seams meet.
		k := min(box.w / max(s[1] + s[3], 1e-3), box.h / max(s[0] + s[2], 1e-3))
		x0, y0, x1, y1 := box.x, box.y, box.x + box.w, box.y + box.h
		quads := [4][4][2]f32 {
			{{x0, y0}, {x1, y0}, {x1 - s[1] * k, y0 + s[0] * k}, {x0 + s[3] * k, y0 + s[0] * k}},
			{{x1, y0}, {x1, y1}, {x1 - s[1] * k, y1 - s[2] * k}, {x1 - s[1] * k, y0 + s[0] * k}},
			{{x1, y1}, {x0, y1}, {x0 + s[3] * k, y1 - s[2] * k}, {x1 - s[1] * k, y1 - s[2] * k}},
			{{x0, y1}, {x0, y0}, {x0 + s[3] * k, y0 + s[0] * k}, {x0 + s[3] * k, y1 - s[2] * k}},
		}
		done: bit_set[0 ..< 4;u8]
		for side in 0 ..< 4 {
			if side in done || s[side] <= 0 {
				continue
			}
			clip := svg_next_id(w, "c")
			strings.write_string(b, `<clipPath id="`)
			strings.write_string(b, clip)
			strings.write_string(b, `"><path d="`)
			for j in side ..< 4 {
				if s[j] <= 0 || n.stroke_colors[j] != n.stroke_colors[side] {
					continue
				}
				done += {j}
				for q, m in quads[j] {
					strings.write_byte(b, m == 0 ? 'M' : 'L')
					svg_num(b, q.x)
					strings.write_byte(b, ' ')
					svg_num(b, q.y)
				}
				strings.write_byte(b, 'Z')
			}
			strings.write_string(b, `"/></clipPath>`)
			svg_ring(b, box, r, inner, inner_r, n.stroke_colors[side], clip)
		}
		return
	}
	d: f32
	switch n.stroke_align {
	case .Inside:
		d = sw * 0.5
	case .Center:
	case .Outside:
		d = -sw * 0.5
	}
	r := box
	r.x += d
	r.y += d
	r.w -= 2 * d
	r.h -= 2 * d
	radii: [4]f32
	for k in 0 ..< 4 {
		if n.radius[k] > 0 {
			radii[k] = max(n.radius[k] - d, 0)
		}
	}
	svg_shape(b, r, radii)
	svg_paint(b, "stroke", n.stroke)
	strings.write_string(b, ` stroke-width="`)
	svg_num(b, sw)
	strings.write_byte(b, '"')
	svg_dashes(b, n.stroke_style, sw, r, radii)
	strings.write_string(b, `/>`)
}

// The canvas's dash pattern (dash_pattern in gpu.wgsl) as a closed path's dasharray. Per-side
// borders stay solid here.
svg_dashes :: proc(b: ^strings.Builder, style: Stroke_Style, w: f32, r: Rect, radii: [4]f32) {
	if style == .Solid {
		return
	}
	corner := min(r.w, r.h) * 0.5
	perimeter := 2 * (r.w + r.h)
	for k in 0 ..< 4 {
		perimeter -= (2 - math.PI * 0.5) * min(radii[k], corner)
	}
	if style == .Dotted && w > 3 {
		period := perimeter / max(math.round(perimeter / (2 * w)), 1)
		strings.write_string(b, ` stroke-linecap="round" stroke-dasharray="0 `)
		svg_num(b, period)
		strings.write_byte(b, '"')
		return
	}
	dash, gap := 3 * w, 2 * w
	switch {
	case style == .Dotted:
		dash, gap = w, w
	case w >= 3:
		dash, gap = 2 * w, w
	}
	if perimeter <= 2 * dash {
		return
	}
	if perimeter <= 2 * (dash + gap) {
		f := perimeter / (2 * (dash + gap))
		dash, gap = dash * f, gap * f
	} else {
		n := math.round(perimeter / (dash + gap))
		gap = (perimeter - n * dash) / n
	}
	strings.write_string(b, ` stroke-dasharray="`)
	svg_num(b, dash)
	strings.write_byte(b, ' ')
	svg_num(b, gap)
	strings.write_byte(b, '"')
}

svg_shadow :: proc(w: ^Svg_Writer, n: ^Node, box: Rect, s: Shadow) {
	box := box
	b := w.b
	if s.color.a == 0 {
		return
	}
	sigma := s.blur * 0.5
	pad := 3 * sigma + abs(s.x) + abs(s.y) + abs(s.spread) + 1
	shape: Rect
	shape_r: [4]f32
	clip: string
	if s.inset {
		inner, inner_r := padding_box(n, box, n.radius, 1)
		if inner.w <= 0 || inner.h <= 0 {
			return
		}
		shape = Rect {
			inner.x + s.x + s.spread,
			inner.y + s.y + s.spread,
			inner.w - 2 * s.spread,
			inner.h - 2 * s.spread,
		}
		shape_r = spread_radii(inner_r, -s.spread)
		clip = svg_clip(w, inner, inner_r)
		box = inner
	} else {
		shape = Rect{box.x + s.x - s.spread, box.y + s.y - s.spread, box.w + 2 * s.spread, box.h + 2 * s.spread}
		if shape.w <= 0 || shape.h <= 0 {
			return
		}
		shape_r = spread_radii(n.radius, s.spread)
		// Outer shadows show only outside the border box.
		clip = svg_next_id(w, "c")
		strings.write_string(b, `<clipPath id="`)
		strings.write_string(b, clip)
		strings.write_string(b, `"><path clip-rule="evenodd" d="`)
		svg_rect_path(b, rect_expand(rect_union(box, shape), pad))
		svg_rrect_path(b, box, n.radius)
		strings.write_string(b, `"/></clipPath>`)
	}
	filter: string
	if sigma > 0 {
		filter = svg_next_id(w, "f")
		r := rect_expand(rect_union(box, shape), pad)
		strings.write_string(b, `<filter id="`)
		strings.write_string(b, filter)
		strings.write_string(b, `" filterUnits="userSpaceOnUse" x="`)
		svg_num(b, r.x)
		strings.write_string(b, `" y="`)
		svg_num(b, r.y)
		strings.write_string(b, `" width="`)
		svg_num(b, r.w)
		strings.write_string(b, `" height="`)
		svg_num(b, r.h)
		strings.write_string(b, `"><feGaussianBlur stdDeviation="`)
		svg_num(b, sigma)
		strings.write_string(b, `"/></filter>`)
	}
	strings.write_string(b, `<g clip-path="url(#`)
	strings.write_string(b, clip)
	strings.write_string(b, `)">`)
	if s.inset {
		// The padding box around a hole the shadow's shape cuts out of it.
		strings.write_string(b, `<path fill-rule="evenodd" d="`)
		svg_rect_path(b, rect_expand(box, pad))
		if shape.w > 0 && shape.h > 0 {
			svg_rrect_path(b, shape, shape_r)
		}
		strings.write_byte(b, '"')
	} else {
		svg_shape(b, shape, shape_r)
	}
	svg_paint(b, "fill", s.color)
	if filter != "" {
		strings.write_string(b, ` filter="url(#`)
		strings.write_string(b, filter)
		strings.write_string(b, `)"`)
	}
	strings.write_string(b, "/></g>")
}

svg_rect_path :: proc(b: ^strings.Builder, r: Rect) {
	svg_rrect_path(b, r, {})
}

// Images keep their URL; the host inlines them as data URLs so the file stands alone.
svg_image :: proc(w: ^Svg_Writer, n: ^Node, box: Rect) {
	if n.image < 0 || box.w <= 0 || box.h <= 0 {
		return
	}
	img := &st.images[n.image]
	b := w.b
	clip := svg_clip(w, box, n.radius)
	r := box
	aspect := "none"
	if img.state == .Ready && img.w > 0 && img.h > 0 {
		uv := fit_uv(n.fit, n.image_pos, box.w, box.h, img.w, img.h)
		r.w = box.w / max(uv[2] - uv[0], 0.0001)
		r.h = box.h / max(uv[3] - uv[1], 0.0001)
		r.x = box.x - uv[0] * r.w
		r.y = box.y - uv[1] * r.h
	} else if n.fit != .Fill {
		align :: proc(f: f32, axis: string) -> string {
			if f < 0.25 {
				return strings.concatenate({axis, "Min"}, context.temp_allocator)
			}
			if f > 0.75 {
				return strings.concatenate({axis, "Max"}, context.temp_allocator)
			}
			return strings.concatenate({axis, "Mid"}, context.temp_allocator)
		}
		aspect = strings.concatenate(
			{align(n.image_pos.x, "x"), align(n.image_pos.y, "Y"), n.fit == .Cover ? " slice" : " meet"},
			context.temp_allocator,
		)
	}
	strings.write_string(b, `<image href="`)
	svg_escape(b, img.url)
	strings.write_string(b, `" x="`)
	svg_num(b, r.x)
	strings.write_string(b, `" y="`)
	svg_num(b, r.y)
	strings.write_string(b, `" width="`)
	svg_num(b, r.w)
	strings.write_string(b, `" height="`)
	svg_num(b, r.h)
	strings.write_string(b, `" preserveAspectRatio="`)
	strings.write_string(b, aspect)
	strings.write_string(b, `" clip-path="url(#`)
	strings.write_string(b, clip)
	strings.write_string(b, `)"/>`)
}

svg_font_attrs :: proc(b: ^strings.Builder, style: int) {
	if style < 0 || style >= len(st.styles) {
		return
	}
	s := &st.styles[style]
	strings.write_string(b, ` font-family="`)
	svg_escape(b, s.family)
	strings.write_string(b, `" font-weight="`)
	strings.write_int(b, int(s.weight))
	strings.write_byte(b, '"')
	if s.italic {
		strings.write_string(b, ` font-style="italic"`)
	}
}

// One <text> per node and one positioned <tspan> per laid out line, so wrapping matches the
// canvas; rich text runs are nested tspans. Viewers shape the text themselves, so widths can
// differ slightly when they lack the font.
svg_text :: proc(w: ^Svg_Writer, n: ^Node, box: Rect) {
	fr := w.fr
	b := w.b
	lines := fr.lines[n.line_first:][:n.line_count]
	if len(lines) == 0 {
		return
	}
	text := str_get(fr, n.text)
	spans := fr.spans[n.span_first:][:n.span_count]
	rtl := lines[0].rtl

	strings.write_string(b, `<text xml:space="preserve"`)
	svg_font_attrs(b, int(n.font))
	strings.write_string(b, ` font-size="`)
	svg_num(b, n.font_size)
	strings.write_byte(b, '"')
	if n.letter_spacing != 0 {
		strings.write_string(b, ` letter-spacing="`)
		svg_num(b, n.letter_spacing)
		strings.write_byte(b, '"')
	}
	if n.features != 0 {
		strings.write_string(b, ` style="font-feature-settings:`)
		for f, i in st.shaper.feature_sets[n.features] {
			strings.write_string(b, i > 0 ? ", '" : "'")
			for k in 0 ..< 4 {
				strings.write_byte(b, u8(f.tag >> (24 - 8 * uint(k))))
			}
			strings.write_string(b, "' ")
			strings.write_uint(b, uint(f.value))
		}
		strings.write_byte(b, '"')
	}
	if rtl {
		strings.write_string(b, ` direction="rtl" text-anchor="end"`)
	}
	svg_paint(b, "fill", n.fill)
	strings.write_byte(b, '>')
	for line in lines {
		start, end := int(line.start), int(line.end)
		if start > end || end > len(text) {
			continue
		}
		strings.write_string(b, `<tspan x="`)
		svg_num(b, box.x + line.x + (rtl ? line.w : 0))
		strings.write_string(b, `" y="`)
		svg_num(b, box.y + line.baseline)
		strings.write_string(b, `">`)
		last := -1
		if len(spans) == 0 {
			svg_escape(b, text[start:end])
		} else {
			at := start
			for sp, k in spans {
				s0, s1 := max(int(sp.start), start), min(int(sp.end), end)
				if s0 >= s1 {
					continue
				}
				if s0 > at {
					svg_escape(b, text[at:s0])
				}
				svg_span_open(b, sp)
				svg_escape(b, text[s0:s1])
				strings.write_string(b, `</tspan>`)
				at = s1
				last = k
			}
			if at < end {
				svg_escape(b, text[at:end])
			}
		}
		if line.ellipsis {
			if last >= 0 {
				svg_span_open(b, spans[last])
				strings.write_string(b, ELLIPSIS)
				strings.write_string(b, `</tspan>`)
			} else {
				strings.write_string(b, ELLIPSIS)
			}
		}
		strings.write_string(b, `</tspan>`)
	}
	strings.write_string(b, `</text>`)

	for d in fr.decos[n.deco_first:][:n.deco_count] {
		h := max(d.h, 1)
		x, y := box.x + d.x, box.y + d.y
		switch d.style {
		case .Solid, .Double:
			svg_shape(b, {x, y, d.w, h}, 0)
			svg_paint(b, "fill", d.color)
		case .Dotted, .Dashed:
			strings.write_string(b, `<line x1="`)
			svg_num(b, x)
			strings.write_string(b, `" y1="`)
			svg_num(b, y + h * 0.5)
			strings.write_string(b, `" x2="`)
			svg_num(b, x + d.w)
			strings.write_string(b, `" y2="`)
			svg_num(b, y + h * 0.5)
			strings.write_string(b, `" stroke-width="`)
			svg_num(b, h)
			strings.write_string(b, `" stroke-dasharray="`)
			svg_num(b, d.style == .Dotted ? h : 2 * h)
			strings.write_byte(b, ' ')
			svg_num(b, h)
			strings.write_byte(b, '"')
			svg_paint(b, "stroke", d.color)
		case .Wavy:
			amp, length := WAVE_AMPLITUDE * h, WAVE_LENGTH * h
			mid := y + h * 0.5 + amp
			step := max(length / 16, d.w / 2000)
			strings.write_string(b, `<path d="M`)
			for at: f32 = 0;; at += step {
				at := min(at, d.w)
				svg_num(b, x + at)
				strings.write_byte(b, ' ')
				svg_num(b, mid + amp * math.sin(at / length * math.TAU))
				if at >= d.w {
					break
				}
				strings.write_string(b, " L")
			}
			strings.write_string(b, `" fill="none" stroke-linecap="round" stroke-linejoin="round" stroke-width="`)
			svg_num(b, h)
			strings.write_byte(b, '"')
			svg_paint(b, "stroke", d.color)
		}
		strings.write_string(b, "/>")
	}
}

svg_span_open :: proc(b: ^strings.Builder, sp: Span) {
	strings.write_string(b, `<tspan`)
	svg_font_attrs(b, int(sp.font))
	svg_paint(b, "fill", sp.color)
	strings.write_byte(b, '>')
}

// Inlines the node's SVG markup as a nested <svg> placed on its box. Its root loses width,
// height, x and y and gains a viewBox from them when it has none; currentColor is its color.
svg_inline :: proc(w: ^Svg_Writer, n: ^Node, box: Rect) {
	s := &st.svgs[n.svg]
	markup, _, _ := strings.partition(s.key, "\x00")
	start := strings.index(markup, "<svg")
	if start < 0 {
		return
	}
	j := start + 4
	quote: u8
	for ; j < len(markup); j += 1 {
		c := markup[j]
		if quote != 0 {
			if c == quote {
				quote = 0
			}
		} else if c == '"' || c == '\'' {
			quote = c
		} else if c == '>' {
			break
		}
	}
	if j >= len(markup) {
		return
	}
	self_closing := markup[j - 1] == '/'
	attrs := markup[start + 4:self_closing ? j - 1 : j]
	b := w.b

	strings.write_string(b, "<svg")
	vw, vh: string
	has_view, has_color := false, false
	pos := 0
	for pos < len(attrs) {
		for pos < len(attrs) && strings.is_space(rune(attrs[pos])) {
			pos += 1
		}
		name_start := pos
		for pos < len(attrs) && attrs[pos] != '=' && !strings.is_space(rune(attrs[pos])) {
			pos += 1
		}
		name := attrs[name_start:pos]
		if name == "" {
			pos += 1
			continue
		}
		for pos < len(attrs) && strings.is_space(rune(attrs[pos])) {
			pos += 1
		}
		value, q := "", u8('"')
		if pos < len(attrs) && attrs[pos] == '=' {
			pos += 1
			for pos < len(attrs) && strings.is_space(rune(attrs[pos])) {
				pos += 1
			}
			if pos < len(attrs) && (attrs[pos] == '"' || attrs[pos] == '\'') {
				q = attrs[pos]
				close := strings.index_byte(attrs[pos + 1:], q)
				if close < 0 {
					break
				}
				value = attrs[pos + 1:][:close]
				pos += close + 2
			} else {
				v0 := pos
				for pos < len(attrs) && !strings.is_space(rune(attrs[pos])) {
					pos += 1
				}
				value = attrs[v0:pos]
			}
		}
		switch strings.to_lower(name, context.temp_allocator) {
		case "width":
			vw = value
			continue
		case "height":
			vh = value
			continue
		case "x", "y":
			continue
		case "viewbox":
			has_view = true
		case "color":
			has_color = true
		}
		strings.write_byte(b, ' ')
		strings.write_string(b, name)
		strings.write_string(b, "=")
		strings.write_byte(b, q)
		strings.write_string(b, value)
		strings.write_byte(b, q)
	}
	if !has_view {
		vw = strings.trim_suffix(strings.trim_space(vw), "px")
		vh = strings.trim_suffix(strings.trim_space(vh), "px")
		if vw != "" && vh != "" && is_number(vw) && is_number(vh) {
			strings.write_string(b, ` viewBox="0 0 `)
			strings.write_string(b, vw)
			strings.write_byte(b, ' ')
			strings.write_string(b, vh)
			strings.write_byte(b, '"')
		}
	}
	strings.write_string(b, ` x="`)
	svg_num(b, box.x)
	strings.write_string(b, `" y="`)
	svg_num(b, box.y)
	strings.write_string(b, `" width="`)
	svg_num(b, box.w)
	strings.write_string(b, `" height="`)
	svg_num(b, box.h)
	strings.write_byte(b, '"')
	if !has_color {
		svg_paint(b, "color", s.color)
	}
	strings.write_string(b, self_closing ? "/>" : ">")
	strings.write_string(b, strings.trim_space(markup[j + 1:]))
}

is_number :: proc(s: string) -> bool {
	for c in s {
		if (c < '0' || c > '9') && c != '.' {
			return false
		}
	}
	return true
}

// Loads the Google Fonts families the text uses, for viewers that render the file in a browser.
svg_fonts :: proc(w: ^Svg_Writer, first, end: int) {
	Key :: struct {
		family: string,
		italic: bool,
		weight: i32,
	}
	keys := make([dynamic]Key, 0, 8, context.temp_allocator)
	add :: proc(keys: ^[dynamic]Key, style: int) {
		if style < 0 || style >= len(st.styles) {
			return
		}
		s := &st.styles[style]
		k := Key{s.family, s.italic, s.weight}
		if !slice.contains(keys[:], k) {
			append(keys, k)
		}
	}
	for &n in w.fr.nodes[first:end] {
		if n.kind != .Text {
			continue
		}
		add(&keys, int(n.font))
		for sp in w.fr.spans[n.span_first:][:n.span_count] {
			add(&keys, int(sp.font))
		}
	}
	if len(keys) == 0 {
		return
	}
	slice.sort_by(keys[:], proc(a, b: Key) -> bool {
		if a.family != b.family {
			return a.family < b.family
		}
		if a.italic != b.italic {
			return !a.italic
		}
		return a.weight < b.weight
	})
	b := w.b
	strings.write_string(b, "<style><![CDATA[")
	for i := 0; i < len(keys); {
		family := keys[i].family
		strings.write_string(b, `@import url("https://fonts.googleapis.com/css2?family=`)
		for c in family {
			if c == ' ' {
				strings.write_byte(b, '+')
			} else if c != '"' && c != '&' && c != ']' {
				strings.write_rune(b, c)
			}
		}
		strings.write_string(b, ":ital,wght@")
		from := i
		for ; i < len(keys) && keys[i].family == family; i += 1 {
			if i > from {
				strings.write_byte(b, ';')
			}
			strings.write_string(b, keys[i].italic ? "1," : "0,")
			strings.write_int(b, int(keys[i].weight))
		}
		strings.write_string(b, `&display=swap");`)
	}
	strings.write_string(b, "]]></style>")
}

svg_paint :: proc(b: ^strings.Builder, attr: string, c: Color) {
	HEX := "0123456789abcdef"
	strings.write_byte(b, ' ')
	strings.write_string(b, attr)
	strings.write_string(b, `="#`)
	for k in 0 ..< 3 {
		strings.write_byte(b, HEX[c[k] >> 4])
		strings.write_byte(b, HEX[c[k] & 15])
	}
	strings.write_byte(b, '"')
	if c.a < 255 && attr != "color" {
		strings.write_byte(b, ' ')
		strings.write_string(b, attr == "stop-color" ? "stop" : attr)
		strings.write_string(b, `-opacity="`)
		svg_num(b, f32(c.a) / 255)
		strings.write_byte(b, '"')
	}
}

// Up to two decimals, without trailing zeros.
svg_num :: proc(b: ^strings.Builder, v: f32) {
	x := math.round(f64(v) * 100)
	if x < 0 {
		strings.write_byte(b, '-')
		x = -x
	}
	whole := i64(x) / 100
	frac := i64(x) % 100
	strings.write_i64(b, whole)
	if frac != 0 {
		strings.write_byte(b, '.')
		strings.write_byte(b, u8('0' + frac / 10))
		if frac % 10 != 0 {
			strings.write_byte(b, u8('0' + frac % 10))
		}
	}
}

svg_escape :: proc(b: ^strings.Builder, s: string) {
	for c in s {
		switch c {
		case '&':
			strings.write_string(b, "&amp;")
		case '<':
			strings.write_string(b, "&lt;")
		case '>':
			strings.write_string(b, "&gt;")
		case '"':
			strings.write_string(b, "&quot;")
		case:
			strings.write_rune(b, c)
		}
	}
}
