package renderer

import "app:design"
import "core:strings"

// The renderer draws a frame from its design document, expanded: this flattens the tree into
// the frame's pre-order nodes and pools. Values round as the stored HTML does, to hundredths.

GRID_LINE_LIMIT :: 1000

frame_from_document :: proc(doc: design.Document, frame: ^Frame) {
	node_from_design(frame, design.Node(doc.root), true, false)

	root := &frame.nodes[0]
	root.written_clip = root.clip
	root.clip = true
	if doc.hug_w do root.w_mode = .Hug
	if doc.hug_h do root.h_mode = .Hug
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
percents_from_design :: proc(frame: ^Frame, node: ^Node, base: ^design.Base) {
	percents := base.percents

	fractions :: proc(sides: design.Sides) -> [4]f32 {
		return {f32(sides[0]), f32(sides[1]), f32(sides[2]), f32(sides[3])} / 100
	}

	kept := Percents {
		node       = u32(len(frame.nodes) - 1),
		inset      = fractions(percents.inset),
		padding    = fractions(percents.padding),
		margin     = fractions(percents.margin),
		inset_px   = {node.y, node.right, node.bottom, node.x},
		padding_px = node.padding,
		margin_px  = node.margin,
		min_h      = f32(percents.min_h / 100),
		max_h      = f32(percents.max_h / 100),
		basis      = f32(percents.basis / 100),
		w_px       = node.w,
		h_px       = node.h,
		basis_px   = node.basis,
		min_w_px   = node.min_w,
		max_w_px   = node.max_w,
		min_h_px   = node.min_h,
		max_h_px   = node.max_h,
		inner      = percents.inner,
		gap        = {f32(percents.gap[0]), f32(percents.gap[1])} / 100,
		gap_px     = {node.row_gap, node.gap},
	}
	for size, axis in ([2]design.Size{base.w, base.h}) {
		kept.size_lo[axis] = round2_f32(size.lo)
		kept.size_hi[axis] = max(f32)
		if size.hi > 0 do kept.size_hi[axis] = round2_f32(size.hi)
	}
	if node.layout == .Column do kept.gap_px = kept.gap_px.yx
	if node.layout == .Grid do kept.gap_px[0] = grid_of(frame, node).row_gap
	append(&frame.percents, kept)
	node.percents = u32(len(frame.percents))
}

round_quad :: proc(quad: [4]f64) -> [4]f32 {
	return {round2_f32(quad[0]), round2_f32(quad[1]), round2_f32(quad[2]), round2_f32(quad[3])}
}

@(private = "file")
size_of_design :: proc(size: design.Size) -> (px: f32, mode: Size_Mode, percent: f32) {
	switch size.mode {
	case .Hug:
		return 0, .Hug, 0
	case .Fill:
		return round2_f32(size.px), .Fill, 0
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

#assert(len(design.Transform_Kind) == len(Transform_Kind))

// A transform- or perspective-origin as Node holds it.
origin_of :: proc(origin: design.Origin) -> (values: [2]f32, percent: bit_set[0 ..< 2;u8]) {
	for css_length, axis in origin {
		is_percent: bool
		values[axis], is_percent = length(css_length)
		if is_percent do percent += {axis}
	}
	return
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

	if offset, ok := decoration.underline_offset.?; ok {
		text_decoration.has_offset = true
		text_decoration.underline_offset = round2_f32(offset)
	}

	skip_ink := decoration.skip_ink.? or_else true
	text_decoration.no_skip = !skip_ink

	return text_decoration
}

@(private = "file")
track :: proc(design_track: design.Track) -> Track {
	size_of_track :: proc(size: design.Track_Size) -> Track_Size {
		switch size.unit {
		case .Px:
			return {unit = .Px, value = round2_f32(size.value)}
		case .Percent:
			return {.Percent, f32(size.value) / 100, round2_f32(size.offset)}
		case .Fr:
			return {unit = .Fr, value = f32(size.value)}
		case .Fit_Content:
			return {unit = .Fit_Content, value = round2_f32(size.value)}
		case .Auto, .Min_Content, .Max_Content:
		}

		return {unit = Track_Unit(size.unit)}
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
	if span == 1 do span = 0

	start := i16(clamp(grid_place.start, -GRID_LINE_LIMIT, GRID_LINE_LIMIT))
	end := i16(clamp(grid_place.end, -GRID_LINE_LIMIT, GRID_LINE_LIMIT))
	clamped_span := i16(clamp(span, -GRID_LINE_LIMIT, GRID_LINE_LIMIT))
	return {start, end, clamped_span}
}

@(private = "file")
fill_layer :: proc(fill: design.Fill) -> (layer: Fill_Layer) {
	layer.image = -1
	layer.image_pos = {0.5, 0.5}

	switch fill in fill {
	case design.Solid:
		layer.kind = .Solid
		layer.color = rgba(fill.color)

	case design.Gradient:
		if len(fill.stops) == 0 do break

		layer.kind = .Gradient
		layer.gradient = gradient_of(fill)

	case design.Image_Fill:
		if fill.src == "" do break

		layer.kind = .Image
		layer.image = image_ref(fill.src)
		layer.fit = Image_Fit(fill.fit)
		layer.image_pos = {f32(fill.position[0]), f32(fill.position[1])}
		layer.image_px = {f32(fill.offset[0]), f32(fill.offset[1])}
		layer.bg_sized = fill.sized
		layer.bg_size = {f32(fill.size[0]), f32(fill.size[1])}
		for axis in 0 ..< 2 {
			if fill.size_pct[axis] {
				layer.bg_size_pct += {axis}
			}
			if fill.repeat[axis] {
				layer.bg_repeat += {axis}
			}
		}
	}

	return layer
}

@(private = "file")
gradient_of :: proc(fill: design.Gradient) -> Gradient {
	gradient := Gradient {
		kind      = Gradient_Kind(fill.kind),
		repeating = fill.repeating,
		space     = u8(fill.space),
		circle    = fill.circle,
		extent    = u8(fill.extent),
		corner    = fill.corner,
		angle     = round2_f32(fill.angle),
		count     = u32(min(len(fill.stops), MAX_STOPS)),
	}

	for axis in 0 ..< 2 {
		gradient.radius[axis] = length_px_or_fraction(fill.radius[axis])
		if fill.radius[axis].percent do gradient.radius_pct += {axis}
		gradient.at[axis] = length_px_or_fraction(fill.at[axis])
		if fill.at[axis].percent do gradient.at_pct += {axis}
		gradient.tile_pos[axis] = length_px_or_fraction(fill.tile.position[axis])
		if fill.tile.position[axis].percent do gradient.tile_pct += {axis}
		gradient.tile_px[axis] = round2_f32(fill.tile.offset[axis])
	}

	for i in 0 ..< int(gradient.count) {
		stop := fill.stops[i]
		position, set := stop.pos.?
		gradient.stops[i] = {f32(position), rgba(stop.color), set, stop.px, stop.hint}
	}

	return gradient
}

@(private = "file")
length_px_or_fraction :: proc(css_length: design.Length) -> f32 {
	value, _ := length(css_length)
	return value
}

@(private = "file")
gradient_tile :: proc(layer: ^Fill_Layer, fill: design.Fill) {
	gradient, is_gradient := fill.(design.Gradient)
	if !is_gradient do return

	layer.bg_sized = gradient.tile.sized
	layer.bg_size = {f32(gradient.tile.size[0]), f32(gradient.tile.size[1])}
	for axis in 0 ..< 2 {
		if gradient.tile.size_pct[axis] do layer.bg_size_pct += {axis}
		if gradient.tile.repeat[axis] do layer.bg_repeat += {axis}
	}
}

@(private = "file")
fill_origin :: proc(origin: design.Background_Origin) -> Bg_Clip {
	switch origin {
	case .Padding_Box:
	case .Border_Box:
		return .Border
	case .Content_Box:
		return .Content
	}

	return .Padding
}

@(private = "file")
paint :: proc(frame: ^Frame, node: ^Node, design_paint: design.Paint) {
	top := fill_layer(design_paint.fill)
	gradient_tile(&top, design_paint.fill)
	node.fill_kind = top.kind
	switch top.kind {
	case .None:
	case .Solid:
		node.fill = top.color
	case .Gradient:
		append(&frame.fills, top)
		node.gradient = u32(len(frame.fills) - 1)
	case .Image:
		node.image = top.image
		node.fit = top.fit
		node.image_pos = top.image_pos
		node.image_px = top.image_px
		node.bg_sized = top.bg_sized
		node.bg_size = top.bg_size
		node.bg_size_pct = top.bg_size_pct
		node.bg_repeat = top.bg_repeat
	}

	node.bg_clip = Bg_Clip(design_paint.bg_clip)
	node.fill_clip = Bg_Clip(design_paint.fill_clips[0])
	node.fill_origin = fill_origin(design_paint.fill_origins[0])
	node.fills_clipped = node.bg_clip != .Border || node.fill_clip != .Border
	node.layer_first = u32(len(frame.fills))
	for fill, i in design_paint.layers {
		layer := fill_layer(fill)
		if layer.kind == .None do continue

		if i + 1 < design.MAX_FILLS {
			layer.clip = Bg_Clip(design_paint.fill_clips[i + 1])
			layer.origin = fill_origin(design_paint.fill_origins[i + 1])
		}
		if layer.clip != .Border do node.fills_clipped = true

		gradient_tile(&layer, fill)
		append(&frame.fills, layer)
		node.layer_count += 1
	}

	if stroke, ok := design_paint.stroke.?; ok {
		node.stroke = rgba(stroke.color)

		node.stroke_multi = stroke.side_colors != nil || stroke.side_styles != nil
		for i in 0 ..< 4 {
			node.stroke_colors[i] = rgba(design.stroke_side_color(stroke, i))
			node.stroke_styles[i] = Stroke_Style(stroke.style)
		}
		if styles, ok := stroke.side_styles.?; ok {
			for side_style, i in styles {
				node.stroke_styles[i] = Stroke_Style(side_style)
			}
		}

		widths := round_quad(stroke.width)
		stroke_shade(node, widths)
		node.stroke_widths = widths
		node.stroke_width = max(widths[0], widths[1], widths[2], widths[3])

		uneven_widths := widths[0] != widths[1] || widths[1] != widths[2] || widths[2] != widths[3]
		node.stroke_sides = node.stroke_multi || uneven_widths
		node.stroke_align = Stroke_Align(stroke.align)
		if node.stroke_sides do node.stroke_align = .Inside

		node.stroke_style = Stroke_Style(stroke.style)
	}

	outline, has_outline := design_paint.outline.?
	if stroke, ok := design_paint.stroke.?; ok && stroke.align != .Inside && !has_outline {
		// Drawn as any outline is, whose corners are square around a square box.
		has_outline = true
		outline = {
			color = stroke.color,
			width = stroke.width[0],
			style = stroke.style,
		}
		if stroke.align == .Center do outline.offset = -outline.width / 2
		node.stroke_width = 0
		node.stroke_widths = {}
		node.stroke_sides = false
		node.stroke_multi = false
	}
	if has_outline {
		node.outline = rgba(outline.color)
		node.outline_width = round2_f32(outline.width)
		node.outline_offset = round2_f32(outline.offset)
		node.outline_style = Stroke_Style(outline.style)
	}

	node.radius = round_quad(design_paint.radius)
	node.under = rgba(design_paint.under)
	node.radius_y = round_quad(design_paint.radius_y)
	alike := node.radius == node.radius[0] && node.radius_y == {}
	has_percents := design_paint.radius_pct != {} || design_paint.radius_pct_y != {}
	if has_percents || !alike {
		corners := Corners {
			node      = u32(len(frame.nodes) - 1),
			radius    = node.radius,
			radius_y  = node.radius_y,
			percent   = round_quad(design_paint.radius_pct),
			percent_y = round_quad(design_paint.radius_pct_y),
		}
		append(&frame.corners, corners)
	}
	node.shadow_first = u32(len(frame.shadows))

	for shadow in design_paint.shadows {
		new_shadow := Shadow {
			x      = round2_f32(shadow.x),
			y      = round2_f32(shadow.y),
			blur   = round2_f32(shadow.blur),
			spread = round2_f32(shadow.spread),
			color  = rgba(shadow.color),
			inset  = shadow.inset,
		}
		append(&frame.shadows, new_shadow)
	}

	node.shadow_count = u32(len(design_paint.shadows))
}

// hide_own_paint keeps a visibility: hidden node's place but draws none of its own paint; its
// children still draw unless they are hidden too.
@(private = "file")
hide_own_paint :: proc(node: ^Node, has_children: bool) {
	if !has_children {
		node.opacity = 0
		return
	}

	node.fill_kind = .None
	node.layer_count = 0
	node.shadow_count = 0
	node.stroke = {}
	node.stroke_colors = {}
	node.outline_width = 0
}

@(private = "file")
effect_from_design :: proc(frame: ^Frame, node: ^Node, effects: design.Effects, text_clip: bool) {
	if !design.effects_any(effects) && !text_clip do return

	effect := Effect {
		mask      = -1,
		text_clip = text_clip,
		blend     = BLEND_CODES[effects.blend],
	}
	for filter, i in effects.filter[:min(len(effects.filter), design.MAX_FILTERS)] {
		effect.filters[i] = filter_of(filter)
		effect.filter_count += 1
	}
	for filter, i in effects.backdrop[:min(len(effects.backdrop), design.MAX_FILTERS)] {
		effect.backdrop[i] = filter_of(filter)
		effect.backdrop_count += 1
	}

	if clip, ok := effects.clip.?; ok {
		effect.has_clip = true
		effect.clip = clip.kind
		effect.evenodd = clip.evenodd
		effect.extent = clip.extent
		for side in 0 ..< 4 do effect.inset[side] = len_of(clip.inset[side])
		effect.round = round_quad(clip.round)
		effect.radius = {len_of(clip.radius[0]), len_of(clip.radius[1])}
		effect.at = {len_of(clip.at[0]), len_of(clip.at[1])}
		effect.point_first = u32(len(frame.clip_points))
		effect.point_count = u32(min(len(clip.points), design.MAX_CLIP_POINTS))
		for point in clip.points[:effect.point_count] {
			append(&frame.clip_points, [2]Len{len_of(point[0]), len_of(point[1])})
		}
	}

	if effects.mask != nil {
		layer := fill_layer(effects.mask)
		if layer.kind != .None {
			gradient_tile(&layer, effects.mask)
			append(&frame.fills, layer)
			effect.mask = i32(len(frame.fills) - 1)
		}
	}

	append(&frame.effects, effect)
	node.effect_index = u32(len(frame.effects))
}

@(private = "file")
NEW_NODE :: Node {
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

@(private = "file")
marker_from_design :: proc(frame: ^Frame, item_id: string, marker: ^design.Marker) {
	node_idx := len(frame.nodes)
	append(&frame.nodes, NEW_NODE)

	node := &frame.nodes[node_idx]
	node.id = str_put(frame, strings.concatenate({item_id, "~marker"}, context.temp_allocator))
	node.end = u32(node_idx + 1)
	node.absolute = true
	node.w_mode = .Hug
	node.h_mode = .Hug

	text := design.Text {
		typography = marker.typography,
		no_wrap    = true,
	}
	symbol := design.marker_symbol(marker.kind)
	if !symbol {
		context.allocator = context.temp_allocator
		text.text = design.marker_text(marker^)
	}
	text_from_design(frame, node, &text)

	node.kind = .Rect if symbol else .Text
	node.marker = .Text
	#partial switch marker.kind {
	case .Disc:
		node.marker = .Disc
	case .Square:
		node.marker = .Square
	case .Circle:
		node.marker = .Circle
		node.fill_kind = .None
		node.stroke = node.fill
		node.stroke_width = 1
		node.stroke_widths = 1
		node.stroke_align = .Inside
	}
}

// table_from_design sets a table part's node: a table's spacing and layout, a cell's spans and
// vertical alignment.
// table_columns stores a table's columns as tracks, one per column the spans cover: a px track
// for a column with a width, else an auto one.
@(private = "file")
table_columns :: proc(frame: ^Frame, cols: []design.Col) -> Track_Range {
	first := len(frame.tracks)
	for col in cols {
		size := Track_Size {
			unit = .Auto,
		}
		if col.width > 0 do size = {
			unit  = .Px,
			value = round2_f32(col.width),
		}
		if col.percent > 0 do size = {
			unit  = .Percent,
			value = f32(col.percent) / 100,
		}
		for _ in 0 ..< col.span do append(&frame.tracks, Track{min = size, max = size})
	}

	return {u32(first), u32(len(frame.tracks) - first)}
}

@(private = "file")
table_from_design :: proc(frame: ^Frame, node: ^Node, box: ^design.Box) {
	node.table = Table_Part(box.table)
	switch box.table {
	case .None, .Row, .Caption:
	case .Table:
		spacing := box.spacing
		if box.collapse do spacing = {}
		node.gap = round2_f32(spacing[0])
		node.collapse = box.collapse
		node.fixed_layout = box.fixed_layout
		info := grid_add(frame, node)
		info.row_gap = round2_f32(spacing[1])
		info.columns = table_columns(frame, box.cols[:])
	case .Cell:
		info := grid_add(frame, node)
		info.cell[2] = u16(box.cell.col_span)
		info.cell[3] = u16(box.cell.row_span)
		node.valign = Valign(box.cell.valign)
	}
}

// text_trim_down passes a block's text-box-trim to its first and last children, whose lines are its
// own first and last, unless a padding or border comes between.
@(private = "file")
text_trim_down :: proc(frame: ^Frame, node_idx: int) {
	node := frame.nodes[node_idx]
	if node.text_trim == {} do return

	first := -1
	last := -1
	for child_idx := node_idx + 1; child_idx < int(node.end); {
		child := frame.nodes[child_idx]
		if !child.absolute {
			if first < 0 do first = child_idx
			last = child_idx
		}
		child_idx = int(child.end)
	}

	for child_idx, side in ([2]int{first, last}) {
		if child_idx < 0 || node.text_trim[side] == .None do continue

		child := &frame.nodes[child_idx]
		holder := child.flow || child.flow_text
		if child.kind != .Text && !holder do continue

		edge := side * 2
		if child.padding[edge] + stroke_inset(child)[edge] > 0 do continue

		if child.text_trim[side] == .None do child.text_trim[side] = node.text_trim[side]
		if holder do text_trim_down(frame, child_idx)
	}
}

@(private = "file")
node_from_design :: proc(frame: ^Frame, design_node: design.Node, is_root, in_grid: bool) {
	base := design.base_of(design_node)
	node_idx := len(frame.nodes)

	append(&frame.nodes, NEW_NODE)

	node := &frame.nodes[node_idx]
	node.id = str_put(frame, base.id)
	node.name = str_put(frame, base.name)
	node.part = base.part
	node.w, node.w_mode, node.percent_w = size_of_design(base.w)
	node.h, node.h_mode, node.percent_h = size_of_design(base.h)
	node.offset_w = round2_f32(base.w.offset)
	node.offset_h = round2_f32(base.h.offset)

	if is_root {
		node.anchors = {.Left, .Top}
	} else if base.positioning != .Static {
		node.absolute = design.out_of_flow(base.positioning)
		node.positioned = base.positioning != .Absolute
		node.sticky = base.positioning == .Sticky
		node.fixed = base.positioning == .Fixed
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
	node.offset_min_w = round2_f32(base.min_w_offset)
	node.offset_max_w = round2_f32(base.max_w_offset)
	if min_h, ok := base.min_h.?; ok {
		node.min_h = round2_f32(min_h)
		node.min_h_set = true
	}
	if max_h, ok := base.max_h.?; ok {
		node.max_h = round2_f32(max_h)
	}

	for content, i in base.content_limits do node.content_limits[i] = Content_Size(content)

	node.grow = round2_f32(base.grow)
	node.aspect = f32(base.aspect)
	node.aspect_inner = base.aspect_inner
	node.min_content_w = base.min_content_w
	node.max_content_w = base.max_content_w
	node.text_trim = base.text_trim
	node.safe_self = base.safe_align_self
	node.safe_justify_self = base.safe_justify_self
	if basis, ok := base.basis.?; ok {
		node.basis = round2_f32(basis.px)
		node.basis_content = basis.mode == .Hug
		node.basis_min = base.basis_min
		node.basis_set = true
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

	node.valign_shift = round2_f32(base.valign.shift)
	if align, ok := base.valign.align.?; ok {
		node.inline_align = Inline_Align(int(align) + 1)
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
		if design_transform.kind == .Rotate_3D {
			transform_fn.values[2] = f32(design_transform.z)
			transform_fn.values[3] = f32(design_transform.angle)
		}

		append(&frame.transforms, transform_fn)
	}

	node.transform_count = u32(len(base.transforms))

	if origin, ok := base.origin.?; ok {
		node.origin, node.origin_percent = origin_of(origin)
	}

	node.perspective = f32(base.perspective)
	node.perspective_origin = {0.5, 0.5}
	node.perspective_percent = {0, 1}
	if origin, ok := base.perspective_origin.?; ok {
		node.perspective_origin, node.perspective_percent = origin_of(origin)
	}
	node.backface_hidden = base.backface_hidden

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
		node.reversed = variant.reversed
		node.safe_main = variant.safe_justify
		node.safe_lines = variant.safe_content
		node.safe_items = variant.safe_align
		node.safe_justify_items = variant.grid.safe_items
		node.wrap_back = variant.wrap_back
		node.clip = variant.clip
		if variant.clip_x do node.clip_axis = .X
		if variant.clip_y do node.clip_axis = .Y
		node.scroller = variant.clip && !variant.clip_only
		node.inline_block = variant.inline_block
		node.flow = variant.flow
		node.flow_text = variant.flow_text
		node.row_gap = node.gap
		if row_gap, ok := variant.grid.row_gap.?; ok do node.row_gap = round2_f32(row_gap)
		table_from_design(frame, node, variant)
		if node.layout == .Grid {
			grid_info := grid_add(frame, node)
			grid_info.columns = tracks(frame, variant.grid.columns[:])
			grid_info.rows = tracks(frame, variant.grid.rows[:])
			grid_info.auto_rows = tracks(frame, variant.grid.auto_rows[:])
			grid_info.auto_columns = tracks(frame, variant.grid.auto_columns[:])
			grid_info.sub_columns = variant.grid.sub_columns
			grid_info.sub_rows = variant.grid.sub_rows
			grid_info.flow_column = variant.grid.flow_column
			grid_info.dense = variant.grid.dense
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
		children = design.control_children(variant)

	case ^design.Instance:
		// Expansion replaces instances; one left over draws as an empty box.
		children = variant.children[:]

	case ^design.Rect:
		node.kind = .Rect
		paint(frame, node, variant.paint)

	case ^design.Image:
		node.kind = .Image
		node.natural = {f32(variant.natural.w), f32(variant.natural.h)}
		node.padding = round_quad(variant.padding)
		paint(frame, node, variant.paint)
		if variant.src != "" {
			node.image = image_ref(variant.src)
		}
		if variant.video != "" {
			node.video = str_put(frame, variant.video)
			frame.has_video = true
		}

		node.fit = Image_Fit(variant.fit)
		node.image_pos = {f32(variant.position[0]), f32(variant.position[1])}
		node.image_px = {f32(variant.offset[0]), f32(variant.offset[1])}

	case ^design.SVG:
		node.kind = .Svg
		node.natural = {f32(variant.natural.w), f32(variant.natural.h)}
		node.padding = round_quad(variant.padding)
		paint(frame, node, variant.paint)
		if variant.markup != "" {
			node.svg = svg_ref(variant.markup, rgba(variant.color))
		}

	case ^design.Text:
		node.kind = .Text
		text_from_design(frame, node, variant)
		children = variant.children[:]
	}

	text_clip: bool
	#partial switch variant in design_node {
	case ^design.Box:
		text_clip = variant.text_clip
	}
	effect_from_design(frame, node, base.effects, text_clip)
	if base.invisible do hide_own_paint(node, len(children) > 0)

	// A border box is never smaller than its borders and padding.
	inset := stroke_inset(node)
	node.min_w = max(node.min_w, node.padding[1] + node.padding[3], inset[1] + inset[3])
	node.min_h = max(node.min_h, node.padding[0] + node.padding[2], inset[0] + inset[2])

	limited := base.w.lo > 0 || base.w.hi > 0 || base.h.lo > 0 || base.h.hi > 0
	if base.percents != {} || limited do percents_from_design(frame, node, base)

	if base.marker != nil {
		marker_from_design(frame, base.id, base.marker)
		if base.invisible do frame.nodes[len(frame.nodes) - 1].opacity = 0
	}

	children_in_grid := frame.nodes[node_idx].layout == .Grid
	// A box with a transform, perspective or filter is the containing block of the fixed nodes
	// inside it, as in CSS.
	filtered := len(base.effects.filter) > 0 || len(base.effects.backdrop) > 0
	transformed := len(base.transforms) > 0 || base.perspective > 0
	frame.nodes[node_idx].holds_fixed = transformed || filtered
	for child in children {
		node_from_design(frame, child, false, children_in_grid)
	}

	if text, is_text := design_node.(^design.Text); is_text && len(text.spans) > 0 {
		inline_boxes_from_design(frame, node_idx, text)
	}

	frame.nodes[node_idx].end = u32(len(frame.nodes))
	if box, is_box := design_node.(^design.Box); is_box {
		if box.control != nil || box.flow || box.flow_text do text_trim_down(frame, node_idx)
	}
	if frame.nodes[node_idx].table == .Table && frame.nodes[node_idx].collapse {
		table_collapse(frame, node_idx)
	}
}

// inline_boxes_from_design adds the nodes of a text's inline boxes, after its atomic inlines.
@(private = "file")
inline_boxes_from_design :: proc(frame: ^Frame, text_idx: int, text: ^design.Text) {
	if len(text.boxes) == 0 do return

	text_info := text_of(frame, &frame.nodes[text_idx])
	text_info.box_first = u32(len(frame.nodes) - text_idx)
	text_info.box_count = u16(len(text.boxes))
	for span_box in text.boxes {
		node_idx := len(frame.nodes)
		append(&frame.nodes, NEW_NODE)

		node := &frame.nodes[node_idx]
		node.end = u32(node_idx + 1)
		node.part = true
		node.cut = true
		node.absolute = true
		node.w_mode = .Fixed
		node.h_mode = .Fixed
		node.inline_box = u16(span_box.parent + 1)
		node.padding = round_quad(span_box.padding)
		node.margin = {
			1 = round2_f32(span_box.margin_right),
			3 = round2_f32(span_box.margin_left),
		}

		format := span_from_design(text.typography, span_box.format)
		node.box_font = format.font
		node.box_size = format.size
		node.inline_align = format.align
		node.valign_shift = format.shift

		paint(frame, node, span_box.paint)
		effect_from_design(frame, node, {}, span_box.text_clip)
	}
}

@(private = "file")
shown_text :: proc(text: string, transform: design.Text_Transform) -> string {
	context.allocator = context.temp_allocator
	return design.apply_transform(text, transform)
}

// span_from_design is how a run of a text styled as typography draws, without its range.
span_from_design :: proc(typography: design.Typography, design_span: design.Span) -> Span {
	family := "Inter"
	if typography.font_family != "" do family = typography.font_family

	weight := 400
	if typography.font_weight != 0 do weight = typography.font_weight

	span_family := design_span.font_family.? or_else family
	span_weight := design_span.font_weight.? or_else weight
	span_axis := design_span.weight_axis.? or_else typography.weight_axis
	if span_axis > 0 do span_weight = span_axis
	span_italic := design_span.italic.? or_else typography.italic
	span_size := design_span.font_size.? or_else typography.font_size
	span_color := design_span.color.? or_else typography.color
	features := design_span.font_features.? or_else typography.font_features

	span := Span {
		font     = font_ref(span_family, i32(span_weight), span_italic),
		color    = rgba(span_color),
		features = feature_ref(string(features)),
		size     = round2_f32(span_size),
		letter   = round2_f32(design_span.letter_spacing.? or_else typography.letter_spacing),
		word     = round2_f32(design_span.word_spacing.? or_else typography.word_spacing),
		shift    = round2_f32(design_span.shift.? or_else 0),
		box      = u16(design_span.box),
	}
	stroke := design_span.stroke.? or_else typography.stroke
	stroke_color := stroke.color.? or_else span_color
	span.stroke_width = round2_f32(stroke.width)
	span.stroke = rgba(stroke_color)
	if line_height, ok := design_span.line_height.?; ok {
		span.line_height = f32(line_height.value)
		span.line_height_px = line_height.px
		span.line_height_own = true
	}
	if span.size <= 0 do span.size = round2_f32(typography.font_size)
	if span.size <= 0 do span.size = 16
	if align, ok := design_span.align.?; ok {
		span.align = Inline_Align(int(align) + 1)
	}

	// CSS decorations propagate to descendants and cannot be removed by them.
	text_lines := text_decoration_of(typography.decoration)
	span.decoration = text_lines
	span_decoration, has_decoration := design_span.decoration.?
	if has_decoration && span_decoration.lines != {} {
		span.decoration = text_decoration_of(span_decoration)
	}
	span.decoration.lines += text_lines.lines

	return span
}

// text_shadows adds the shadows of a text, or of one of its spans, 1 + its index.
@(private = "file")
text_shadows :: proc(
	frame: ^Frame,
	text_info: ^Text_Info,
	shadows: design.Text_Shadows,
	span: int,
) {
	shadows := shadows
	for shadow in shadows.shadows[:shadows.count] {
		text_shadow := Shadow {
			x     = round2_f32(shadow.x),
			y     = round2_f32(shadow.y),
			blur  = round2_f32(shadow.blur),
			color = rgba(shadow.color),
			span  = u16(span),
		}
		append(&frame.shadows, text_shadow)
		text_info.shadow_count += 1
	}
}

@(private = "file")
text_from_design :: proc(frame: ^Frame, node: ^Node, text: ^design.Text) {
	typography := text.typography

	family := "Inter"
	if typography.font_family != "" do family = typography.font_family

	weight: i32 = 400
	if typography.font_weight != 0 do weight = i32(typography.font_weight)
	if typography.weight_axis > 0 do weight = i32(typography.weight_axis)

	text_info := text_add(frame, node)
	text_info.font = font_ref(family, weight, typography.italic)
	text_info.family = str_put(frame, family)
	node.fill = rgba(typography.color)
	node.fill_kind = .Solid

	if font_size := round2_f32(typography.font_size); font_size != 0 {
		text_info.font_size = font_size
	}

	text_info.line_height = f32(design.round4(typography.line_height))
	text_info.line_height_px = typography.line_height_px
	text_info.letter_spacing = round2_f32(typography.letter_spacing)
	text_info.word_spacing = round2_f32(typography.word_spacing)
	text_info.align_last = Text_Align_Last(typography.text_align_last)
	text_info.indent_px = round2_f32(typography.text_indent.px)
	text_info.indent_pct = f32(typography.text_indent.pct)
	node.text_align = Text_Align(typography.text_align)
	text_info.decoration = text_decoration_of(typography.decoration)
	text_info.features = feature_ref(string(typography.font_features))
	stroke_color := typography.stroke.color.? or_else typography.color
	text_info.stroke_width = round2_f32(typography.stroke.width)
	text_info.stroke = rgba(stroke_color)
	text_info.wrap = typography.wrap
	text_info.lists = text.lists
	text_info.shadow_first = u32(len(frame.shadows))
	spans_differ := false
	for span in text.spans do spans_differ ||= span.shadows != nil
	if spans_differ {
		#reverse for span, i in text.spans {
			text_shadows(frame, text_info, span.shadows.? or_else typography.shadows, i + 1)
		}
	} else {
		text_shadows(frame, text_info, typography.shadows, 0)
	}
	node.max_lines = u16(clamp(text.max_lines, 0, 65535))
	node.nowrap = text.no_wrap
	node.size_probe = text.size_probe
	node.round_up = text.round_up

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

		span := span_from_design(typography, design_span)
		span.start = span_start
		span.end = span_start + u32(len(shown))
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
