package renderer

import d "../design"

// The renderer draws a frame from its design document, expanded: this flattens the tree into
// the frame's pre-order nodes and pools. Values round as the stored HTML does, to hundredths.

frame_from_document :: proc(doc: d.Document, fr: ^Frame) {
	node_from_design(fr, d.Node(doc.root), true, false)
	root := &fr.nodes[0]
	root.clip = true
	if doc.hug_w do root.w_mode = .Hug
	if doc.hug_h do root.h_mode = .Hug
}

@(private = "file")
r2 :: proc(v: f64) -> f32 {return f32(d.round2(v))}

@(private = "file")
rgba :: proc(c: d.Color) -> Color {return {c.r, c.g, c.b, c.a}}

@(private = "file")
quad :: proc(q: [4]f64) -> [4]f32 {return {r2(q[0]), r2(q[1]), r2(q[2]), r2(q[3])}}

@(private = "file")
size_of_design :: proc(s: d.Size) -> (v: f32, mode: Size_Mode, pct: f32) {
	switch s.mode {
	case .Hug:
		return 0, .Hug, 0
	case .Fill:
		return 0, .Fill, 0
	case .Percent:
		return 0, .Hug, f32(s.percent) / 100
	case .Fixed:
	}
	return r2(s.px), .Fixed, 0
}

@(private = "file")
length :: proc(l: d.Length) -> (f32, bool) {
	if l.percent do return f32(l.value) / 100, true
	return f32(d.round4(l.value)), false
}

@(private = "file")
deco :: proc(dec: d.Decoration) -> Text_Deco {
	out := Text_Deco {
		style     = Deco_Style(dec.style),
		thickness = f32(dec.thickness),
	}
	for line in dec.lines do out.lines += {Decoration(line)}
	if c, ok := dec.color.?; ok do out.color, out.has_color = rgba(c), true
	return out
}

@(private = "file")
track :: proc(t: d.Track) -> Track {
	size :: proc(s: d.Track_Size) -> Track_Size {
		switch s.unit {
		case .Px:
			return {.Px, r2(s.value)}
		case .Percent:
			return {.Percent, f32(s.value) / 100}
		case .Fr:
			return {.Fr, f32(s.value)}
		case .Auto, .Min_Content, .Max_Content:
		}
		return {Track_Unit(s.unit), 0}
	}
	return {min = size(t.min), max = size(t.max), repeat = Track_Repeat(t.repeat)}
}

@(private = "file")
tracks :: proc(fr: ^Frame, ts: []d.Track) -> Track_Range {
	first := len(fr.tracks)
	for t in ts do append(&fr.tracks, track(t))
	return {u32(first), u32(len(ts))}
}

@(private = "file")
place :: proc(p: d.Grid_Place) -> [3]i16 {
	span := p.span == 1 ? 0 : p.span
	return {i16(clamp(p.start, -1000, 1000)), i16(clamp(p.end, -1000, 1000)), i16(clamp(span, -1000, 1000))}
}

@(private = "file")
paint :: proc(fr: ^Frame, n: ^Node, p: d.Paint) {
	switch f in p.fill {
	case d.Solid:
		n.fill, n.fill_kind = rgba(f.color), .Solid

	case d.Linear_Gradient:
		if len(f.stops) == 0 do break

		g := Gradient {
			angle = r2(f.angle),
			count = u32(min(len(f.stops), MAX_STOPS)),
		}

		for i in 0 ..< int(g.count) {
			s := f.stops[i]
			pos, has := s.pos.?
			if !has do pos = g.count == 1 ? 0 : f64(i) / f64(g.count - 1)
			g.stops[i] = {f32(pos), rgba(s.color)}
		}

		append(&fr.gradients, g)
		n.fill_kind, n.gradient = .Gradient, u32(len(fr.gradients) - 1)

	case d.Image_Fill:
		if f.src == "" do break
		n.fill_kind, n.image = .Image, i32(image_intern(f.src))
		n.fit, n.image_pos = Image_Fit(f.fit), {f32(f.position[0]), f32(f.position[1])}
	}

	if s, ok := p.stroke.?; ok {
		n.stroke = rgba(s.color)

		if colors, multi := s.side_colors.?; multi {
			n.stroke_multi = true
			for c, i in colors do n.stroke_colors[i] = rgba(c)
		}

		w := quad(s.width)
		n.stroke_widths = w
		n.stroke_width = max(w[0], w[1], w[2], w[3])
		n.stroke_sides = n.stroke_multi || w[0] != w[1] || w[1] != w[2] || w[2] != w[3]
		n.stroke_align = n.stroke_sides ? .Inside : Stroke_Align(s.align)
		n.stroke_style = Stroke_Style(s.style)
	}

	n.radius = quad(p.radius)
	n.shadow_first = u32(len(fr.shadows))

	for s in p.shadows {
		append(&fr.shadows, Shadow{r2(s.x), r2(s.y), r2(s.blur), r2(s.spread), rgba(s.color), s.inset})
	}

	n.shadow_count = u32(len(p.shadows))
}

@(private = "file")
node_from_design :: proc(fr: ^Frame, node: d.Node, is_root, in_grid: bool) {
	b := d.base_of(node)
	index := len(fr.nodes)

	append(
		&fr.nodes,
		Node {
			kind = .Box,
			opacity = 1,
			max_w = max(f32),
			max_h = max(f32),
			image = -1,
			image_pos = {0.5, 0.5},
			svg = -1,
			origin = {0.5, 0.5},
			origin_pct = {0, 1},
			xf = XFORM_IDENTITY,
		},
	)

	n := &fr.nodes[index]
	n.id = str_put(fr, b.id)
	n.name = str_put(fr, b.name)
	n.w, n.w_mode, n.pct_w = size_of_design(b.w)
	n.h, n.h_mode, n.pct_h = size_of_design(b.h)

	if is_root {
		n.anchors = {.Left, .Top}
	} else if b.absolute {
		n.absolute = true
		if v, ok := b.x.?; ok do n.x, n.anchors = r2(v), n.anchors + {.Left}
		if v, ok := b.y.?; ok do n.y, n.anchors = r2(v), n.anchors + {.Top}
		if v, ok := b.right.?; ok do n.right, n.anchors = r2(v), n.anchors + {.Right}
		if v, ok := b.bottom.?; ok do n.bottom, n.anchors = r2(v), n.anchors + {.Bottom}
	}

	if v, ok := b.min_w.?; ok do n.min_w, n.min_w_set = r2(v), true
	if v, ok := b.max_w.?; ok do n.max_w = r2(v)
	if v, ok := b.min_h.?; ok do n.min_h = r2(v)
	if v, ok := b.max_h.?; ok do n.max_h = r2(v)
	n.grow = r2(b.grow)
	if a, ok := b.align_self.?; ok do n.align_self = Align_Self(int(a) + 1)
	if a, ok := b.justify_self.?; ok do n.justify_self = Align_Self(int(a) + 1)
	if v, ok := b.opacity.?; ok do n.opacity = f32(v)

	n.margin = quad(b.margin.px)
	for auto, i in b.margin.auto do if auto do n.margin_auto += {i}
	if z, ok := b.z.?; ok do n.z, n.z_set = i32(z), true
	n.isolate = b.isolate

	n.transform_first = u32(len(fr.transforms))
	for t in b.transforms {
		f := Transform_Fn {
			kind = Transform_Kind(t.kind),
		}

		for l, axis in ([2]d.Length{t.x, t.y}) {
			pct: bool
			f.v[axis], pct = length(l)
			if pct do f.pct += {axis}
		}

		append(&fr.transforms, f)
	}
	n.transform_count = u32(len(b.transforms))

	if o, ok := b.origin.?; ok {
		n.origin_pct = {}
		for l, axis in o {
			pct: bool
			n.origin[axis], pct = length(l)
			if pct do n.origin_pct += {axis}
		}
	}
	col, row := place(b.grid_column), place(b.grid_row)
	if in_grid || col != {} || row != {} {
		g := grid_add(fr, n)
		g.grid_col, g.grid_row = col, row
	}

	children: []d.Node
	switch v in node {
	case ^d.Box:
		n.layout = Layout_Mode(v.layout)
		n.gap = r2(v.gap)
		n.padding = quad(v.padding)
		n.align, n.justify, n.wrap = Align(v.align), Justify(v.justify), v.wrap
		n.clip = v.clip
		if n.layout == .Grid {
			g := grid_add(fr, n)
			g.cols = tracks(fr, v.grid.columns[:])
			g.rows = tracks(fr, v.grid.rows[:])
			g.auto_row = track(v.grid.auto_rows)
			g.row_gap = n.gap
			if gap, ok := v.grid.row_gap.?; ok do g.row_gap = r2(gap)
		}
		n.justify_items = Align(v.grid.justify_items)
		if a, ok := v.grid.align_content.?; ok do n.align_content, n.align_content_set = Justify(a), true

		paint(fr, n, v.paint)
		children = v.children[:]

	case ^d.Instance:
		// Expansion replaces instances; one left over draws as an empty box.
		children = v.children[:]

	case ^d.Rect:
		n.kind = .Rect
		paint(fr, n, v.paint)

	case ^d.Image:
		n.kind = .Image
		paint(fr, n, v.paint)
		if v.src != "" do n.image = i32(image_intern(v.src))
		n.fit, n.image_pos = Image_Fit(v.fit), {f32(v.position[0]), f32(v.position[1])}
	case ^d.SVG:
		n.kind = .Svg
		if v.markup != "" do n.svg = i32(svg_intern(v.markup, rgba(v.color)))
	case ^d.Text:
		n.kind = .Text
		text_from_design(fr, n, v)
	}

	grid := fr.nodes[index].layout == .Grid
	for child in children do node_from_design(fr, child, false, grid)
	fr.nodes[index].end = u32(len(fr.nodes))
}

@(private = "file")
shown_text :: proc(text: string, transform: d.Text_Transform) -> string {
	context.allocator = context.temp_allocator
	return d.apply_transform(text, transform)
}

@(private = "file")
text_from_design :: proc(fr: ^Frame, n: ^Node, t: ^d.Text) {
	ty := t.typography
	family := ty.font_family != "" ? ty.font_family : "Inter"
	weight := ty.font_weight != 0 ? i32(ty.font_weight) : 400
	ti := text_add(fr, n)
	ti.font = u16(font_intern(family, weight, ty.italic))
	ti.family = str_put(fr, family)
	n.fill, n.fill_kind = rgba(ty.color), .Solid
	if size := r2(ty.font_size); size != 0 do ti.font_size = size
	ti.line_height = f32(d.round4(ty.line_height))
	ti.letter_spacing = r2(ty.letter_spacing)
	n.text_align = Text_Align(ty.text_align)
	ti.decoration = deco(ty.decoration)
	ti.features = feature_intern(string(ty.font_features))
	n.max_lines = u16(clamp(t.max_lines, 0, 65535))
	n.nowrap = t.no_wrap

	if len(t.spans) == 0 {
		shown := shown_text(t.text, t.transform)
		ti.text = str_put(fr, shown)
		if shown != t.text do ti.source = str_put(fr, t.text)
		return
	}

	// Span texts go into the pool back to back, so the node's text is their concatenation and
	// the plain-text paths (measuring, breaking) work unchanged.
	ti.span_first = u32(len(fr.spans))
	ti.span_count = u32(len(t.spans))
	off := len(fr.strings)
	transformed := false

	for s in t.spans {
		at := u32(len(fr.strings) - off)
		shown := shown_text(s.text, t.transform)
		transformed ||= shown != s.text
		str_put(fr, shown)

		sp := Span {
			start    = at,
			end      = at + u32(len(shown)),
			font     = u16(
				font_intern(
					s.font_family.? or_else family,
					i32(s.font_weight.? or_else int(weight)),
					s.italic.? or_else ty.italic,
				),
			),
			color    = n.fill,
			features = ti.features,
		}

		if c, ok := s.color.?; ok do sp.color = rgba(c)
		// CSS decorations propagate to descendants and cannot be removed by them.
		sp.decoration = ti.decoration
		if dec, ok := s.decoration.?; ok && dec.lines != {} do sp.decoration = deco(dec)
		sp.decoration.lines += ti.decoration.lines
		if f, ok := s.font_features.?; ok do sp.features = feature_intern(string(f))

		append(&fr.spans, sp)
	}

	ti.text = {u32(off), u32(len(fr.strings) - off)}
	if transformed {
		src := len(fr.strings)
		for s in t.spans do str_put(fr, s.text)
		ti.source = {u32(src), u32(len(fr.strings) - src)}
	}
}
