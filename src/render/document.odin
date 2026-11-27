package renderer

import "app:design"

// The renderer draws a frame from its design document, expanded: this flattens the tree into
// the frame's pre-order nodes and pools. Values round as the stored HTML does, to hundredths.

GRID_LINE_LIMIT :: 1000

frame_from_document :: proc(doc: design.Document, frame: ^Frame) {
	node_from_design(frame, design.Node(doc.root), true, false)

	root := &frame.nodes[0]
	root.written_clip = root.clip
	root.clip = true
	if doc.hug_w {
		root.w_mode = .Hug
	}
	if doc.hug_h {
		root.h_mode = .Hug
	}
}

@(private = "file")
round2_f32 :: proc(value: f64) -> f32 {
	return f32(design.round2(value))
}

@(private = "file")
rgba :: proc(color: design.Color) -> Color {
	return {color.r, color.g, color.b, color.a}
}

@(private = "file")
round_quad :: proc(quad: [4]f64) -> [4]f32 {
	return {round2_f32(quad[0]), round2_f32(quad[1]), round2_f32(quad[2]), round2_f32(quad[3])}
}

@(private = "file")
size_of_design :: proc(size: design.Size) -> (px: f32, mode: Size_Mode, percent: f32) {
	switch size.mode {
	case .Hug:
		return 0, .Hug, 0
	case .Fill:
		return 0, .Fill, 0
	case .Percent:
		return 0, .Hug, f32(size.percent) / 100
	case .Fixed:
	}

	return round2_f32(size.px), .Fixed, 0
}

@(private = "file")
length :: proc(css_length: design.Length) -> (f32, bool) {
	if css_length.percent {
		return f32(css_length.value) / 100, true
	}

	return f32(design.round4(css_length.value)), false
}

@(private = "file")
text_decoration_of :: proc(decoration: design.Decoration) -> Text_Decoration {
	text_decoration := Text_Decoration {
		style     = Decoration_Style(decoration.style),
		thickness = f32(decoration.thickness),
	}

	for line in decoration.lines {
		text_decoration.lines += {Decoration(line)}
	}

	if color, ok := decoration.color.?; ok {
		text_decoration.color = rgba(color)
		text_decoration.has_color = true
	}

	return text_decoration
}

@(private = "file")
track :: proc(design_track: design.Track) -> Track {
	size_of_track :: proc(size: design.Track_Size) -> Track_Size {
		switch size.unit {
		case .Px:
			return {.Px, round2_f32(size.value)}
		case .Percent:
			return {.Percent, f32(size.value) / 100}
		case .Fr:
			return {.Fr, f32(size.value)}
		case .Auto, .Min_Content, .Max_Content:
		}

		return {Track_Unit(size.unit), 0}
	}

	min_size := size_of_track(design_track.min)
	max_size := size_of_track(design_track.max)
	return {min = min_size, max = max_size, repeat = Track_Repeat(design_track.repeat)}
}

@(private = "file")
tracks :: proc(frame: ^Frame, design_tracks: []design.Track) -> Track_Range {
	first := len(frame.tracks)
	for design_track in design_tracks {
		append(&frame.tracks, track(design_track))
	}

	return {u32(first), u32(len(design_tracks))}
}

@(private = "file")
place :: proc(grid_place: design.Grid_Place) -> [3]i16 {
	span := grid_place.span
	if span == 1 {
		span = 0
	}

	start := i16(clamp(grid_place.start, -GRID_LINE_LIMIT, GRID_LINE_LIMIT))
	end := i16(clamp(grid_place.end, -GRID_LINE_LIMIT, GRID_LINE_LIMIT))
	clamped_span := i16(clamp(span, -GRID_LINE_LIMIT, GRID_LINE_LIMIT))
	return {start, end, clamped_span}
}

@(private = "file")
paint :: proc(frame: ^Frame, node: ^Node, design_paint: design.Paint) {
	switch fill in design_paint.fill {
	case design.Solid:
		node.fill = rgba(fill.color)
		node.fill_kind = .Solid

	case design.Linear_Gradient:
		if len(fill.stops) == 0 {
			break
		}

		gradient := Gradient {
			angle = round2_f32(fill.angle),
			count = u32(min(len(fill.stops), MAX_STOPS)),
		}

		for i in 0 ..< int(gradient.count) {
			stop := fill.stops[i]
			evenly_spaced_pos: f64 = 0
			if gradient.count != 1 {
				evenly_spaced_pos = f64(i) / f64(gradient.count - 1)
			}

			stop_pos := stop.pos.? or_else evenly_spaced_pos

			gradient.stops[i] = {f32(stop_pos), rgba(stop.color)}
		}

		append(&frame.gradients, gradient)
		node.fill_kind = .Gradient
		node.gradient = u32(len(frame.gradients) - 1)

	case design.Image_Fill:
		if fill.src == "" {
			break
		}

		node.fill_kind = .Image
		node.image = i32(image_intern(fill.src))
		node.fit = Image_Fit(fill.fit)
		node.image_pos = {f32(fill.position[0]), f32(fill.position[1])}
		node.bg_sized = fill.sized
		node.bg_size = {f32(fill.size[0]), f32(fill.size[1])}
		for axis in 0 ..< 2 {
			if fill.size_pct[axis] {
				node.bg_size_pct += {axis}
			}
			if fill.repeat[axis] {
				node.bg_repeat += {axis}
			}
		}
	}

	if stroke, ok := design_paint.stroke.?; ok {
		node.stroke = rgba(stroke.color)

		if colors, multi := stroke.side_colors.?; multi {
			node.stroke_multi = true
			for color, i in colors {
				node.stroke_colors[i] = rgba(color)
			}
		}

		widths := round_quad(stroke.width)
		node.stroke_widths = widths
		node.stroke_width = max(widths[0], widths[1], widths[2], widths[3])

		uneven_widths := widths[0] != widths[1] || widths[1] != widths[2] || widths[2] != widths[3]
		node.stroke_sides = node.stroke_multi || uneven_widths
		node.stroke_align = Stroke_Align(stroke.align)
		if node.stroke_sides {
			node.stroke_align = .Inside
		}

		node.stroke_style = Stroke_Style(stroke.style)
	}

	node.radius = round_quad(design_paint.radius)
	node.under = rgba(design_paint.under)
	node.radius_y = round_quad(design_paint.radius_y)
	node.shadow_first = u32(len(frame.shadows))

	for shadow in design_paint.shadows {
		new_shadow := Shadow {
			round2_f32(shadow.x),
			round2_f32(shadow.y),
			round2_f32(shadow.blur),
			round2_f32(shadow.spread),
			rgba(shadow.color),
			shadow.inset,
		}
		append(&frame.shadows, new_shadow)
	}

	node.shadow_count = u32(len(design_paint.shadows))
}

@(private = "file")
node_from_design :: proc(frame: ^Frame, design_node: design.Node, is_root, in_grid: bool) {
	base := design.base_of(design_node)
	node_idx := len(frame.nodes)

	new_node := Node {
		kind           = .Box,
		opacity        = 1,
		shrink         = 1,
		max_w          = max(f32),
		max_h          = max(f32),
		image          = -1,
		image_pos      = {0.5, 0.5},
		svg            = -1,
		origin         = {0.5, 0.5},
		origin_percent = {0, 1},
		xform          = XFORM_IDENTITY,
	}
	append(&frame.nodes, new_node)

	node := &frame.nodes[node_idx]
	node.id = str_put(frame, base.id)
	node.name = str_put(frame, base.name)
	node.w, node.w_mode, node.percent_w = size_of_design(base.w)
	node.h, node.h_mode, node.percent_h = size_of_design(base.h)

	if is_root {
		node.anchors = {.Left, .Top}
	} else if base.absolute {
		node.absolute = true
		if x, ok := base.x.?; ok {
			node.x = round2_f32(x)
			node.anchors += {.Left}
		}
		if y, ok := base.y.?; ok {
			node.y = round2_f32(y)
			node.anchors += {.Top}
		}
		if right, ok := base.right.?; ok {
			node.right = round2_f32(right)
			node.anchors += {.Right}
		}
		if bottom, ok := base.bottom.?; ok {
			node.bottom = round2_f32(bottom)
			node.anchors += {.Bottom}
		}
	}

	if min_w, ok := base.min_w.?; ok {
		node.min_w = round2_f32(min_w)
		node.min_w_set = true
	}
	if max_w, ok := base.max_w.?; ok {
		node.max_w = round2_f32(max_w)
	}
	node.percent_min_w = f32(base.min_w_pct)
	node.percent_max_w = f32(base.max_w_pct)
	if min_h, ok := base.min_h.?; ok {
		node.min_h = round2_f32(min_h)
	}
	if max_h, ok := base.max_h.?; ok {
		node.max_h = round2_f32(max_h)
	}

	node.grow = round2_f32(base.grow)
	if basis, ok := base.basis.?; ok {
		node.basis = round2_f32(basis.px)
		node.basis_content = basis.mode == .Hug
	}
	if shrink, ok := base.shrink.?; ok {
		node.shrink = f32(shrink)
	}
	if align_self, ok := base.align_self.?; ok {
		node.align_self = Align_Self(int(align_self) + 1)
	}
	if justify_self, ok := base.justify_self.?; ok {
		node.justify_self = Align_Self(int(justify_self) + 1)
	}
	if opacity, ok := base.opacity.?; ok {
		node.opacity = f32(opacity)
	}

	node.margin = round_quad(base.margin.px)
	for is_auto, side in base.margin.auto {
		if is_auto {
			node.margin_auto += {side}
		}
	}

	if z, ok := base.z.?; ok {
		node.z = i32(z)
		node.z_set = true
	}
	node.isolate = base.isolate

	node.transform_first = u32(len(frame.transforms))
	for design_transform in base.transforms {
		transform_fn := Transform_Fn {
			kind = Transform_Kind(design_transform.kind),
		}

		offsets := [2]design.Length{design_transform.x, design_transform.y}
		for css_length, axis in offsets {
			is_percent: bool
			transform_fn.values[axis], is_percent = length(css_length)
			if is_percent {
				transform_fn.percent += {axis}
			}
		}

		append(&frame.transforms, transform_fn)
	}

	node.transform_count = u32(len(base.transforms))

	if origin, ok := base.origin.?; ok {
		node.origin_percent = {}
		for css_length, axis in origin {
			is_percent: bool
			node.origin[axis], is_percent = length(css_length)
			if is_percent {
				node.origin_percent += {axis}
			}
		}
	}

	column_place := place(base.grid_column)
	row_place := place(base.grid_row)
	if in_grid || column_place != {} || row_place != {} {
		grid_info := grid_add(frame, node)
		grid_info.grid_column = column_place
		grid_info.grid_row = row_place
	}

	children: []design.Node
	switch variant in design_node {
	case ^design.Box:
		node.layout = Layout_Mode(variant.layout)
		node.gap = round2_f32(variant.gap)
		node.padding = round_quad(variant.padding)
		node.align = Align(variant.align)
		node.justify = Justify(variant.justify)
		node.wrap = variant.wrap
		node.clip = variant.clip
		if node.layout == .Grid {
			grid_info := grid_add(frame, node)
			grid_info.columns = tracks(frame, variant.grid.columns[:])
			grid_info.rows = tracks(frame, variant.grid.rows[:])
			grid_info.auto_row = track(variant.grid.auto_rows)
			grid_info.row_gap = node.gap
			if row_gap, ok := variant.grid.row_gap.?; ok {
				grid_info.row_gap = round2_f32(row_gap)
			}
		}

		node.justify_items = Align(variant.grid.justify_items)
		if align_content, ok := variant.grid.align_content.?; ok {
			node.align_content = Justify(align_content)
			node.align_content_set = true
		}

		paint(frame, node, variant.paint)
		children = variant.children[:]

	case ^design.Instance:
		// Expansion replaces instances; one left over draws as an empty box.
		children = variant.children[:]

	case ^design.Rect:
		node.kind = .Rect
		paint(frame, node, variant.paint)

	case ^design.Image:
		node.kind = .Image
		paint(frame, node, variant.paint)
		if variant.src != "" {
			node.image = i32(image_intern(variant.src))
		}

		node.fit = Image_Fit(variant.fit)
		node.image_pos = {f32(variant.position[0]), f32(variant.position[1])}

	case ^design.SVG:
		node.kind = .Svg
		if variant.markup != "" {
			node.svg = i32(svg_intern(variant.markup, rgba(variant.color)))
		}

	case ^design.Text:
		node.kind = .Text
		text_from_design(frame, node, variant)
	}

	children_in_grid := frame.nodes[node_idx].layout == .Grid
	for child in children {
		node_from_design(frame, child, false, children_in_grid)
	}

	frame.nodes[node_idx].end = u32(len(frame.nodes))
}

@(private = "file")
shown_text :: proc(text: string, transform: design.Text_Transform) -> string {
	context.allocator = context.temp_allocator
	return design.apply_transform(text, transform)
}

@(private = "file")
text_from_design :: proc(frame: ^Frame, node: ^Node, text: ^design.Text) {
	typography := text.typography

	family := "Inter"
	if typography.font_family != "" {
		family = typography.font_family
	}

	weight: i32 = 400
	if typography.font_weight != 0 {
		weight = i32(typography.font_weight)
	}

	text_info := text_add(frame, node)
	text_info.font = u16(font_intern(family, weight, typography.italic))
	text_info.family = str_put(frame, family)
	node.fill = rgba(typography.color)
	node.fill_kind = .Solid

	if font_size := round2_f32(typography.font_size); font_size != 0 {
		text_info.font_size = font_size
	}

	text_info.line_height = f32(design.round4(typography.line_height))
	text_info.letter_spacing = round2_f32(typography.letter_spacing)
	node.text_align = Text_Align(typography.text_align)
	text_info.decoration = text_decoration_of(typography.decoration)
	text_info.features = feature_intern(string(typography.font_features))
	node.max_lines = u16(clamp(text.max_lines, 0, 65535))
	node.nowrap = text.no_wrap

	if len(text.spans) == 0 {
		shown := shown_text(text.text, text.transform)
		text_info.text = str_put(frame, shown)
		if shown != text.text {
			text_info.source = str_put(frame, text.text)
		}

		return
	}

	// Span texts go into the pool back to back, so the node's text is their concatenation and
	// the plain-text paths (measuring, breaking) work unchanged.
	text_info.span_first = u32(len(frame.spans))
	text_info.span_count = u32(len(text.spans))
	text_start := len(frame.strings)
	transformed := false

	for design_span in text.spans {
		span_start := u32(len(frame.strings) - text_start)
		shown := shown_text(design_span.text, text.transform)
		transformed ||= shown != design_span.text
		str_put(frame, shown)

		span_family := design_span.font_family.? or_else family
		own_weight := design_span.font_weight.? or_else int(weight)
		span_weight := i32(own_weight)
		span_italic := design_span.italic.? or_else typography.italic
		span_font := u16(font_intern(span_family, span_weight, span_italic))

		span := Span {
			start    = span_start,
			end      = span_start + u32(len(shown)),
			font     = span_font,
			color    = node.fill,
			features = text_info.features,
		}

		if color, ok := design_span.color.?; ok {
			span.color = rgba(color)
		}

		// CSS decorations propagate to descendants and cannot be removed by them.
		span.decoration = text_info.decoration
		span_decoration, has_decoration := design_span.decoration.?
		if has_decoration && span_decoration.lines != {} {
			span.decoration = text_decoration_of(span_decoration)
		}
		span.decoration.lines += text_info.decoration.lines

		if features, ok := design_span.font_features.?; ok {
			span.features = feature_intern(string(features))
		}

		append(&frame.spans, span)
	}

	text_info.text = {u32(text_start), u32(len(frame.strings) - text_start)}

	if transformed {
		source_start := len(frame.strings)
		for design_span in text.spans {
			str_put(frame, design_span.text)
		}
		text_info.source = {u32(source_start), u32(len(frame.strings) - source_start)}
	}
}
