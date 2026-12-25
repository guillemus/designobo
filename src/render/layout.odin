package renderer

import "core:math"
import "core:strings"

// Flexbox-like layout in four passes over the pre-order node array, like Clay/Yoga-lite:
//   1. max-content widths bottom-up (text measured unwrapped)
//   2. final widths top-down (fill shares free space, hug text shrinks to fit), then text wraps
//   3. content heights bottom-up (wrapped text height feeds hug parents)
//   4. final heights and positions top-down
// Children of a box are visited as: child = idx + 1; child < end; child = nodes[child].end.
// Sizes are border-box sizes; strokes are paint only and take no layout space.

layout_frame :: proc(frame: ^Frame) {
	frame.text_pending = false
	clear(&frame.glyphs)
	clear(&frame.lines)
	clear(&frame.decorations)
	clear(&frame.grid)

	if len(frame.nodes) == 0 do return

	link_parents(frame)
	link_fixed(frame)
	percents_reset(frame)
	measure_w(frame, 0)
	root_w := preferred_w(&frame.nodes[0])
	resolve_w(frame, 0, root_w)

	measure_h(frame, 0)
	root_h := preferred_h(&frame.nodes[0])
	place(frame, 0, 0, 0, root_h)
	offset_positioned(frame, 0, 0)
	layout_markers(frame)
	layout_corners(frame)

	clear(&frame.warps)
	compute_bounds(frame, 0, 0, XFORM_IDENTITY, 0)
	fixed_bounds(frame)
	paint_order(frame)
}

// percents_reset leaves every percentage out until its parent's size is known. A flex basis is the
// content's until then.
percents_reset :: proc(frame: ^Frame) {
	for percents in frame.percents {
		node := &frame.nodes[percents.node]
		node.padding = percents.padding_px
		node.margin = percents.margin_px
		node.y, node.right, node.bottom, node.x = expand_values(percents.inset_px)
		node.w = percents.w_px
		node.h = percents.h_px
		node.min_w = percents.min_w_px
		node.max_w = percents.max_w_px
		node.min_h = percents.min_h_px
		node.max_h = percents.max_h_px
		if percents.min_h > 0 do node.min_h = 0
		if percents.max_h > 0 do node.max_h = max(f32)
		if percents.basis > 0 do node.basis_content = true
		if percents.gap != {} {
			gap_set(frame, node, 0, percents.gap_px[0])
			gap_set(frame, node, 1, percents.gap_px[1])
		}
	}
}

// gap_set sets a box's gap between its rows (0) or its columns (1).
gap_set :: proc(frame: ^Frame, node: ^Node, axis: int, gap: f32) {
	switch {
	case node.layout == .Grid && axis == 0:
		grid_of(frame, node).row_gap = gap
	case (node.layout == .Column) == (axis == 0):
		node.gap = gap
	case:
		node.row_gap = gap
	}
}

// gap_resolve resolves a percentage gap of a box against its content box, `inner` long.
gap_resolve :: proc(frame: ^Frame, node_idx: int, axis: int, inner: f32) {
	node := &frame.nodes[node_idx]
	if node.percents == 0 do return

	percents := &frame.percents[node.percents - 1]
	if percents.gap[axis] == 0 do return
	gap_set(frame, node, axis, max(percents.gap_px[axis] + percents.gap[axis] * inner, 0))
}

// percents_resolve_w resolves a node's percentages of its containing block's width, `base`.
percents_resolve_w :: proc(frame: ^Frame, node_idx: int, base: f32) {
	node := &frame.nodes[node_idx]
	if node.percents == 0 do return

	percents := &frame.percents[node.percents - 1]
	added := percents.padding * base
	old_pad := padding_main(node, true)
	node.padding = percents.padding_px + added
	for &side in node.padding do side = max(side, 0)
	node.margin = percents.margin_px + percents.margin * base
	node.right = percents.inset_px[1] + percents.inset[1] * base
	node.x = percents.inset_px[3] + percents.inset[3] * base

	pad := padding_main(node, true)
	node.content_w += pad - old_pad
	node.min_content += pad - old_pad
	node.min_w = max(node.min_w, pad)
	if percents.inner {
		added_w := added[1] + added[3]
		added_h := added[0] + added[2]
		node.w = percents.w_px + added_w
		node.h = percents.h_px + added_h
		node.min_w = percents.min_w_px + added_w
		node.min_h = percents.min_h_px + added_h
		if percents.max_w_px < max(f32) do node.max_w = percents.max_w_px + added_w
		if percents.max_h_px < max(f32) do node.max_h = percents.max_h_px + added_h
	}
	node.min_h = max(node.min_h, padding_main(node, false))

	if percents.basis > 0 && frame.nodes[node.parent].layout == .Row {
		node.basis = percents.basis_px + percents.basis * base
		node.basis_content = false
	}
}

// percent_size is a node's percentage width or height of `base`, within its limits.
percent_size :: proc(frame: ^Frame, node: ^Node, horizontal: bool, base: f32) -> f32 {
	size := node.percent_h * base + node.offset_h
	axis := 1
	if horizontal {
		size = node.percent_w * base + node.offset_w
		axis = 0
	}
	if node.percents != 0 {
		percents := &frame.percents[node.percents - 1]
		size = max(min(size, percents.size_hi[axis]), percents.size_lo[axis])
	}

	return max(size, 0)
}

// percents_resolve_h resolves a node's percentages of its containing block's height, when that is
// known before its content.
percents_resolve_h :: proc(frame: ^Frame, node_idx: int, base: f32, known: bool) {
	node := &frame.nodes[node_idx]
	if node.percents == 0 do return

	percents := &frame.percents[node.percents - 1]
	if percents.inset[0] != 0 {
		node.y = percents.inset_px[0] + percents.inset[0] * base if known else 0
	}
	if percents.inset[2] != 0 {
		node.bottom = percents.inset_px[2] + percents.inset[2] * base if known else 0
	}
	if percents.min_h > 0 {
		node.min_h = padding_main(node, false)
		if known do node.min_h = max(node.min_h, percents.min_h_px + percents.min_h * base)
	}
	if percents.max_h > 0 {
		node.max_h = max(f32)
		if known do node.max_h = max(percents.max_h_px + percents.max_h * base, 0)
	}
	if percents.basis > 0 && frame.nodes[node.parent].layout == .Column {
		node.basis_content = !known
		if known do node.basis = percents.basis_px + percents.basis * base
	}
}

// layout_corners resolves corner radii against the boxes they round, and scales down all of a
// box's when two of them don't fit its side, as CSS does.
layout_corners :: proc(frame: ^Frame) {
	for corners in frame.corners {
		node := &frame.nodes[corners.node]
		// An inline box's corners fit each of its parts as it draws.
		if node.inline_box > 0 do continue

		w, h := node.box.w, node.box.h
		x := corners.radius
		y := corners.radius
		for i in 0 ..< 4 {
			percent_y := corners.percent[i]
			if corners.radius_y[i] != 0 || corners.percent_y[i] != 0 {
				percent_y = corners.percent_y[i]
				y[i] = corners.radius_y[i]
			}
			x[i] += corners.percent[i] / 100 * w
			y[i] += percent_y / 100 * h
			if x[i] <= 0 || y[i] <= 0 {
				x[i] = 0
				y[i] = 0
			}
		}

		fit: f32 = 1
		sums := [4]f32{x[0] + x[1], y[1] + y[2], x[2] + x[3], y[3] + y[0]}
		for side, i in ([4]f32{w, h, w, h}) {
			if sums[i] > side && sums[i] > 0 do fit = min(fit, side / sums[i])
		}
		x *= fit
		y *= fit

		// Circular corners keep the circles' drawing, which clamps them to half of the box.
		half := min(w, h) / 2 + 0.01
		circular := x == y && max(x[0], x[1], x[2], x[3]) <= half
		node.radius = x
		node.radius_y = {} if circular else y
	}
}

in_flow :: #force_inline proc(parent: ^Node, child: ^Node) -> bool {
	return parent.layout != .None && !child.absolute
}

// CSS order: max-width first, then min-width wins.
clamp_w :: #force_inline proc(node: ^Node, w: f32) -> f32 {
	return max(min(w, node.max_w), node.min_w)
}

clamp_h :: #force_inline proc(node: ^Node, h: f32) -> f32 {
	return max(min(h, node.max_h), node.min_h)
}

// A filling item with a size (flex: 1; width: 50px) contributes that size, as in CSS.
preferred_w :: #force_inline proc(node: ^Node) -> f32 {
	w := node.content_w
	if node.min_content_w && node.w_mode == .Hug do w = node.min_content
	if node.w_mode == .Fixed || (node.w_mode == .Fill && node.w > 0) do w = node.w

	return clamp_w(node, w)
}

// set_h is the height a node was given. A table's is the least it takes.
set_h :: #force_inline proc(node: ^Node) -> f32 {
	if node.layout == .Table && node.h_mode == .Fixed do return max(node.h, node.content_h)

	return node.h
}

preferred_h :: #force_inline proc(node: ^Node) -> f32 {
	h := node.content_h
	if node.h_mode == .Fixed || (node.h_mode == .Fill && node.h > 0) do h = set_h(node)

	return clamp_h(node, h)
}

self_align :: #force_inline proc(parent, child: ^Node) -> Align {
	if child.align_self == .Auto do return parent.align

	return Align(u8(child.align_self) - 1)
}

// self_safe is whether the alignment self_align gives a child is a safe one.
self_safe :: #force_inline proc(parent, child: ^Node) -> bool {
	if child.align_self == .Auto do return parent.safe_items

	return child.safe_self
}

// Margins, as on CSS flex items: a child's outer size is its box plus its margins (negative
// ones shrink it), auto sides count 0 until they take free space. Sides: 0 top, 1 right,
// 2 bottom, 3 left.
margin_x :: #force_inline proc(node: ^Node) -> f32 {
	return node.margin[1] + node.margin[3]
}

margin_y :: #force_inline proc(node: ^Node) -> f32 {
	return node.margin[0] + node.margin[2]
}

auto_margins_x :: #force_inline proc(node: ^Node) -> int {
	return card(node.margin_auto & {1, 3})
}

auto_margins_y :: #force_inline proc(node: ^Node) -> int {
	return card(node.margin_auto & {0, 2})
}

// The margin before (start) or after a child on an axis, with `share` for an auto side.
margin_at :: #force_inline proc(node: ^Node, side: int, share: f32) -> f32 {
	if side in node.margin_auto do return share

	return node.margin[side]
}

// CSS main-axis auto margins take a line's positive free space before justify-content does:
// the share of each and the space left to justify.
auto_share :: #force_inline proc(free: f32, autos: int) -> (share, left: f32) {
	if autos == 0 || free <= 0 {
		return 0, free
	}

	return free / f32(autos), 0
}

// Offset of a box `size` long from the start of a span `avail` long that holds it with its
// margins, on the cross axis of a line or within an area: auto margins share the free space
// (they win over alignment, and are 0 when it is negative), else `align` places the margin box.
align_in :: proc(
	node: ^Node,
	horizontal: bool,
	align: Align,
	avail, size: f32,
	safe := false,
) -> f32 {
	start_side := 0
	end_side := 2
	if horizontal {
		start_side = 3
		end_side = 1
	}

	start_margin := node.margin[start_side]
	end_margin := node.margin[end_side]
	start_auto := start_side in node.margin_auto
	end_auto := end_side in node.margin_auto

	if !start_auto && !end_auto {
		if safe && avail - start_margin - end_margin < size do return start_margin

		return start_margin + cross_offset(align, avail - start_margin - end_margin, size)
	}

	free := max(avail - size - start_margin - end_margin, 0)
	switch {
	case start_auto && end_auto:
		return free * 0.5
	case start_auto:
		return free
	}

	return start_margin
}

// ratio_of is a node's width over height: its aspect-ratio, else that of its image; 0 for none.
ratio_of :: #force_inline proc(node: ^Node) -> f32 {
	if node.aspect > 0 do return node.aspect
	if node.natural.x > 0 && node.natural.y > 0 do return node.natural.x / node.natural.y

	return 0
}

// ratio_pads is the padding a node's ratio leaves out, on both axes.
ratio_pads :: #force_inline proc(node: ^Node) -> (x, y: f32) {
	if node.aspect > 0 && !node.aspect_inner do return 0, 0

	return padding_main(node, true), padding_main(node, false)
}

// ratio_w is the width a node's ratio gives it from a height, both of its border box.
ratio_w :: proc(node: ^Node, h: f32) -> f32 {
	pad_x, pad_y := ratio_pads(node)
	return max(h - pad_y, 0) * ratio_of(node) + pad_x
}

ratio_h :: proc(node: ^Node, w: f32) -> f32 {
	pad_x, pad_y := ratio_pads(node)
	return max(w - pad_x, 0) / ratio_of(node) + pad_y
}

// ratio_limited keeps a width that nothing sets within what its height's limits leave by its ratio.
ratio_limited :: proc(node: ^Node, w: f32) -> f32 {
	w := w
	if node.max_h < max(f32) do w = min(w, ratio_w(node, node.max_h))
	if node.min_h > padding_main(node, false) do w = max(w, ratio_w(node, node.min_h))

	return w
}

// natural_w is the width an image takes on its own: from its height by its ratio when that is
// known, else its own width, within what its height's limits leave.
natural_w :: proc(frame: ^Frame, node_idx: int) -> f32 {
	node := &frame.nodes[node_idx]
	if h, known := known_h(frame, node_idx); known do return ratio_w(node, h)

	return ratio_limited(node, node.natural.x + padding_main(node, true))
}

// compressible is whether an image's width has a percentage, or its height within a grid: like
// CSS, it then lets its parent shrink to nothing instead of asking for its own width.
@(private)
compressible :: proc(frame: ^Frame, node: ^Node) -> bool {
	if node.natural.x <= 0 do return false
	if node.percent_w > 0 || node.percent_max_w > 0 do return true
	if frame.nodes[node.parent].layout != .Grid do return false
	if node.percent_h > 0 || node.percent_min_w > 0 do return true

	return node.percents != 0 && frame.percents[node.percents - 1].max_h > 0
}

// ratio_measure_w replaces the width a box takes from its content by what its aspect-ratio makes
// of its height, but no narrower than its content.
ratio_measure_w :: proc(frame: ^Frame, node_idx: int) {
	node := &frame.nodes[node_idx]
	if node.aspect <= 0 do return
	// A grid sizes its tracks as if a percentage width were auto.
	in_grid := node_idx > 0 && frame.nodes[node.parent].layout == .Grid && !node.absolute
	if node.percent_w > 0 && !in_grid do return

	h, known := known_h(frame, node_idx)
	if node.w_mode != .Hug && !(node.w_mode == .Fill && node.basis_content) {
		// With its height known too, a flex item doesn't shrink below what that makes of its width.
		if known do node.min_content = ratio_w(node, h)
		return
	}
	if !known {
		node.content_w = ratio_limited(node, node.content_w)
		node.min_content = ratio_limited(node, node.min_content)
		return
	}

	w := ratio_w(node, h)
	if !node.min_w_set && !node.scroller do w = max(w, node.min_content)
	node.content_w = w
	node.min_content = w
}

// ratio_stretched_w is the width of a box stretched across a block container or a grid's cell: with
// an aspect-ratio, its height's when that is known.
ratio_stretched_w :: proc(frame: ^Frame, parent: ^Node, child_idx: int, stretched: f32) -> f32 {
	child := &frame.nodes[child_idx]
	if child.aspect <= 0 || child.w_mode != .Hug || !parent.flow do return stretched
	if _, known := known_h(frame, child_idx); known do return child.content_w

	return ratio_limited(child, stretched)
}

// known_h is a node's height when it doesn't depend on its content, before its frame is laid out:
// set, a percentage of one that is, or stretched to one.
known_h :: proc(frame: ^Frame, node_idx: int) -> (h: f32, known: bool) {
	node := &frame.nodes[node_idx]
	if node.percent_h == 0 && node.h_mode == .Fixed do return clamp_h(node, node.h), true
	if node.aspect > 0 && node.percent_h == 0 && node.h_mode == .Hug {
		sets_w := node.w_mode == .Fixed && node.percent_w == 0
		if sets_w do return clamp_h(node, ratio_h(node, clamp_w(node, node.w))), true
	}
	if node_idx == 0 do return 0, false

	parent_idx := int(node.parent)
	// An atomic inline sits in a text, whose own parent holds its line.
	if frame.nodes[parent_idx].kind == .Text do parent_idx = int(frame.nodes[parent_idx].parent)
	parent := &frame.nodes[parent_idx]

	flows := in_flow(parent, node)
	stretches :=
		flows &&
		parent.layout == .Row &&
		!parent.wrap &&
		node.h_mode == .Hug &&
		self_align(parent, node) == .Stretch &&
		auto_margins_y(node) == 0
	stretchable := node.h_mode == .Hug && auto_margins_y(node) == 0 && node.natural.x <= 0
	if flows && parent.layout == .Grid && stretchable {
		// A box with a ratio keeps it when it is placed, but its cells take the stretched height's.
		keeps_ratio := node.aspect > 0 && parent.align == .Stretch && node.align_self == .Start
		stretches = self_align(parent, node) == .Stretch || keeps_ratio
	}
	between := !flows && node.natural.x <= 0 && .Top in node.anchors && .Bottom in node.anchors
	fills := node.h_mode == .Fill && parent.layout != .Column
	if node.fixed || (node.percent_h == 0 && !stretches && !between && !fills) do return 0, false
	if parent.layout == .Grid && flows {
		area_h := grid_known_h(frame, parent_idx, node) or_return
		if node.percent_h > 0 do area_h = percent_size(frame, node, false, area_h)
		if stretches do area_h -= margin_y(node)
		return clamp_h(node, max(area_h, 0)), true
	}

	parent_h := known_h(frame, parent_idx) or_return
	base := parent_h - padding_main(parent, false)
	if !flows {
		inset := stroke_inset(parent)
		base = parent_h - inset[0] - inset[2]
	}

	h = base
	switch {
	case node.percent_h > 0:
		h = percent_size(frame, node, false, base)
	case between:
		h = base - node.y - node.bottom - margin_y(node)
	case stretches:
		h = base - margin_y(node)
	}

	return clamp_h(node, max(h, 0)), true
}

measure_w :: proc(frame: ^Frame, node_idx: int) {
	measure_content_w(frame, node_idx)

	node := &frame.nodes[node_idx]
	if node.content_limits.xy == {} do return


	for limit, i in node.content_limits.xy {
		size := node.content_w
		if limit == .Min do size = node.min_content
		switch {
		case limit == .None:
		case i == 0:
			node.min_w = size
			node.min_w_set = true
		case:
			node.max_w = size
		}
	}
}

@(private = "file")
measure_content_w :: proc(frame: ^Frame, node_idx: int) {
	node := &frame.nodes[node_idx]

	// Like CSS, a percentage width contributes its content to the parent's.
	if node.percent_w > 0 do node.w_mode = .Hug
	if node.percent_max_w > 0 do node.max_w = max(f32)
	if node.percent_min_w > 0 {
		node.min_w = 0
		node.min_w_set = false
	}

	switch node.kind {
	case .Text:
		end := int(node.end)
		for child_idx := node_idx + 1;
		    child_idx < end;
		    child_idx = int(frame.nodes[child_idx].end) {
			measure_w(frame, child_idx)
		}

		text_atoms(frame, node_idx, .Max)
		node = &frame.nodes[node_idx]
		node.content_w = text_max_content(frame, node)
		text_atoms(frame, node_idx, .Min)
		node.min_content = text_min_content(frame, node)
		return

	case .Rect, .Image, .Svg:
		if node.natural.x > 0 {
			// The content of an image is its own size, whatever the other axis makes of it.
			natural_h := node.natural.y + padding_main(node, false)
			if node.content_limits[2] != .None {
				node.min_h = natural_h
				node.min_h_set = true
			}
			if node.content_limits[3] != .None do node.max_h = natural_h
			node.content_w = natural_w(frame, node_idx)
			node.min_content = node.content_w
			if compressible(frame, node) do node.min_content = padding_main(node, true)
			return
		}

		node.content_w = node.w
		if node.percent_w > 0 do node.content_w = 0

		node.min_content = node.content_w
		ratio_measure_w(frame, node_idx)
		return

	case .Box:
	}

	if node.layout == .Table {
		node = &frame.nodes[node_idx]
		node.content_w, node.min_content = table_measure_w(frame, node_idx)
		return
	}

	end := int(node.end)
	pad_x := node.padding[1] + node.padding[3]
	sum, widest, min_sum, min_widest: f32
	count := 0
	for child_idx := node_idx + 1; child_idx < end; child_idx = int(frame.nodes[child_idx].end) {
		measure_w(frame, child_idx)
		child := &frame.nodes[child_idx]
		node = &frame.nodes[node_idx]

		if !in_flow(node, child) {
			// Like CSS, `absolute` children do not size a hug parent. With `layout: none`
			// every child is placed by hand, so there they do (right-anchored ones follow
			// the parent's size instead of defining it).
			if node.layout == .None && .Right not_in child.anchors && child.marker == .None {
				reach := child.x + child.margin[3] + preferred_w(child) - pad_x
				widest = max(widest, reach)
				min_widest = max(min_widest, reach)
			}
			continue
		}

		child_w := preferred_w(child) + margin_x(child)
		sum += flex_contribution(child, true) + margin_x(child)
		widest = max(widest, child_w)

		child_min := min_contribution(child) + margin_x(child)
		min_sum += child_min
		min_widest = max(min_widest, child_min)
		count += 1
	}

	node = &frame.nodes[node_idx]
	gaps := f32(max(count - 1, 0)) * node.gap

	switch node.layout {
	case .Row:
		content_w := sum + gaps
		min_content := min_sum + gaps
		// Wrapping, its max-content is still all items on one line.
		if node.wrap do min_content = min_widest

		node.content_w = content_w + pad_x
		node.min_content = min_content + pad_x

	case .Column, .None:
		node.content_w = widest + pad_x
		node.min_content = min_widest + pad_x

	case .Table:
	case .Grid:
		max_content, min_content := grid_measure_w(frame, node_idx)
		node = &frame.nodes[node_idx]
		node.content_w = max_content + pad_x
		node.min_content = min_content + pad_x
	}
	ratio_measure_w(frame, node_idx)
}

// What a child adds to its parent's min-content width: a fixed width as is, else its own
// min-content, within its min and max.
min_contribution :: #force_inline proc(node: ^Node) -> f32 {
	w := node.min_content
	if node.w_mode == .Fixed do w = node.w

	return clamp_w(node, w)
}

// CSS flex items start from a basis on their parent's main axis: their flex-basis when they grow
// (flex: 1), max-content when they hug, their size when fixed. Boxes are border-box, so the basis
// is never less than padding + border.
flex_basis :: #force_inline proc(node: ^Node, horizontal: bool) -> f32 {
	mode, size, content := node.w_mode, node.w, node.content_w
	if !horizontal do mode, size, content = node.h_mode, set_h(node), node.content_h

	basis := content
	if horizontal && node.min_content_w && mode == .Hug do basis = node.min_content
	switch {
	case mode == .Fill || node.basis_set:
		basis = node.basis
		if node.basis_content do basis = content
		if node.basis_min && horizontal do basis = node.min_content
	case mode == .Fixed:
		basis = size
	}

	return max(basis, padding_main(node, horizontal))
}

// Padding (border included) along an axis: what a border-box can't be smaller than.
padding_main :: #force_inline proc(node: ^Node, horizontal: bool) -> f32 {
	if horizontal {
		return node.padding[1] + node.padding[3]
	}

	return node.padding[0] + node.padding[2]
}

// CSS min-width/min-height: auto of a flex item: it does not shrink below its content, unless it
// clips (overflow: hidden, and truncated text, which needs it) or sets a min size (min-width: 0).
// Images, svgs and rects keep their size.
flex_min :: #force_inline proc(node: ^Node, horizontal: bool) -> f32 {
	mode, size, content, min_size, max_size :=
		node.w_mode, node.w, node.min_content, node.min_w, node.max_w
	min_set := node.min_w_set
	if !horizontal {
		mode, size, content, min_size, max_size =
			node.h_mode, set_h(node), node.content_h, node.min_h, node.max_h
		min_set = node.min_h_set
	}
	if min_set do return min_size

	auto_min: f32
	switch {
	case node.scroller || (node.kind == .Text && node.max_lines > 0):
		auto_min = 0
	case node.kind == .Svg:
		auto_min = 0 // browsers give an svg overflow: hidden
	case node.natural.x > 0:
		auto_min = node.content_w if horizontal else node.content_h
		if mode == .Fixed || (mode == .Fill && size > 0) do auto_min = min(size, auto_min)
	case node.aspect > 0 && mode == .Hug:
		auto_min = content
	case node.kind == .Rect || node.kind == .Image:
		auto_min = size
	case mode == .Fixed || (mode == .Fill && size > 0):
		auto_min = min(size, content)
	case:
		auto_min = content
	}

	return max(min(auto_min, max_size), min_size)
}

// What a flex item adds to its parent's max-content size on the main axis: its own, kept to its
// flex base size on the sides it can't flex past (CSS flexbox 9.9.1).
flex_contribution :: proc(node: ^Node, horizontal: bool) -> f32 {
	basis := flex_clamp(node, flex_basis(node, horizontal), horizontal)
	// A column's own height comes from what its items take before they flex: flex: 1 is a basis of
	// 0%, which is the content's height there.
	if !horizontal {
		if node.h_mode == .Fill && !node.basis_set do return flex_clamp(node, node.content_h, false)
		return basis
	}

	size := preferred_w(node)
	// A basis that depends on the content or on the parent doesn't limit it.
	basis_known := !node.basis_content && !node.basis_min
	if node.w_mode != .Fill && basis_known do size = min(size, basis)
	if node.shrink == 0 do size = max(size, basis)

	return size
}

grow_of :: #force_inline proc(node: ^Node) -> f32 {
	if node.grow > 0 do return node.grow

	return 1
}

flex_clamp :: #force_inline proc(node: ^Node, size: f32, horizontal: bool) -> f32 {
	max_size := node.max_w if horizontal else node.max_h
	return max(min(size, max_size), flex_min(node, horizontal))
}

// An item's size on the main axis while its line is resolved: box.w in a row, box.h in a column.
main_size :: #force_inline proc(node: ^Node, horizontal: bool) -> ^f32 {
	return &node.box.w if horizontal else &node.box.h
}

// Sizes the in-flow children of a line, from first up to last, like CSS's "resolve flexible
// lengths": items that fill grow from their basis by their weights, every item shrinks in
// proportion to its basis, and one whose min or max stops it is frozen there while the others
// share the rest again. Sizes go into box.w in a row and box.h in a column.
resolve_line :: proc(frame: ^Frame, node_idx, first, last: int, inner: f32, horizontal: bool) {
	node := &frame.nodes[node_idx]
	count := 0
	hypothetical, margins: f32

	for child_idx := first; child_idx < last; child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if in_flow(node, child) {
			hypothetical += flex_clamp(child, flex_basis(child, horizontal), horizontal)
			margins += margin_x(child) if horizontal else margin_y(child)
			count += 1
		}
	}

	avail := inner - f32(max(count - 1, 0)) * node.gap - margins
	growing := hypothetical < avail
	mode_of :: #force_inline proc(node: ^Node, horizontal: bool) -> Size_Mode {
		return node.w_mode if horizontal else node.h_mode
	}

	unfrozen := 0
	initial_free := avail
	for child_idx := first; child_idx < last; child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if !in_flow(node, child) do continue

		basis := flex_basis(child, horizontal)
		size := flex_clamp(child, basis, horizontal)
		if growing {
			child.frozen = mode_of(child, horizontal) != .Fill || basis > size
		} else {
			child.frozen = basis < size || child.shrink == 0
		}
		main_size(child, horizontal)^ = size

		if child.frozen {
			initial_free -= size
		} else {
			initial_free -= basis
			unfrozen += 1
		}
	}

	for _ in 0 ..= count {
		if unfrozen == 0 do break

		free := avail
		factors, shrink_total: f32

		for child_idx := first; child_idx < last; child_idx = int(frame.nodes[child_idx].end) {
			child := &frame.nodes[child_idx]
			if !in_flow(node, child) do continue

			if child.frozen {
				free -= main_size(child, horizontal)^
				continue
			}

			basis := flex_basis(child, horizontal)
			free -= basis
			factors += grow_of(child) if growing else child.shrink
			// CSS scales shrinking by the inner (content-box) base size.
			shrink_total += child.shrink * (basis - padding_main(child, horizontal))
		}

		// CSS: flex factors that sum below 1 take only that fraction of the free space.
		if factors < 1 {
			scaled := initial_free * factors
			if abs(scaled) < abs(free) do free = scaled
		}

		grow_total := factors
		violation: f32
		for child_idx := first; child_idx < last; child_idx = int(frame.nodes[child_idx].end) {
			child := &frame.nodes[child_idx]
			if !in_flow(node, child) || child.frozen {
				continue
			}

			basis := flex_basis(child, horizontal)
			target := basis

			if growing {
				target += free * grow_of(child) / grow_total
			} else if shrink_total > 0 {
				inner_basis := basis - padding_main(child, horizontal)
				target += free * child.shrink * inner_basis / shrink_total
			}

			main_size(child, horizontal)^ = target
			violation += flex_clamp(child, target, horizontal) - target
		}

		for child_idx := first; child_idx < last; child_idx = int(frame.nodes[child_idx].end) {
			child := &frame.nodes[child_idx]
			if !in_flow(node, child) || child.frozen {
				continue
			}

			size := main_size(child, horizontal)
			clamped := flex_clamp(child, size^, horizontal)
			clamp_change := clamped - size^

			clamped_up := violation > 0 && clamp_change > 0
			clamped_down := violation < 0 && clamp_change < 0
			if violation == 0 || clamped_up || clamped_down {
				child.frozen = true
				size^ = clamped
				unfrozen -= 1
			}
		}
	}
}

resolve_w :: proc(frame: ^Frame, node_idx: int, requested_w: f32) {
	node := &frame.nodes[node_idx]
	node_w := clamp_w(node, requested_w)
	node.box.w = node_w

	if node.kind == .Text {
		resolve_atoms(frame, node_idx, node_w)
		text_atoms(frame, node_idx, .Laid)
		node = &frame.nodes[node_idx]
		wrap := node.w_mode != .Hug || node_w < node.content_w - 0.01
		node.content_h = layout_text(frame, node, node_w, wrap)
		return
	}

	if node.kind != .Box do return

	if node.layout == .Table {
		table_resolve_w(frame, node_idx, node_w)
		return
	}

	end := int(node.end)
	inner := max(node_w - node.padding[1] - node.padding[3], 0)

	gap_resolve(frame, node_idx, 1, inner)

	// Absolute children's percentages are of the padding box. A grid's items' are of their cells,
	// which it resolves once it has sized its tracks.
	inset := stroke_inset(node)
	padding_w := max(node_w - inset[1] - inset[3], 0)
	for child_idx := node_idx + 1; child_idx < end; child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if node.layout == .Grid && in_flow(node, child) do continue

		if child.percents != 0 {
			base := padding_w
			if in_flow(node, child) do base = inner
			if child.fixed do base = fixed_area(frame, child).w
			percents_resolve_w(frame, child_idx, base)
		}

		// A width that follows from the height by a ratio does from its limits too.
		if child.percents != 0 && (child.natural.x > 0 || child.aspect > 0) {
			h, known := known_h(frame, node_idx)
			pads := padding_main(node, false) if in_flow(node, child) else inset[0] + inset[2]
			percents_resolve_h(frame, child_idx, max(h - pads, 0), known)
			if child.natural.x == 0 {
				ratio_measure_w(frame, child_idx)
			} else if child.w_mode == .Hug && child.percent_w == 0 {
				child.content_w = natural_w(frame, child_idx)
				child.min_content = child.content_w
			}
		}

		if child.percent_w > 0 {
			percent_base := padding_w
			if in_flow(node, child) do percent_base = inner
			if child.fixed do percent_base = fixed_area(frame, child).w

			child.w = percent_size(frame, child, true, percent_base)
			child.w_mode = .Fixed
			if child.aspect > 0 && in_flow(node, child) && node.layout == .Row {
				if h, known := known_h(frame, child_idx); known {
					child.min_content = ratio_w(child, h)
				}
			}
		}

		if child.percent_max_w > 0 || child.percent_min_w > 0 {
			limit_base := padding_w
			if in_flow(node, child) do limit_base = inner

			if child.percent_max_w > 0 {
				child.max_w = max(child.percent_max_w * limit_base + child.offset_max_w, 0)
			}
			if child.percent_min_w > 0 {
				child.min_w = max(child.percent_min_w * limit_base + child.offset_min_w, 0)
				child.min_w_set = true
			}
		}
	}

	if node.layout == .Grid {
		grid_resolve_w(frame, node_idx, node_w)
		return
	}

	if node.layout == .Row {
		first := node_idx + 1
		for first < end {
			// A wrapping row breaks its lines where the items' flex basis no longer fits.
			last := first
			line_w: f32 = 0
			items := 0

			for ; node.wrap && last < end; last = int(frame.nodes[last].end) {
				child := &frame.nodes[last]
				if !in_flow(node, child) do continue

				basis := flex_basis(child, true)
				child_w := flex_clamp(child, basis, true) + margin_x(child)
				if items > 0 && line_w + node.gap + child_w > inner + 0.01 {
					break
				}

				item_gap: f32 = 0
				if items > 0 {
					item_gap = node.gap
				}

				line_w += item_gap + child_w
				items += 1
			}

			if !node.wrap do last = end

			resolve_line(frame, node_idx, first, last, inner, true)
			node = &frame.nodes[node_idx]
			first = last
		}

		for child_idx := node_idx + 1;
		    child_idx < end;
		    child_idx = int(frame.nodes[child_idx].end) {
			child := &frame.nodes[child_idx]
			if child.marker != .None do continue // layout_markers

			child_w := child.box.w
			if !in_flow(node, child) {
				child_w = absolute_w(frame, node, child, node_w)
			}

			resolve_w(frame, child_idx, child_w)
			node = &frame.nodes[node_idx]
		}

		return
	}

	for child_idx := node_idx + 1; child_idx < end; child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if child.marker != .None do continue // layout_markers

		child_w: f32
		switch {
		case !in_flow(node, child):
			child_w = absolute_w(frame, node, child, node_w)
		case child.w_mode == .Fill:
			child_w = inner
		case self_align(node, child) == .Stretch &&
		     !node.wrap &&
		     child.w_mode != .Fixed &&
		     auto_margins_x(child) == 0:
			child_w = max(inner - margin_x(child), 0)
			child_w = ratio_stretched_w(frame, node, child_idx, child_w)
		case child.w_mode == .Hug:
			// CSS shrink-to-fit: min(max-content, max(min-content, available)).
			avail := inner - margin_x(child)
			child_w = preferred_w(child)
			if !child.max_content_w do child_w = min(child_w, max(avail, min_contribution(child)))
		case:
			child_w = preferred_w(child)
		}

		resolve_w(frame, child_idx, child_w)
		node = &frame.nodes[node_idx]
	}
}

// Absolute children are placed against the parent's padding box: their offsets come with its border.
// left + right with a non-fixed width stretches between them.
absolute_w :: proc(frame: ^Frame, parent, child: ^Node, parent_w: f32) -> f32 {
	if child.w_mode == .Fixed do return child.w
	if child.natural.x > 0 && child.w_mode == .Hug do return child.content_w

	parent_w := parent_w
	inset := stroke_inset(parent)
	if child.fixed {
		parent_w = fixed_area(frame, child).w
		inset = 0
	}

	// Without offsets it has the room from its static position to the far side.
	left := inset[3]
	right := inset[1]
	switch {
	case child.anchors & {.Left, .Right} != {}:
		if .Left in child.anchors do left = child.x
		if .Right in child.anchors do right = child.right
	case child.fixed || parent.layout == .Grid:
	case static_align(parent, child, true) == .End:
		right = parent.padding[1]
	case static_align(parent, child, true) != .Center:
		left = parent.padding[3]
	}

	avail := max(parent_w - left - right - margin_x(child), 0)

	both_anchors := .Left in child.anchors && .Right in child.anchors
	if both_anchors || child.w_mode == .Fill {
		return avail
	}

	if child.max_content_w do return child.content_w

	// CSS shrink-to-fit: min(max-content, max(min-content, available)).
	return min(child.content_w, max(avail, child.min_content))
}

absolute_h :: proc(child: ^Node, parent_h: f32) -> f32 {
	if child.h_mode == .Fixed {
		return clamp_h(child, set_h(child))
	}

	both_anchors := .Top in child.anchors && .Bottom in child.anchors
	if child.natural.x > 0 do both_anchors = false
	if both_anchors || child.h_mode == .Fill {
		top: f32 = 0
		if .Top in child.anchors do top = child.y

		bottom: f32 = 0
		if .Bottom in child.anchors do bottom = child.bottom

		stretched := max(parent_h - top - bottom - margin_y(child), 0)
		return clamp_h(child, stretched)
	}

	return clamp_h(child, child.content_h)
}

measure_h :: proc(frame: ^Frame, node_idx: int) {
	measure_content_h(frame, node_idx)

	node := &frame.nodes[node_idx]
	if node.natural.x > 0 {
		if node.content_limits[2] != .None do node.min_h = min(node.min_h, node.content_h)
		return
	}
	if node.content_limits[2] != .None {
		node.min_h = node.content_h
		node.min_h_set = true
	}
	if node.content_limits[3] != .None do node.max_h = node.content_h
}

@(private = "file")
measure_content_h :: proc(frame: ^Frame, node_idx: int) {
	node := &frame.nodes[node_idx]

	switch node.kind {
	case .Text:
		return // set by layout_text

	case .Rect, .Image, .Svg:
		if node.natural.x > 0 {
			node.content_h = ratio_h(node, node.box.w)
			return
		}

		node.content_h = node.h
		if node.percent_h > 0 && node.h_mode == .Hug {
			node.content_h = 0
		}
		if node.aspect > 0 && node.h_mode == .Hug do node.content_h = ratio_h(node, node.box.w)
		return

	case .Box:
	}

	// A grid item's percentage height is of its cells, known when it is placed.
	own_h := clamp_h(node, node.h)
	known_h := node.h_mode == .Fixed && node.layout != .Grid
	if node.aspect > 0 && node.h_mode == .Hug && node.percent_h == 0 && node.layout != .Grid {
		own_h = clamp_h(node, ratio_h(node, node.box.w))
		known_h = true
	}
	resolve_pct_h(frame, node_idx, own_h, known_h)
	if node.h_mode == .Fixed {
		gap_resolve(frame, node_idx, 0, max(own_h - padding_main(node, false), 0))
	}
	node = &frame.nodes[node_idx]

	if node.layout == .Table {
		node.content_h = table_measure_h(frame, node_idx)
		return
	}

	end := int(node.end)
	pad_y := node.padding[0] + node.padding[2]
	inner_w := node.box.w - node.padding[1] - node.padding[3]
	sum, tallest, absolute_reach: f32
	count := 0
	line_w, line_h, wrapped: f32
	line_items := 0

	// The line's baseline-aligned items: tallest reach above and below their shared baseline.
	ascent, descent: f32

	for child_idx := node_idx + 1; child_idx < end; child_idx = int(frame.nodes[child_idx].end) {
		measure_h(frame, child_idx)
		node = &frame.nodes[node_idx]
		child := &frame.nodes[child_idx]

		if !in_flow(node, child) {
			if node.layout == .None &&
			   .Bottom not_in child.anchors &&
			   !child.fixed &&
			   child.marker == .None {
				reach := child.y + child.margin[0] + preferred_h(child) - pad_y
				absolute_reach = max(absolute_reach, reach)
			}
			continue
		}

		child_h := preferred_h(child) + margin_y(child)

		if node.layout == .Row && node.wrap {
			child_w := child.box.w + margin_x(child)
			if line_items > 0 && line_w + node.gap + child_w > inner_w + 0.01 {
				wrapped += max(line_h, ascent + descent) + node.row_gap
				line_w = 0
				line_h = 0
				line_items = 0
				ascent = 0
				descent = 0
			}

			item_gap: f32 = 0
			if line_items > 0 do item_gap = node.gap

			line_w += item_gap + child_w
			line_h = max(line_h, child_h)
			line_items += 1
		}

		if node.layout == .Row && self_align(node, child) == .Baseline {
			child_ascent := child.margin[0] + item_ascent(frame, child_idx)
			ascent = max(ascent, child_ascent)
			descent = max(descent, child_h - child_ascent)
		}

		sum += flex_contribution(child, false) + margin_y(child)
		tallest = max(tallest, child_h)
		count += 1
	}

	node = &frame.nodes[node_idx]
	gaps := f32(max(count - 1, 0)) * node.gap
	content: f32

	switch node.layout {
	case .Column:
		content = sum + gaps

	case .Row:
		if node.wrap {
			content = wrapped + max(line_h, ascent + descent)
		} else {
			content = max(tallest, ascent + descent)
		}

	case .None:
		content = 0

	case .Table:
	case .Grid:
		content = grid_content_h(frame, node_idx)
		node = &frame.nodes[node_idx]
	}

	node.content_h = max(content, absolute_reach) + pad_y
	if node.aspect > 0 {
		h := ratio_h(node, node.box.w)
		parent := &frame.nodes[node.parent]
		in_column := node_idx > 0 && parent.layout == .Column && !parent.flow && !node.absolute
		// A column's item whose width follows from its height keeps its content too.
		if node_idx > 0 && node.w_mode == .Hug && self_align(parent, node) != .Stretch {
			in_column = false
		}
		auto_min := !node.min_h_set && !node.scroller && node.percent_h == 0
		if auto_min && !in_column do h = max(h, node.content_h)
		node.content_h = h
	}
}

// Percentage heights of the node's children: of its content box (its padding box for absolute
// children) when its height is known before its content, as in CSS; they hug otherwise.
// Once the box is placed, its height is final for its absolute children.
resolve_pct_h :: proc(frame: ^Frame, node_idx: int, h: f32, known: bool, placed := false) {
	node := &frame.nodes[node_idx]
	inner := max(h - node.padding[0] - node.padding[2], 0)

	for child_idx := node_idx + 1;
	    child_idx < int(node.end);
	    child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if child.percent_h == 0 && child.percents == 0 do continue

		inset := stroke_inset(node)
		percent_base := max(h - inset[0] - inset[2], 0)
		if in_flow(node, child) do percent_base = inner
		if child.fixed do percent_base = fixed_area(frame, child).h

		// A grid item's are of its cells, whose rows are sized as if it had none.
		of_cells := node.layout == .Grid && in_flow(node, child)
		resolved := (known && !of_cells) || child.fixed || (placed && child.absolute)
		percents_resolve_h(frame, child_idx, percent_base, resolved)
		if child.percent_h == 0 do continue

		if resolved {
			child.h = percent_size(frame, child, false, percent_base)
			child.h_mode = .Fixed
		} else {
			child.h_mode = .Hug
		}
	}
}

// Whether a box's height is known before its content, so percentages of it resolve: a set
// height, or one its parent stretches it to, which CSS treats as definite (a flex row or grid
// item stretched on the cross axis, an absolute box between top and bottom, and an item of a flex
// column whose own height is).
definite_h :: proc(frame: ^Frame, node_idx: int) -> bool {
	node := &frame.nodes[node_idx]
	if node.h_mode != .Hug || node.aspect > 0 do return true
	if node_idx == 0 do return false

	parent := &frame.nodes[node.parent]
	if !in_flow(parent, node) {
		return !node.fixed && .Top in node.anchors && .Bottom in node.anchors
	}

	#partial switch parent.layout {
	case .Row, .Grid:
		return self_align(parent, node) == .Stretch && auto_margins_y(node) == 0
	case .Column:
		return !parent.flow && definite_h(frame, int(node.parent))
	}

	return false
}

// layout_px cuts a length to the 1/64 px Chrome lays out in, which decides the px a box halfway
// between two is drawn on.
layout_px :: #force_inline proc(length: f32) -> f32 {
	return math.floor(length * 64) / 64
}

cross_offset :: proc(align: Align, avail, size: f32) -> f32 {
	switch align {
	case .Center:
		return layout_px((avail - size) * 0.5)
	case .End:
		return avail - size
	case .Start, .Stretch, .Baseline:
	}

	return 0
}

Axis :: enum u8 {
	X,
	Y,
}

// flipped_axes are the axes a flex box runs backwards on: row-reverse, column-reverse and
// wrap-reverse.
flipped_axes :: proc(node: ^Node) -> bit_set[Axis] {
	axes: bit_set[Axis]
	if node.reversed do axes += {.X if node.layout == .Row else .Y}
	if node.wrap_back do axes += {.Y if node.layout == .Row else .X}

	return axes
}

// margins_flip swaps the margins of a box's items on the axes it runs backwards on, so that they
// are placed forwards and then mirrored by children_flip. Twice puts them back.
margins_flip :: proc(frame: ^Frame, node_idx: int, axes: bit_set[Axis]) {
	node := &frame.nodes[node_idx]
	for child_idx := node_idx + 1;
	    child_idx < int(node.end);
	    child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if !in_flow(node, child) do continue

		autos := child.margin_auto
		for axis in axes {
			start, end := 3, 1
			if axis == .Y do start, end = 0, 2
			child.margin[start], child.margin[end] = child.margin[end], child.margin[start]

			child.margin_auto -= {start, end}
			if start in autos do child.margin_auto += {end}
			if end in autos do child.margin_auto += {start}
		}
	}
}

children_flip :: proc(frame: ^Frame, node_idx: int, axes: bit_set[Axis], content: Rect) {
	node := &frame.nodes[node_idx]
	for child_idx := node_idx + 1;
	    child_idx < int(node.end);
	    child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if !in_flow(node, child) do continue

		shift: [2]f32
		if .X in axes do shift.x = 2 * (content.x - child.box.x) + content.w - child.box.w
		if .Y in axes do shift.y = 2 * (content.y - child.box.y) + content.h - child.box.h
		shift_subtree(frame, child_idx, shift)
	}
}

// h is the final (already clamped) height chosen by the parent.
place :: proc(frame: ^Frame, node_idx: int, x, y, h: f32) {
	node := &frame.nodes[node_idx]
	node.box.x = x
	node.box.y = y
	node.box.h = h

	if node.kind == .Text {
		for child_idx := node_idx + 1;
		    child_idx < int(node.end);
		    child_idx = int(frame.nodes[child_idx].end) {
			child := &frame.nodes[child_idx]
			place(frame, child_idx, x + child.line_x, y + child.line_y, child.box.h)
		}
		return
	}

	if node.kind != .Box do return

	resolve_pct_h(frame, node_idx, h, definite_h(frame, node_idx), true)
	node = &frame.nodes[node_idx]

	end := int(node.end)
	content_x := x + node.padding[3]
	content_y := y + node.padding[0]
	inner_w := max(node.box.w - node.padding[1] - node.padding[3], 0)
	inner_h := max(h - node.padding[0] - node.padding[2], 0)

	// A grid's percentage gap between its rows is of its height even when that comes from them.
	if definite_h(frame, node_idx) || node.layout == .Grid {
		gap_resolve(frame, node_idx, 0, inner_h)
	}

	flip := flipped_axes(node)
	if flip != {} do margins_flip(frame, node_idx, flip)

	switch node.layout {
	case .None:
	case .Grid:
		grid_place(frame, node_idx, content_x, content_y, inner_w, inner_h)
		node = &frame.nodes[node_idx]

	case .Table:
		table_place(frame, node_idx, content_x, content_y, inner_w, inner_h)
		node = &frame.nodes[node_idx]

	case .Column:
		if node.wrap {
			place_columns(frame, node_idx, content_x, content_y, inner_w, inner_h)
			node = &frame.nodes[node_idx]
			break
		}

		resolve_line(frame, node_idx, node_idx + 1, end, inner_h, false)
		node = &frame.nodes[node_idx]

		used: f32
		count := 0
		autos := 0
		for child_idx := node_idx + 1;
		    child_idx < end;
		    child_idx = int(frame.nodes[child_idx].end) {
			child := &frame.nodes[child_idx]
			if !in_flow(node, child) do continue

			count += 1
			used += child.box.h + margin_y(child)
			autos += auto_margins_y(child)
		}

		free := inner_h - used - f32(max(count - 1, 0)) * node.gap
		// The content of a block that overflows it stays at its start.
		if node.flow do free = max(free, 0)
		share, rest := auto_share(free, autos)
		cursor, spacing := main_start(node.justify, node.safe_main, rest, count, node.gap)

		for child_idx := node_idx + 1;
		    child_idx < end;
		    child_idx = int(frame.nodes[child_idx].end) {
			child := &frame.nodes[child_idx]
			if !in_flow(node, child) do continue

			child_h := child.box.h
			child_align := self_align(node, child)
			// An image shrunk along the column keeps its ratio, unless it is stretched across it.
			own_w := child.w_mode == .Hug && child.percent_w == 0
			if ratio_of(child) > 0 && own_w && child_align != .Stretch && !node.flow {
				w := ratio_w(child, child_h)
				is_box := child.natural.x <= 0
				if is_box && !child.min_w_set && !child.scroller do w = max(w, child.min_content)
				child.box.w = clamp_w(child, w)
			}
			child_x :=
				content_x +
				align_in(child, true, child_align, inner_w, child.box.w, self_safe(node, child))
			cursor += margin_at(child, 0, share)
			after := margin_at(child, 2, share)

			place(frame, child_idx, child_x, content_y + cursor, child_h)
			node = &frame.nodes[node_idx]
			cursor += child_h + after + spacing
		}

	case .Row:
		if node.wrap {
			place_wrapped(frame, node_idx, content_x, content_y, inner_w, inner_h)
		} else {
			used: f32
			count := 0
			autos := 0

			for child_idx := node_idx + 1;
			    child_idx < end;
			    child_idx = int(frame.nodes[child_idx].end) {
				child := &frame.nodes[child_idx]
				if !in_flow(node, child) do continue

				used += child.box.w + margin_x(child)
				autos += auto_margins_x(child)
				count += 1
			}

			free := inner_w - used - f32(max(count - 1, 0)) * node.gap
			share, rest := auto_share(free, autos)
			cursor, spacing := main_start(node.justify, node.safe_main, rest, count, node.gap)

			for child_idx := node_idx + 1;
			    child_idx < end;
			    child_idx = int(frame.nodes[child_idx].end) {
				child := &frame.nodes[child_idx]
				if !in_flow(node, child) do continue

				child_align := self_align(node, child)
				child_h := cross_h(child, child_align, inner_h)
				child_y :=
					content_y +
					align_in(child, false, child_align, inner_h, child_h, self_safe(node, child))
				child_w := child.box.w
				cursor += margin_at(child, 3, share)
				after := margin_at(child, 1, share)

				place(frame, child_idx, content_x + cursor, child_y, child_h)
				node = &frame.nodes[node_idx]
				cursor += child_w + after + spacing
			}

			align_baselines(frame, node_idx, node_idx + 1, end)
		}
	}

	if flip != {} {
		margins_flip(frame, node_idx, flip)
		children_flip(frame, node_idx, flip, {content_x, content_y, inner_w, inner_h})
		node = &frame.nodes[node_idx]
	}

	// Absolutely positioned children (layout none, or `absolute` inside auto layout).
	for child_idx := node_idx + 1; child_idx < end; child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if in_flow(node, child) || child.marker != .None do continue

		// A fixed node without an offset on an axis stays by its parent there.
		area := Rect{x, y, node.box.w, h}
		if child.fixed {
			block := fixed_area(frame, child)
			if child.anchors & {.Left, .Right} != {} do area.x, area.w = block.x, block.w
			if child.anchors & {.Top, .Bottom} != {} do area.y, area.h = block.y, block.h
		}

		// In a grid, against the cells it names.
		in_cells := grid_places_absolute(frame, node, child)
		if in_cells {
			inset := stroke_inset(node)
			start_x, area_w := grid_absolute_area(frame, node, true, child, node.box.w)
			start_y, area_h := grid_absolute_area(frame, node, false, child, h)
			// The anchors and the static position count from a border box around it.
			area.x = x + start_x - inset[3]
			area.y = y + start_y - inset[0]
			area.w = area_w + inset[1] + inset[3]
			area.h = area_h + inset[0] + inset[2]
			percents_resolve_h(frame, child_idx, area_h, true)
			if child.percent_h > 0 {
				child.h = percent_size(frame, child, false, area_h)
				child.h_mode = .Fixed
			}
		}

		child_h := absolute_h(child, area.h)
		// Between both anchors, auto margins center or push the box as CSS does.
		child_x := area.x + child.x + child.margin[3]
		switch {
		case .Right in child.anchors && .Left not_in child.anchors:
			child_x = area.x + area.w - child.right - child.margin[1] - child.box.w
		case .Right in child.anchors:
			span := area.w - child.x - child.right
			child_x = area.x + child.x + align_in(child, true, .Start, span, child.box.w)
		}

		child_y := area.y + child.y + child.margin[0]
		switch {
		case .Bottom in child.anchors && .Top not_in child.anchors:
			child_y = area.y + area.h - child.bottom - child.margin[2] - child_h
		case .Bottom in child.anchors:
			span := area.h - child.y - child.bottom
			child_y = area.y + child.y + align_in(child, false, .Start, span, child_h)
		}

		if child.anchors & {.Left, .Right} == {} {
			child_x = x + static_start(node, child, true, node.box.w, child.box.w)
			if in_cells {
				child_x = area.x + static_start(node, child, true, area.w, child.box.w)
			}
			if node.flow {
				inner_margin := inner_w - margin_x(child)
				align :=
					Align(u8(child.justify_self) - 1) if child.justify_self != .Auto else node.align
				offset := cross_offset(align, inner_margin, child.box.w)
				child_x = content_x + child.margin[3] + offset
			}
		}
		if child.anchors & {.Top, .Bottom} == {} {
			child_y = y + static_start(node, child, false, h, child_h)
			if in_cells do child_y = area.y + static_start(node, child, false, area.h, child_h)
			// In a block it goes under what comes before, a line without height that align-self
			// places it on.
			if node.flow {
				child_y = static_flow_y(frame, node_idx, child_idx)
				#partial switch child.align_self {
				case .Center:
					child_y -= (child_h + margin_y(child)) / 2
				case .End:
					child_y -= child_h + margin_y(child)
				}
			}
		}

		place(frame, child_idx, child_x, child_y, child_h)
		node = &frame.nodes[node_idx]
	}
}

// static_flow_y is where an absolute child of a block container without top and bottom goes: under
// the children before it.
static_flow_y :: proc(frame: ^Frame, node_idx, child_idx: int) -> f32 {
	node := &frame.nodes[node_idx]
	y := node.box.y + node.padding[0]
	if node.justify != .Start {
		// align-content moves an empty block's line as it does its content.
		content_h: f32
		for i := node_idx + 1; i < int(node.end); i = int(frame.nodes[i].end) {
			child := &frame.nodes[i]
			if in_flow(node, child) do content_h += child.box.h + margin_y(child)
		}
		free := max(node.box.h - padding_main(node, false) - content_h, 0)
		start, _ := main_start(node.justify, true, free, 1, 0)
		y += start
	}
	for before_idx := node_idx + 1;
	    before_idx < child_idx;
	    before_idx = int(frame.nodes[before_idx].end) {
		before := &frame.nodes[before_idx]
		if in_flow(node, before) do y = before.box.y + before.box.h + before.margin[2]
	}

	return y + frame.nodes[child_idx].margin[0]
}

// static_align is how a parent aligns an absolute child without insets on an axis, by
// justify-content or align-items.
static_align :: proc(parent, child: ^Node, horizontal: bool) -> Align {
	switch parent.layout {
	case .None, .Table:
		return .Start

	case .Grid:
		return grid_justify(parent, child) if horizontal else self_align(parent, child)

	case .Row, .Column:
		if (parent.layout == .Row) != horizontal {
			align := self_align(parent, child)
			if parent.wrap_back && align == .Start do return .End
			if parent.wrap_back && align == .End do return .Start

			return align
		}

		#partial switch parent.justify {
		case .Center, .Space_Around, .Space_Evenly:
			return .Center
		case .End:
			return .Start if parent.reversed else .End
		}
		if parent.reversed do return .End
	}

	return .Start
}

// CSS static position of an absolute child without insets on an axis, from its parent's border box
// `outer` long: where it would sit as the parent's only item, in its content box (a grid's in its
// padding box).
static_start :: proc(parent, child: ^Node, horizontal: bool, outer, size: f32) -> f32 {
	start_side, end_side := 0, 2
	if horizontal do start_side, end_side = 3, 1
	if parent.layout == .None || parent.layout == .Table do return child.margin[start_side]

	inset := parent.padding
	if parent.layout == .Grid do inset = stroke_inset(parent)

	align := static_align(parent, child, horizontal)
	// Auto margins only share the room between two insets.
	margins := child.margin[start_side] + child.margin[end_side]
	avail := outer - inset[start_side] - inset[end_side] - margins
	return inset[start_side] + child.margin[start_side] + cross_offset(align, avail, size)
}

// Puts each list item's marker before its first line, outside its content box, with Chrome's
// sizes for the bullets.
layout_markers :: proc(frame: ^Frame) {
	for node_idx in 1 ..< len(frame.nodes) {
		if frame.nodes[node_idx].marker == .None do continue

		item_idx := node_idx - 1
		item := &frame.nodes[item_idx]
		content := inset_rect(item.box, stroke_inset(item))
		content.x += item.padding[3]
		content.y += item.padding[0]
		ascent, has_baseline := first_baseline(frame, item_idx)

		node := &frame.nodes[node_idx]
		text_info := text_of(frame, node)
		if node.marker == .Text {
			measure_w(frame, node_idx)
			w := preferred_w(&frame.nodes[node_idx])
			resolve_w(frame, node_idx, w)

			text_info = text_of(frame, &frame.nodes[node_idx])
			if text_info.line_count == 0 do continue

			// Without a line of its own, the item lines its marker up with its content's top.
			top := content.y
			if has_baseline {
				top = item.box.y + ascent - frame.lines[text_info.line_first].baseline
			}
			place(frame, node_idx, content.x - w, top, preferred_h(&frame.nodes[node_idx]))
			continue
		}

		ascent_em, _, _ := font_metrics(int(text_info.font))
		font_ascent := int(math.round(ascent_em * text_info.font_size))
		baseline := content.y + f32(font_ascent)
		if has_baseline do baseline = item.box.y + ascent

		reach := font_ascent * 2 / 3
		side := f32((reach + 1) / 2)
		top := baseline - f32(font_ascent) + f32(3 * (font_ascent - reach) / 2)
		node.box = {content.x - f32(reach) - 7, top, side, side}
		node.radius = 0 if node.marker == .Square else side * 0.5
	}
}

// Moves relative nodes by their offsets, and sticky ones as far as it takes to show them that far
// inside the scroll port, the nearest clipping box, without leaving their parent. Ancestors move
// first, so a sticky node sees where they end up.
offset_positioned :: proc(frame: ^Frame, node_idx, port_idx: int) {
	end := int(frame.nodes[node_idx].end)
	child_port := node_idx if frame.nodes[node_idx].clip else port_idx

	for child_idx := node_idx + 1; child_idx < end; child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if child.positioned && !child.absolute {
			shift: [2]f32
			if child.sticky {
				shift = sticky_shift(
					frame,
					&frame.nodes[node_idx],
					&frame.nodes[child_port],
					child,
				)
			} else {
				if .Left in child.anchors {
					shift.x = child.x
				} else if .Right in child.anchors {
					shift.x = -child.right
				}
				if .Top in child.anchors {
					shift.y = child.y
				} else if .Bottom in child.anchors {
					shift.y = -child.bottom
				}
			}
			if shift != 0 do shift_subtree(frame, child_idx, shift)
		}

		offset_positioned(frame, child_idx, child_port)
	}
}

// Moves a subtree, but for the fixed nodes in it, which stay with their containing block.
shift_subtree :: proc(frame: ^Frame, node_idx: int, shift: [2]f32) {
	end := int(frame.nodes[node_idx].end)
	for i := node_idx; i < end; {
		node := &frame.nodes[i]
		if i != node_idx && node.fixed && !moves_with(frame, node, node_idx) {
			i = int(node.end)
			continue
		}

		node.box.x += shift.x
		node.box.y += shift.y
		i += 1
	}
}

// Whether a fixed node's containing block is node_idx or inside it.
moves_with :: proc(frame: ^Frame, node: ^Node, node_idx: int) -> bool {
	anchor := int(node.anchor)
	return anchor >= node_idx && anchor < int(frame.nodes[node_idx].end)
}

// CSS sticky positioning at scroll offset 0: inside the port's padding box less its insets,
// within the parent's content box. Top wins over bottom, and left over right.
sticky_shift :: proc(frame: ^Frame, parent, port, node: ^Node) -> (shift: [2]f32) {
	box := node.box
	view := inset_rect(port.box, stroke_inset(port))
	if node.percents != 0 {
		percents := &frame.percents[node.percents - 1]
		insets := percents.inset_px + percents.inset * [4]f32{view.h, view.w, view.h, view.w}
		node.y, node.right, node.bottom, node.x = expand_values(insets)
	}

	block := inset_rect(parent.box, stroke_inset(parent))
	block = inset_rect(block, parent.padding)
	lowest := block.y + block.h - box.h - node.margin[2]
	highest := block.y + node.margin[0]
	rightmost := block.x + block.w - box.w - node.margin[1]
	leftmost := block.x + node.margin[3]

	if .Bottom in node.anchors {
		target := view.y + view.h - node.bottom - box.h
		shift.y = clamp(target - box.y, min(highest - box.y, 0), 0)
	}
	if .Top in node.anchors {
		target := view.y + node.y
		if box.y + shift.y < target {
			shift.y = clamp(target - box.y, shift.y, max(lowest - box.y, shift.y))
		}
	}

	if .Right in node.anchors {
		target := view.x + view.w - node.right - box.w
		shift.x = clamp(target - box.x, min(leftmost - box.x, 0), 0)
	}
	if .Left in node.anchors {
		target := view.x + node.x
		if box.x + shift.x < target {
			shift.x = clamp(target - box.x, shift.x, max(rightmost - box.x, shift.x))
		}
	}

	return shift
}

// The padding box of a fixed node's containing block, which places and sizes it; the frame's box
// when that is the root.
fixed_area :: proc(frame: ^Frame, node: ^Node) -> Rect {
	anchor := &frame.nodes[node.anchor]
	if node.anchor == 0 do return anchor.box
	return inset_rect(anchor.box, stroke_inset(anchor))
}

// Each fixed node's containing block: its nearest holds_fixed ancestor, or the root.
link_fixed :: proc(frame: ^Frame) {
	for &node in frame.nodes {
		if !node.fixed do continue

		node.anchor = node.parent
		for node.anchor > 0 && !frame.nodes[node.anchor].holds_fixed {
			node.anchor = frame.nodes[node.anchor].parent
		}
	}
}

// Fixed nodes paint past the clips between them and their containing block: their bounds join
// those of every node up to it, and past it up to the first clip.
fixed_bounds :: proc(frame: ^Frame) {
	for &node, node_idx in frame.nodes {
		if !node.fixed || node_idx == 0 do continue

		reach := node.bounds
		for ancestor_idx := int(node.parent);;
		    ancestor_idx = int(frame.nodes[ancestor_idx].parent) {
			ancestor := &frame.nodes[ancestor_idx]
			past_anchor := ancestor_idx <= int(node.anchor)
			if past_anchor && ancestor.clip do break

			if warp := warp_of(frame, ancestor); warp != nil {
				warp.flat_bounds = rect_join(warp.flat_bounds, reach)
				ok: bool
				reach, ok = warp_rect(warp.plane, reach)
				if !ok || warp.hidden do break
			}
			ancestor.bounds = rect_join(ancestor.bounds, reach)
			if ancestor_idx == 0 do break
		}
	}
}

// Height of a row item in a line `line_h` tall: stretched unless it has a fixed height or auto
// cross margins, as in CSS; height: 100% (fill) ignores its margins.
cross_h :: proc(child: ^Node, child_align: Align, line_h: f32) -> f32 {
	switch {
	case child.h_mode == .Fill:
		return clamp_h(child, line_h)
	case child_align == .Stretch &&
	     child.h_mode != .Fixed &&
	     child.percent_h == 0 &&
	     auto_margins_y(child) == 0:
		return clamp_h(child, max(line_h - margin_y(child), 0))
	}

	return preferred_h(child)
}

// Like CSS, content that overflows spills past both edges when centered and past the start when
// at the end; the space-* values fall back to the start, as browsers do.
main_start :: proc(
	justify: Justify,
	safe: bool,
	free: f32,
	count: int,
	gap: f32,
) -> (
	start, spacing: f32,
) {
	if safe && free < 0 do return 0, gap

	space := max(free, 0)
	switch justify {
	case .Start:
		return 0, gap

	case .Center:
		return layout_px(free * 0.5), gap

	case .End:
		return free, gap

	case .Space_Between:
		if count > 1 {
			return 0, gap + layout_px(space / f32(count - 1))
		}

	case .Space_Around:
		if count > 0 {
			slot := layout_px(space / f32(count))
			return layout_px(slot * 0.5), gap + slot
		}

	case .Space_Evenly:
		slot := layout_px(space / f32(count + 1))
		return slot, gap + slot
	}

	return 0, gap
}

// One line of a wrapping row from line_start: where the next starts, its items' outer width with
// gaps, its height (baseline-aligned items included), and its item and auto margin counts.
wrap_line :: proc(
	frame: ^Frame,
	node_idx, line_start: int,
	inner_w: f32,
) -> (
	line_end: int,
	line_w, line_h: f32,
	items, autos: int,
) {
	node := &frame.nodes[node_idx]
	end := int(node.end)
	gap := node.gap
	ascent, descent: f32

	for line_end = line_start; line_end < end; line_end = int(frame.nodes[line_end].end) {
		child := &frame.nodes[line_end]
		if child.absolute do continue

		child_w := child.box.w + margin_x(child)
		if items > 0 && line_w + gap + child_w > inner_w + 0.01 {
			break
		}

		item_gap: f32 = 0
		if items > 0 do item_gap = gap

		line_w += item_gap + child_w
		child_h := preferred_h(child) + margin_y(child)
		line_h = max(line_h, child_h)

		node = &frame.nodes[node_idx]
		if self_align(node, child) == .Baseline {
			child_ascent := child.margin[0] + item_ascent(frame, line_end)
			ascent = max(ascent, child_ascent)
			descent = max(descent, child_h - child_ascent)
		}

		autos += auto_margins_x(child)
		items += 1
	}

	return line_end, line_w, max(line_h, ascent + descent), items, autos
}

// Places a wrapping row's lines in its content box, which align-content spreads them over; without
// it (CSS normal), they stretch to share the free height.
place_wrapped :: proc(frame: ^Frame, node_idx: int, content_x, content_y, inner_w, inner_h: f32) {
	node := &frame.nodes[node_idx]
	end := int(node.end)

	total: f32
	lines := 0
	for line_start := node_idx + 1; line_start < end; {
		line_end, _, line_h, _, _ := wrap_line(frame, node_idx, line_start, inner_w)
		total += line_h
		lines += 1
		line_start = line_end
	}

	node = &frame.nodes[node_idx]
	free := inner_h - total - f32(max(lines - 1, 0)) * node.row_gap
	stretch: f32
	line_y, spacing := content_y, node.row_gap
	if node.align_content_set {
		start: f32
		start, spacing = main_start(node.align_content, node.safe_lines, free, lines, node.row_gap)
		line_y += start
	} else if free > 0 && lines > 0 {
		stretch = free / f32(lines)
	}

	for line_start := node_idx + 1; line_start < end; {
		line_end, line_w, line_h, items, autos := wrap_line(frame, node_idx, line_start, inner_w)
		line_h += stretch

		node = &frame.nodes[node_idx]
		share, rest := auto_share(inner_w - line_w, autos)
		start, item_spacing := main_start(node.justify, node.safe_main, rest, items, node.gap)
		item_x := content_x + start

		for item_idx := line_start;
		    item_idx < line_end;
		    item_idx = int(frame.nodes[item_idx].end) {
			child := &frame.nodes[item_idx]
			if child.absolute do continue

			child_align := self_align(node, child)
			child_h := preferred_h(child)
			if child_align == .Stretch && child.h_mode != .Fixed && auto_margins_y(child) == 0 {
				child_h = clamp_h(child, max(line_h - margin_y(child), 0))
			}

			child_w := child.box.w
			item_x += margin_at(child, 3, share)
			after := margin_at(child, 1, share)

			child_y :=
				line_y +
				align_in(child, false, child_align, line_h, child_h, self_safe(node, child))
			place(frame, item_idx, item_x, child_y, child_h)
			node = &frame.nodes[node_idx]
			item_x += child_w + after + item_spacing
		}

		align_baselines(frame, node_idx, line_start, line_end)
		line_y += line_h + spacing
		line_start = line_end
	}
}

// column_line is one line of a wrapping column from line_start: where the next starts, and the
// widest of its items.
column_line :: proc(
	frame: ^Frame,
	node_idx, line_start: int,
	inner_h: f32,
) -> (
	line_end: int,
	line_w: f32,
) {
	node := &frame.nodes[node_idx]
	line_h: f32
	items := 0
	for line_end = line_start;
	    line_end < int(node.end);
	    line_end = int(frame.nodes[line_end].end) {
		child := &frame.nodes[line_end]
		if !in_flow(node, child) do continue

		child_h := flex_clamp(child, flex_basis(child, false), false) + margin_y(child)
		if items > 0 do child_h += node.gap
		if items > 0 && line_h + child_h > inner_h + 0.01 do break

		line_h += child_h
		line_w = max(line_w, child.box.w + margin_x(child))
		items += 1
	}

	return line_end, line_w
}

// place_columns places a wrapping column's lines side by side in its content box, as place_wrapped
// does a row's. row_gap is the gap between them.
place_columns :: proc(frame: ^Frame, node_idx: int, content_x, content_y, inner_w, inner_h: f32) {
	node := &frame.nodes[node_idx]
	end := int(node.end)
	total: f32
	lines := 0
	for line_start := node_idx + 1; line_start < end; {
		line_end, line_w := column_line(frame, node_idx, line_start, inner_h)
		total += line_w
		lines += 1
		line_start = line_end
	}

	free := inner_w - total - f32(max(lines - 1, 0)) * node.row_gap
	stretch: f32
	line_x := content_x
	spacing := node.row_gap
	if node.align_content_set {
		start: f32
		start, spacing = main_start(node.align_content, node.safe_lines, free, lines, node.row_gap)
		line_x += start
	} else if free > 0 && lines > 0 {
		stretch = free / f32(lines)
	}

	for line_start := node_idx + 1; line_start < end; {
		line_end, line_w := column_line(frame, node_idx, line_start, inner_h)
		line_w += stretch
		resolve_line(frame, node_idx, line_start, line_end, inner_h, false)
		node = &frame.nodes[node_idx]

		used: f32
		items := 0
		autos := 0
		for item_idx := line_start;
		    item_idx < line_end;
		    item_idx = int(frame.nodes[item_idx].end) {
			child := &frame.nodes[item_idx]
			if !in_flow(node, child) do continue

			used += child.box.h + margin_y(child)
			autos += auto_margins_y(child)
			items += 1
		}

		free_h := inner_h - used - f32(max(items - 1, 0)) * node.gap
		share, rest := auto_share(free_h, autos)
		start, item_spacing := main_start(node.justify, node.safe_main, rest, items, node.gap)
		item_y := content_y + start

		for item_idx := line_start;
		    item_idx < line_end;
		    item_idx = int(frame.nodes[item_idx].end) {
			child := &frame.nodes[item_idx]
			if !in_flow(node, child) do continue

			align := self_align(node, child)
			child_h := child.box.h
			stretches := align == .Stretch && child.w_mode == .Hug && auto_margins_x(child) == 0
			if stretches && child.natural.x == 0 {
				child_w := clamp_w(child, max(line_w - margin_x(child), 0))
				if child_w != child.box.w {
					resolve_w(frame, item_idx, child_w)
					measure_h(frame, item_idx)
					node = &frame.nodes[node_idx]
					child = &frame.nodes[item_idx]
				}
			}

			item_y += margin_at(child, 0, share)
			after := margin_at(child, 2, share)
			child_x :=
				line_x + align_in(child, true, align, line_w, child.box.w, self_safe(node, child))
			place(frame, item_idx, child_x, item_y, child_h)
			node = &frame.nodes[node_idx]
			item_y += child_h + after + item_spacing
		}

		line_x += line_w + spacing
		line_start = line_end
	}
}

// CSS baseline alignment: items placed at the cross start move down so their first baselines line
// up with the one furthest below its top. Siblings from first up to end.
align_baselines :: proc(frame: ^Frame, node_idx, first, end: int) {
	node := &frame.nodes[node_idx]
	baseline: f32
	found := false

	for child_idx := first; child_idx < end; child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if in_flow(node, child) && self_align(node, child) == .Baseline {
			baseline = max(baseline, child.margin[0] + placed_ascent(frame, child_idx))
			found = true
		}
	}

	if !found do return

	for child_idx := first; child_idx < end; child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if in_flow(node, child) && self_align(node, child) == .Baseline {
			shift := baseline - child.margin[0] - placed_ascent(frame, child_idx)
			for i in child_idx ..< int(child.end) {
				frame.nodes[i].box.y += shift
			}
		}
	}
}

// The child whose first baseline is a box's (CSS flex container baselines): a row's first
// baseline-aligned item, else the first item. -1 when it has no items.
baseline_child :: proc(frame: ^Frame, node_idx: int) -> int {
	node := &frame.nodes[node_idx]
	if node.kind != .Box || (node.layout == .None && node.table != .Row) {
		return -1
	}

	first := -1
	for child_idx := node_idx + 1;
	    child_idx < int(node.end);
	    child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if !in_flow(node, child) do continue

		if node.layout == .Row && self_align(node, child) == .Baseline {
			return child_idx
		}

		// The items of a reversed column start from its bottom.
		from_end := node.reversed && node.layout == .Column
		if first < 0 || from_end do first = child_idx
	}

	return first
}

// Distance from a node's top to its first baseline, before it is placed: a box's items are
// assumed where a box as tall as its content puts them. Nodes without text use their bottom edge.
item_ascent :: proc(frame: ^Frame, node_idx: int) -> f32 {
	node := &frame.nodes[node_idx]
	if node.kind == .Text {
		text_info := text_of(frame, node)
		if text_info.line_count > 0 {
			return frame.lines[text_info.line_first].baseline
		}

		return preferred_h(node)
	}

	baseline_idx := baseline_child(frame, node_idx)
	if baseline_idx < 0 do return preferred_h(node)

	child := &frame.nodes[baseline_idx]
	if node.layout == .Table {
		return(
			node.padding[0] +
			table_spacing(frame, node_idx)[1] +
			item_ascent(frame, baseline_idx) \
		)
	}
	if node.table == .Row do return item_ascent(frame, baseline_idx)
	if node.layout == .Grid {
		return node.padding[0] + child.margin[0] + item_ascent(frame, baseline_idx)
	}

	if node.layout != .Row {
		// Free height moves the first item down as place does, unless a fill item takes it.
		count := 0
		free := preferred_h(node) - node.content_h

		for item_idx := node_idx + 1;
		    item_idx < int(node.end);
		    item_idx = int(frame.nodes[item_idx].end) {
			item := &frame.nodes[item_idx]
			if in_flow(node, item) {
				count += 1
				if item.h_mode == .Fill {
					free = 0
				}
			}
		}

		start, _ := main_start(node.justify, node.safe_main, free, count, node.gap)
		return node.padding[0] + start + child.margin[0] + item_ascent(frame, baseline_idx)
	}

	child_align := self_align(node, child)
	if child_align == .Baseline {
		// The row's tallest ascent among its baseline items, which share one baseline.
		baseline: f32
		for item_idx := node_idx + 1;
		    item_idx < int(node.end);
		    item_idx = int(frame.nodes[item_idx].end) {
			item := &frame.nodes[item_idx]
			if in_flow(node, item) && self_align(node, item) == .Baseline {
				baseline = max(baseline, item.margin[0] + item_ascent(frame, item_idx))
			}
		}

		return node.padding[0] + baseline
	}

	inner := preferred_h(node) - node.padding[0] - node.padding[2]
	child_offset := align_in(child, false, child_align, inner, preferred_h(child))
	return node.padding[0] + child_offset + item_ascent(frame, baseline_idx)
}

// Distance from a placed node's top to its first baseline, or its bottom edge without one.
placed_ascent :: proc(frame: ^Frame, node_idx: int) -> f32 {
	node := &frame.nodes[node_idx]
	if node.kind == .Text {
		text_info := text_of(frame, node)
		if text_info.line_count > 0 {
			return frame.lines[text_info.line_first].baseline
		}

		return node.box.h
	}

	baseline_idx := baseline_child(frame, node_idx)
	if baseline_idx < 0 do return node.box.h

	child := &frame.nodes[baseline_idx]
	return child.box.y - node.box.y + placed_ascent(frame, baseline_idx)
}

Atom_Width :: enum {
	Max, // max-content contribution
	Min, // min-content contribution
	Laid, // as resolve_atoms sized it
}

// text_atoms sets the text scratch's atoms to the atomic inlines of a text, its children, each at the
// U+FFFC that stands for it, in order.
text_atoms :: proc(frame: ^Frame, node_idx: int, width: Atom_Width) {
	atoms := &text_scratch_here().atoms
	clear(atoms)

	node := &frame.nodes[node_idx]
	end := int(node.end)
	if end == node_idx + 1 do return

	text := str_get(frame, text_of(frame, node).text)
	child_idx := node_idx + 1
	offset := 0
	for child_idx < end {
		at := strings.index(text[offset:], "\uFFFC")
		if at < 0 do break

		child := &frame.nodes[child_idx]
		atom := Atom {
			offset = offset + at,
			node   = child_idx,
			margin = {child.margin[3], child.margin[0]},
			align  = child.inline_align,
			shift  = child.valign_shift,
		}
		switch width {
		case .Max:
			atom.w = preferred_w(child) + margin_x(child)
		case .Min:
			atom.w = min_contribution(child) + margin_x(child)
		case .Laid:
			atom.w = child.box.w + margin_x(child)
			atom.h = child.box.h + margin_y(child)
			atom.ascent = child.margin[0] + atom_baseline(frame, child_idx)
		}
		append(atoms, atom)

		offset += at + len("\uFFFC")
		child_idx = int(child.end)
	}
}

// resolve_atoms sizes the atomic inlines of a text box_w wide, as CSS sizes inline-blocks and
// replaced elements, and lays them out where they start, for their baselines.
resolve_atoms :: proc(frame: ^Frame, node_idx: int, box_w: f32) {
	if int(frame.nodes[node_idx].end) == node_idx + 1 do return

	holder_idx := int(frame.nodes[node_idx].parent)
	holder_h, holder_known := known_h(frame, holder_idx)
	holder_h = max(holder_h - padding_main(&frame.nodes[holder_idx], false), 0)

	for child_idx := node_idx + 1;
	    child_idx < int(frame.nodes[node_idx].end);
	    child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if child.inline_box > 0 do break

		percents_resolve_w(frame, child_idx, box_w)
		percents_resolve_h(frame, child_idx, holder_h, holder_known)
		// An image without a size takes it from the limits of its height too.
		if child.natural.x > 0 && child.percents != 0 && child.w_mode == .Hug {
			child.content_w = natural_w(frame, child_idx)
		}
		if child.percent_w > 0 {
			child.w = percent_size(frame, child, true, box_w)
			child.w_mode = .Fixed
		}
		if child.percent_max_w > 0 {
			child.max_w = max(child.percent_max_w * box_w + child.offset_max_w, 0)
		}
		if child.percent_min_w > 0 {
			child.min_w = max(child.percent_min_w * box_w + child.offset_min_w, 0)
			child.min_w_set = true
		}
		if child.percent_h > 0 {
			child.h_mode = .Hug
			if h, known := known_h(frame, child_idx); known {
				child.h = h
				child.h_mode = .Fixed
			}
		}

		child_w: f32
		switch child.w_mode {
		case .Fixed:
			child_w = preferred_w(child)
		case .Fill:
			child_w = box_w - margin_x(child)
		case .Hug:
			// Shrink-to-fit: min(max-content, max(min-content, available)).
			avail := box_w - margin_x(child)
			child_w = preferred_w(child)
			if !child.max_content_w do child_w = min(child_w, max(avail, min_contribution(child)))
		}

		resolve_w(frame, child_idx, child_w)
		measure_h(frame, child_idx)
		child = &frame.nodes[child_idx]
		place(frame, child_idx, 0, 0, preferred_h(child))
	}
}

// atom_baseline is the distance from an atomic inline's top to its baseline: an inline-block's
// last line's, a flex or grid container's first, and else, or for an inline-block that scrolls,
// its bottom margin edge.
atom_baseline :: proc(frame: ^Frame, node_idx: int) -> f32 {
	node := &frame.nodes[node_idx]
	bottom := node.box.h + node.margin[2]

	#partial switch node.kind {
	case .Text:
		if ascent, ok := last_baseline(frame, node_idx); ok do return ascent
	case .Box:
		if node.inline_block {
			if node.scroller do return bottom
			if ascent, ok := last_baseline(frame, node_idx); ok do return ascent
		} else if baseline_child(frame, node_idx) >= 0 {
			// An item without a baseline takes its bottom edge.
			return placed_ascent(frame, node_idx)
		}
	}

	return bottom
}

// Distance from a placed node's top to its last baseline: a text's last line's, a block's last
// child's with one; ok is false without one.
last_baseline :: proc(frame: ^Frame, node_idx: int) -> (ascent: f32, ok: bool) {
	node := &frame.nodes[node_idx]
	if node.kind == .Text {
		text_info := text_of(frame, node)
		if text_info.line_count == 0 do return 0, false
		return frame.lines[text_info.line_first + text_info.line_count - 1].baseline, true
	}

	if node.kind != .Box || node.layout != .Column do return first_baseline(frame, node_idx)

	for child_idx := node_idx + 1;
	    child_idx < int(node.end);
	    child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if !in_flow(node, child) do continue

		if inner, has := last_baseline(frame, child_idx); has {
			ascent = child.box.y - node.box.y + inner
			ok = true
		}
	}

	return ascent, ok
}

// Distance from a placed node's top to its first baseline; ok is false without one.
first_baseline :: proc(frame: ^Frame, node_idx: int) -> (ascent: f32, ok: bool) {
	node := &frame.nodes[node_idx]
	if node.kind == .Text {
		text_info := text_of(frame, node)
		if text_info.line_count == 0 do return 0, false
		return frame.lines[text_info.line_first].baseline, true
	}

	baseline_idx := baseline_child(frame, node_idx)
	if baseline_idx < 0 do return 0, false

	child := &frame.nodes[baseline_idx]
	inner := first_baseline(frame, baseline_idx) or_return
	return child.box.y - node.box.y + inner, true
}

// Painted area of each subtree, used to cull whole subtrees against the viewport, in its parent's
// paint space. Also sets each node's paint transform from its ancestors' (lead), and its Warp when
// its transform has perspective.
compute_bounds :: proc(
	frame: ^Frame,
	node_idx, parent_idx: int,
	lead: Xform,
	above: u32,
) -> (
	bounds: Rect,
) {
	node := &frame.nodes[node_idx]
	node.xform = lead
	node.warp_index = 0
	node.projection_index = above

	if node.transform_count > 0 {
		parent := &frame.nodes[parent_idx] if node_idx > 0 else nil
		plane, kind := node_plane(frame, node, parent, lead)
		switch kind {
		case .Affine:
			node.xform = mat3_xform(plane)
		case .Warped, .Hidden:
			projection := plane
			if above != 0 do projection = frame.warps[above - 1].projection * plane
			inverse, _ := mat3_inverse(projection)
			warp := Warp {
				plane      = plane,
				projection = projection,
				inverse    = inverse,
				above      = above,
				hidden     = kind == .Hidden,
			}
			append(&frame.warps, warp)
			node.warp_index = u32(len(frame.warps))
			node.projection_index = node.warp_index
		}
	}

	bounds = node.box
	if node.stroke_width > 0 && node.stroke_align != .Inside {
		stroke_reach := node.stroke_width * 0.5
		if node.stroke_align == .Outside do stroke_reach = node.stroke_width

		bounds = rect_expand(bounds, stroke_reach)
	}
	if node.outline_width > 0 {
		bounds = rect_expand(bounds, max(node.outline_offset + node.outline_width, 0))
	}

	for shadow in frame.shadows[node.shadow_first:][:node.shadow_count] {
		if shadow.inset do continue

		shadow_rect := Rect{node.box.x + shadow.x, node.box.y + shadow.y, node.box.w, node.box.h}
		shadow_bounds := rect_expand(shadow_rect, shadow.spread + shadow.blur * 1.5)
		bounds = rect_union(bounds, shadow_bounds)
	}

	if node.kind == .Text {
		text_info := text_of(frame, node)
		shadows := frame.shadows[text_info.shadow_first:][:text_info.shadow_count]
		stroke_reach := text_info.stroke_width / 2
		for span in frame.spans[text_info.span_first:][:text_info.span_count] {
			stroke_reach = max(stroke_reach, span.stroke_width / 2)
		}
		for line in frame.lines[text_info.line_first:][:text_info.line_count] {
			line_rect := Rect{node.box.x + line.x, node.box.y + line.y, line.w, line.h}
			line_rect = rect_expand(line_rect, stroke_reach)
			bounds = rect_union(bounds, line_rect)
			for shadow in shadows {
				shadow_rect := Rect {
					line_rect.x + shadow.x,
					line_rect.y + shadow.y,
					line_rect.w,
					line_rect.h,
				}
				bounds = rect_union(bounds, rect_expand(shadow_rect, shadow.blur * 1.5))
			}
		}
		bounds = rect_union(bounds, inline_boxes_bounds(frame, node))
	}

	bounds = xform_rect(node.xform, bounds)
	end := int(node.end)
	clip := node.clip && node.clip_axis == .Both

	// Area children may paint without touching the stroke.
	inner := xform_rect(node.xform, inset_rect(node.box, stroke_inset(node)))
	box := xform_rect(node.xform, node.box)
	children_lead := node.xform
	children_above := node.projection_index
	child_crosses_stroke := false

	for child_idx := node_idx + 1; child_idx < end; child_idx = int(frame.nodes[child_idx].end) {
		child_bounds := compute_bounds(frame, child_idx, node_idx, children_lead, children_above)
		// Fixed nodes join their ancestors' bounds afterwards, past their clips (fixed_bounds).
		if frame.nodes[child_idx].fixed do continue
		if !clip do bounds = rect_union(bounds, child_bounds)

		child_visible := child_bounds.w > 0 && child_bounds.h > 0
		if child_visible && !rect_inside(child_bounds, inner) {
			child_crosses_stroke = true
		}
	}

	if clip do bounds = rect_union(bounds, box)

	node = &frame.nodes[node_idx]
	if effect := effect_of(frame, node); effect != nil {
		scale := max(abs(node.xform.scale), abs(node.xform.scale_y), 1e-6)
		bounds = rect_grow(bounds, effect_reach(effect) * scale)
	}
	node.late_stroke = clip && child_crosses_stroke && node.stroke_width > 0
	// An outline goes over what the box holds.
	if node.stroke_align != .Inside && node.stroke_width > 0 do node.late_stroke = true

	if warp := warp_of(frame, node); warp != nil {
		warp.flat_bounds = bounds
		bounds = {}
		if !warp.hidden do bounds, _ = warp_rect(warp.plane, warp.flat_bounds)
	}
	node.bounds = bounds

	return
}

// Both, where either may be empty.
rect_join :: proc(a, b: Rect) -> Rect {
	if a.w <= 0 && a.h <= 0 do return b
	return rect_union(a, b)
}

// transform-origin in frame units.
node_origin :: proc(node: ^Node) -> (x, y: f32) {
	offset_x := node.origin[0]
	if 0 in node.origin_percent {
		offset_x = node.origin[0] * node.box.w
	}

	offset_y := node.origin[1]
	if 1 in node.origin_percent {
		offset_y = node.origin[1] * node.box.h
	}

	return node.box.x + offset_x, node.box.y + offset_y
}

// Quarter turns land exactly on the axes.
snap_unit :: #force_inline proc(value: f32) -> f32 {
	if abs(value) < 1e-6 do return 0

	return value
}

rect_inside :: #force_inline proc(a, outer: Rect) -> bool {
	return(
		a.x >= outer.x - 0.01 &&
		a.y >= outer.y - 0.01 &&
		a.x + a.w <= outer.x + outer.w + 0.01 &&
		a.y + a.h <= outer.y + outer.h + 0.01 \
	)
}

rect_expand :: #force_inline proc(rect: Rect, amount: f32) -> Rect {
	return {rect.x - amount, rect.y - amount, rect.w + 2 * amount, rect.h + 2 * amount}
}

rect_union :: proc(a, b: Rect) -> Rect {
	if b.w <= 0 && b.h <= 0 {
		return a
	}

	x0 := min(a.x, b.x)
	y0 := min(a.y, b.y)
	x1 := max(a.x + a.w, b.x + b.w)
	y1 := max(a.y + a.h, b.y + b.h)

	return {x0, y0, x1 - x0, y1 - y0}
}

rect_contains :: #force_inline proc(rect: Rect, point: [2]f32) -> bool {
	return(
		point.x >= rect.x &&
		point.y >= rect.y &&
		point.x < rect.x + rect.w &&
		point.y < rect.y + rect.h \
	)
}

// CSS paint order: a stacking context paints its box, its negative z-index members, its in-flow
// children, its positioned ones with z-index auto or 0, then its positive z-index members, z
// ascending and in document order within each. Members are the z-index descendants reached
// through boxes that are no stacking context, so they leave their parent's subtree; positioned
// ones likewise leave boxes that are not positioned. Positioned are nodes with a CSS position,
// boxes holding absolute ones, which get_html writes as position: relative, and transformed,
// translucent or filtered nodes, which CSS paints as positioned ones. A node's paint_span counts
// the positions its own painting takes: itself, the descendants painted with it and, for a
// stacking context, its members.
paint_order :: proc(frame: ^Frame) {
	clear(&frame.paint)
	clear(&frame.paint_pos)

	reorder := false
	for &node in frame.nodes {
		moved := node.transform_count > 0 || node.opacity < 0.999 || node.effect_index != 0
		stacked := node.isolate || node.perspective > 0
		if node.z_set || node.absolute || node.positioned || moved || stacked {
			reorder = true
		}
	}
	for node_idx := 0; node_idx < len(frame.nodes) && !reorder; node_idx += 1 {
		reorder = flow_overlaps(frame, node_idx)
	}

	if !reorder do return

	resize(&frame.paint, len(frame.nodes))
	resize(&frame.paint_pos, len(frame.nodes))
	paint_place(frame, 0, 0)

	for painted_node, position in frame.paint {
		if int(painted_node) != position do return
	}

	clear(&frame.paint)
	clear(&frame.paint_pos)
}

stacking_context :: proc(frame: ^Frame, node_idx: int) -> bool {
	node := &frame.nodes[node_idx]
	return(
		node_idx == 0 ||
		node.z_set ||
		node.isolate ||
		node.fixed ||
		node.sticky ||
		node.opacity < 0.999 ||
		node.transform_count > 0 ||
		node.perspective > 0 ||
		filtered(frame, node) \
	)
}

filtered :: proc(frame: ^Frame, node: ^Node) -> bool {
	effect := effect_of(frame, node)
	if effect == nil do return false

	return effect_layered(effect) || effect.backdrop_count > 0
}

z_member :: #force_inline proc(node: ^Node) -> bool {
	return node.z_set && node.z != 0
}

stacking_members :: proc(frame: ^Frame, node_idx: int, members: ^[dynamic]int) {
	for child_idx := node_idx + 1;
	    child_idx < int(frame.nodes[node_idx].end);
	    child_idx = int(frame.nodes[child_idx].end) {
		if z_member(&frame.nodes[child_idx]) {
			append(members, child_idx)
		} else if !stacking_context(frame, child_idx) {
			stacking_members(frame, child_idx, members)
		}
	}
}

// flow_overlaps tells whether what a block container holds reaches over a later block, so painting
// each block whole would put its text under the next one's background.
flow_overlaps :: proc(frame: ^Frame, node_idx: int) -> bool {
	node := &frame.nodes[node_idx]
	if !node.flow do return false

	reach := min(f32)
	for child_idx := node_idx + 1;
	    child_idx < int(node.end);
	    child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if child.marker != .None || !in_flow(node, child) do continue
		if child.bounds.y < reach - 0.01 do return true

		reach = max(reach, child.bounds.y + child.bounds.h)
	}

	return false
}

// flow_box tells whether a block's background paints with its container's other blocks, before
// the text of any of them. What clips, a table or a picture paints whole, with the text.
flow_box :: proc(node: ^Node) -> bool {
	if node.marker != .None do return false

	return node.kind == .Rect || (node.kind == .Box && !node.clip && node.layout != .Table)
}

// flow_clip tells whether a block that clips holds no text, so it paints whole with its
// container's other blocks.
flow_clip :: proc(frame: ^Frame, node_idx: int) -> bool {
	node := &frame.nodes[node_idx]
	if node.kind != .Box || !node.clip || node.layout == .Table || node.marker != .None {
		return false
	}

	for &inner in frame.nodes[node_idx + 1:node.end] {
		if inner.kind == .Text do return false
	}

	return true
}

// paint_flow_boxes places the blocks of a block container, without their text, and returns how
// many positions that takes.
paint_flow_boxes :: proc(frame: ^Frame, node_idx, position: int) -> int {
	at := position
	for child_idx := node_idx + 1;
	    child_idx < int(frame.nodes[node_idx].end);
	    child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if z_member(child) || paint_positioned(frame, child_idx) do continue
		if flow_clip(frame, child_idx) {
			at += paint_place(frame, child_idx, at)
			continue
		}
		if !flow_box(child) do continue

		frame.paint[at] = u32(child_idx)
		frame.paint_pos[child_idx] = u32(at)
		child.paint_span = 1
		at += 1
		if child.flow do at += paint_flow_boxes(frame, child_idx, at)
	}

	return at - position
}

// paint_flow_content places what paint_flow_boxes left out: the text, and what paints whole.
paint_flow_content :: proc(frame: ^Frame, node_idx, position: int) -> int {
	at := position
	for child_idx := node_idx + 1;
	    child_idx < int(frame.nodes[node_idx].end);
	    child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if z_member(child) || paint_positioned(frame, child_idx) do continue
		if flow_clip(frame, child_idx) do continue

		switch {
		case !flow_box(child):
			at += paint_place(frame, child_idx, at)
		case child.flow:
			at += paint_flow_content(frame, child_idx, at)
		case:
			for item_idx := child_idx + 1;
			    item_idx < int(child.end);
			    item_idx = int(frame.nodes[item_idx].end) {
				if z_member(&frame.nodes[item_idx]) || paint_positioned(frame, item_idx) do continue

				at += paint_place(frame, item_idx, at)
			}
		}
	}

	return at - position
}

// Puts the node at `node_idx` and what paints with it in paint order from `position`, and
// returns how many positions that takes.
paint_place :: proc(frame: ^Frame, node_idx, position: int) -> int {
	frame.paint[position] = u32(node_idx)
	frame.paint_pos[node_idx] = u32(position)
	end := int(frame.nodes[node_idx].end)
	at := position + 1

	members := make([dynamic]int, 0, 0, context.temp_allocator)
	if stacking_context(frame, node_idx) {
		stacking_members(frame, node_idx, &members)
		for i in 1 ..< len(members) {
			for j := i; j > 0; j -= 1 {
				previous_z := frame.nodes[members[j - 1]].z
				if previous_z <= frame.nodes[members[j]].z do break

				members[j - 1], members[j] = members[j], members[j - 1]
			}
		}
	}

	for member in members {
		if frame.nodes[member].z < 0 {
			at += paint_place(frame, member, at)
		}
	}

	if flow_overlaps(frame, node_idx) {
		at += paint_flow_boxes(frame, node_idx, at)
		at += paint_flow_content(frame, node_idx, at)
	} else {
		for child_idx := node_idx + 1;
		    child_idx < end;
		    child_idx = int(frame.nodes[child_idx].end) {
			if z_member(&frame.nodes[child_idx]) || paint_positioned(frame, child_idx) do continue

			at += paint_place(frame, child_idx, at)
		}
	}

	if stacking_context(frame, node_idx) || paint_positioned(frame, node_idx) {
		at += paint_lifted(frame, node_idx, at)
	}

	for member in members {
		if frame.nodes[member].z > 0 {
			at += paint_place(frame, member, at)
		}
	}

	frame.nodes[node_idx].paint_span = u32(at - position)
	return at - position
}

// Places the positioned descendants of `node_idx` that no box between paints, in document order.
paint_lifted :: proc(frame: ^Frame, node_idx, position: int) -> int {
	at := position
	for child_idx := node_idx + 1;
	    child_idx < int(frame.nodes[node_idx].end);
	    child_idx = int(frame.nodes[child_idx].end) {
		if z_member(&frame.nodes[child_idx]) do continue

		if paint_positioned(frame, child_idx) {
			at += paint_place(frame, child_idx, at)
		} else if !stacking_context(frame, child_idx) {
			at += paint_lifted(frame, child_idx, at)
		}
	}

	return at - position
}

paint_positioned :: proc(frame: ^Frame, node_idx: int) -> bool {
	node := &frame.nodes[node_idx]
	if node.marker != .None do return false

	// Stacking contexts that are not positioned paint as if they were, with z-index 0.
	moved := node.transform_count > 0 || node.opacity < 0.999
	stacked := node.isolate || node.perspective > 0
	if stacked ||
	   node.absolute ||
	   node.positioned ||
	   node.z_set ||
	   moved ||
	   filtered(frame, node) {
		return true
	}

	for child_idx := node_idx + 1;
	    child_idx < int(node.end);
	    child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if child.absolute && !child.fixed && child.marker == .None {
			return true
		}
	}

	return false
}

// The node painted at `position` of the frame's paint order, and the paint position of `node_idx`.
paint_node :: #force_inline proc(frame: ^Frame, position: int) -> int {
	if len(frame.paint) == len(frame.nodes) {
		return int(frame.paint[position])
	}

	return position
}

paint_span :: #force_inline proc(frame: ^Frame, node_idx: int) -> int {
	if len(frame.paint) == len(frame.nodes) {
		return int(frame.nodes[node_idx].paint_span)
	}

	return int(frame.nodes[node_idx].end) - node_idx
}

paint_index :: #force_inline proc(frame: ^Frame, node_idx: int) -> int {
	if len(frame.paint_pos) == len(frame.nodes) {
		return int(frame.paint_pos[node_idx])
	}

	return node_idx
}

stroke_inset :: proc(node: ^Node) -> [4]f32 {
	if node.collapse do return node.edge_inset
	if node.stroke_width <= 0 do return 0

	switch {
	case node.stroke_sides || node.stroke_align == .Inside:
		return node.stroke_widths
	case node.stroke_align == .Center:
		return node.stroke_widths * 0.5
	}

	return 0
}

inset_rect :: proc(box: Rect, inset: [4]f32) -> Rect {
	return {
		box.x + inset[3],
		box.y + inset[0],
		box.w - inset[1] - inset[3],
		box.h - inset[0] - inset[2],
	}
}

// inset_radii are the corners of a box's edge moved in by `inset`, along each axis on its own: CSS
// makes an ellipse of a round corner between sides of different widths. radii_y is 0 where a
// corner is round.
inset_radii :: proc(radii, radii_y, inset: [4]f32) -> (inner, inner_y: [4]f32) {
	inset_x := [4]f32{inset[3], inset[1], inset[1], inset[3]}
	inset_y := [4]f32{inset[0], inset[0], inset[2], inset[2]}
	for corner in 0 ..< 4 {
		outer_y := radii[corner]
		if radii_y[corner] > 0 do outer_y = radii_y[corner]

		x := radii[corner] - inset_x[corner]
		y := outer_y - inset_y[corner]
		if x <= 0 || y <= 0 do continue

		inner[corner] = x
		if x != y do inner_y[corner] = y
	}

	return inner, inner_y
}
