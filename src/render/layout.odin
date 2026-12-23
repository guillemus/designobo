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
	measure_w(frame, 0)
	root_w := preferred_w(&frame.nodes[0])
	resolve_w(frame, 0, root_w)

	measure_h(frame, 0)
	root_h := preferred_h(&frame.nodes[0])
	place(frame, 0, 0, 0, root_h)
	offset_positioned(frame, 0, 0)
	layout_markers(frame)

	clear(&frame.warps)
	compute_bounds(frame, 0, 0, XFORM_IDENTITY, 0)
	fixed_bounds(frame)
	paint_order(frame)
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

preferred_h :: #force_inline proc(node: ^Node) -> f32 {
	h := node.content_h
	if node.h_mode == .Fixed || (node.h_mode == .Fill && node.h > 0) do h = node.h

	return clamp_h(node, h)
}

self_align :: #force_inline proc(parent, child: ^Node) -> Align {
	if child.align_self == .Auto do return parent.align

	return Align(u8(child.align_self) - 1)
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
align_in :: proc(node: ^Node, horizontal: bool, align: Align, avail, size: f32) -> f32 {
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

measure_w :: proc(frame: ^Frame, node_idx: int) {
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
		node.content_w = node.w
		if node.percent_w > 0 do node.content_w = 0

		node.min_content = node.content_w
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
	if !horizontal do mode, size, content = node.h_mode, node.h, node.content_h

	basis := content
	switch {
	case mode == .Fill || node.basis_set:
		basis = node.basis
		if node.basis_content do basis = content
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
			node.h_mode, node.h, node.content_h, node.min_h, node.max_h
		min_set = node.min_h_set
	}
	if min_set do return min_size

	auto_min: f32
	switch {
	case node.scroller || (node.kind == .Text && node.max_lines > 0):
		auto_min = 0
	case node.kind == .Rect || node.kind == .Image || node.kind == .Svg:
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
	size := preferred_w(node) if horizontal else preferred_h(node)
	basis := flex_clamp(node, flex_basis(node, horizontal), horizontal)
	mode := node.w_mode if horizontal else node.h_mode
	if mode != .Fill do size = min(size, basis)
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

	// Absolute children's percentages are of the padding box. A grid's items' are of their cells,
	// which it resolves once it has sized its tracks.
	inset := stroke_inset(node)
	padding_w := max(node_w - inset[1] - inset[3], 0)
	for child_idx := node_idx + 1; child_idx < end; child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if node.layout == .Grid && in_flow(node, child) do continue

		if child.percent_w > 0 {
			percent_base := padding_w
			if in_flow(node, child) do percent_base = inner
			if child.fixed do percent_base = fixed_area(frame, child).w

			child.w = max(child.percent_w * percent_base + child.offset_w, 0)
			child.w_mode = .Fixed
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
				child_w = absolute_w(child, fixed_area(frame, child).w if child.fixed else node_w)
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
			child_w = absolute_w(child, fixed_area(frame, child).w if child.fixed else node_w)
		case child.w_mode == .Fill:
			child_w = inner
		case self_align(node, child) == .Stretch &&
		     child.w_mode != .Fixed &&
		     auto_margins_x(child) == 0:
			child_w = max(inner - margin_x(child), 0)
		case child.w_mode == .Hug:
			// CSS shrink-to-fit: min(max-content, max(min-content, available)).
			avail := inner - margin_x(child)
			child_w = min(preferred_w(child), max(avail, min_contribution(child)))
		case:
			child_w = preferred_w(child)
		}

		resolve_w(frame, child_idx, child_w)
		node = &frame.nodes[node_idx]
	}
}

// Absolute children are placed against the parent's box (CSS: its padding box, since strokes
// take no space). left + right with a non-fixed width stretches between them.
absolute_w :: proc(child: ^Node, parent_w: f32) -> f32 {
	if child.w_mode == .Fixed do return child.w

	left: f32 = 0
	if .Left in child.anchors do left = child.x

	right: f32 = 0
	if .Right in child.anchors do right = child.right

	avail := max(parent_w - left - right - margin_x(child), 0)

	both_anchors := .Left in child.anchors && .Right in child.anchors
	if both_anchors || child.w_mode == .Fill {
		return avail
	}

	// CSS shrink-to-fit: min(max-content, max(min-content, available)).
	return min(child.content_w, max(avail, child.min_content))
}

absolute_h :: proc(child: ^Node, parent_h: f32) -> f32 {
	if child.h_mode == .Fixed {
		return clamp_h(child, child.h)
	}

	both_anchors := .Top in child.anchors && .Bottom in child.anchors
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
	node := &frame.nodes[node_idx]

	switch node.kind {
	case .Text:
		return // set by layout_text

	case .Rect, .Image, .Svg:
		node.content_h = node.h
		if node.percent_h > 0 && node.h_mode == .Hug {
			node.content_h = 0
		}
		if node.aspect > 0 && node.h_mode == .Hug do node.content_h = node.box.w / node.aspect
		return

	case .Box:
	}

	// A grid item's percentage height is of its cells, known when it is placed.
	own_h := clamp_h(node, node.h)
	known_h := node.h_mode == .Fixed && node.layout != .Grid
	resolve_pct_h(frame, node_idx, own_h, known_h)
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
	if node.aspect > 0 && node.h_mode == .Hug {
		node.content_h = max(node.content_h, node.box.w / node.aspect)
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
		if child.percent_h == 0 do continue

		if known || child.fixed || (placed && child.absolute) {
			inset := stroke_inset(node)
			percent_base := max(h - inset[0] - inset[2], 0)
			if in_flow(node, child) do percent_base = inner
			if child.fixed do percent_base = fixed_area(frame, child).h

			child.h = max(child.percent_h * percent_base + child.offset_h, 0)
			child.h_mode = .Fixed
		} else {
			child.h_mode = .Hug
		}
	}
}

// Whether a box's height is known before its content, so percentages of it resolve: a set
// height, or one its parent stretches it to, which CSS treats as definite (a flex row or grid
// item stretched on the cross axis, an absolute box between top and bottom).
definite_h :: proc(frame: ^Frame, node_idx: int) -> bool {
	node := &frame.nodes[node_idx]
	if node.h_mode != .Hug do return true
	if node_idx == 0 do return false

	parent := &frame.nodes[node.parent]
	if !in_flow(parent, node) {
		return !node.fixed && .Top in node.anchors && .Bottom in node.anchors
	}

	#partial switch parent.layout {
	case .Row, .Grid:
		return self_align(parent, node) == .Stretch && auto_margins_y(node) == 0
	}

	return false
}

cross_offset :: proc(align: Align, avail, size: f32) -> f32 {
	switch align {
	case .Center:
		return (avail - size) * 0.5
	case .End:
		return avail - size
	case .Start, .Stretch, .Baseline:
	}

	return 0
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

	switch node.layout {
	case .None:
	case .Grid:
		grid_place(frame, node_idx, content_x, content_y, inner_w, inner_h)
		node = &frame.nodes[node_idx]

	case .Table:
		table_place(frame, node_idx, content_x, content_y, inner_w, inner_h)
		node = &frame.nodes[node_idx]

	case .Column:
		// A wrapping column (one line here) never shrinks its items; it would wrap them.
		line_h := inner_h
		if node.wrap do line_h = max(inner_h, node.content_h - node.padding[0] - node.padding[2])
		resolve_line(frame, node_idx, node_idx + 1, end, line_h, false)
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
		share, rest := auto_share(free, autos)
		cursor, spacing := main_start(node.justify, rest, count, node.gap)

		for child_idx := node_idx + 1;
		    child_idx < end;
		    child_idx = int(frame.nodes[child_idx].end) {
			child := &frame.nodes[child_idx]
			if !in_flow(node, child) do continue

			child_h := child.box.h
			child_align := self_align(node, child)
			child_x := content_x + align_in(child, true, child_align, inner_w, child.box.w)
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
			cursor, spacing := main_start(node.justify, rest, count, node.gap)

			for child_idx := node_idx + 1;
			    child_idx < end;
			    child_idx = int(frame.nodes[child_idx].end) {
				child := &frame.nodes[child_idx]
				if !in_flow(node, child) do continue

				child_align := self_align(node, child)
				child_h := cross_h(child, child_align, inner_h)
				child_y := content_y + align_in(child, false, child_align, inner_h, child_h)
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

		if !child.fixed && child.anchors & {.Left, .Right} == {} {
			child_x = x + static_start(node, child, true, node.box.w, child.box.w)
		}
		if !child.fixed && child.anchors & {.Top, .Bottom} == {} {
			child_y = y + static_start(node, child, false, h, child_h)
		}

		place(frame, child_idx, child_x, child_y, child_h)
		node = &frame.nodes[node_idx]
	}
}

// CSS static position of an absolute child without insets on an axis, from its parent's border box
// `outer` long: where it would sit as the parent's only item, in its content box, placed by
// justify-content or align-items (a grid's in its padding box).
static_start :: proc(parent, child: ^Node, horizontal: bool, outer, size: f32) -> f32 {
	start_side, end_side := 0, 2
	if horizontal do start_side, end_side = 3, 1

	align := Align.Start
	switch parent.layout {
	case .None, .Table:
		return child.margin[start_side]

	case .Grid:
		align = grid_justify(parent, child) if horizontal else self_align(parent, child)
		inset := stroke_inset(parent)
		avail := outer - inset[start_side] - inset[end_side]
		return inset[start_side] + align_in(child, horizontal, align, avail, size)

	case .Row, .Column:
		if (parent.layout == .Row) == horizontal {
			#partial switch parent.justify {
			case .Center, .Space_Around, .Space_Evenly:
				align = .Center
			case .End:
				align = .End
			}
		} else {
			align = self_align(parent, child)
		}
	}

	avail := outer - parent.padding[start_side] - parent.padding[end_side]
	return parent.padding[start_side] + align_in(child, horizontal, align, avail, size)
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
				shift = sticky_shift(&frame.nodes[node_idx], &frame.nodes[child_port], child)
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
sticky_shift :: proc(parent, port, node: ^Node) -> (shift: [2]f32) {
	box := node.box
	view := inset_rect(port.box, stroke_inset(port))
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
	case child_align == .Stretch && child.h_mode != .Fixed && auto_margins_y(child) == 0:
		return clamp_h(child, max(line_h - margin_y(child), 0))
	}

	return preferred_h(child)
}

// Like CSS, content that overflows spills past both edges when centered and past the start when
// at the end; the space-* values fall back to the start, as browsers do.
main_start :: proc(justify: Justify, free: f32, count: int, gap: f32) -> (start, spacing: f32) {
	space := max(free, 0)
	switch justify {
	case .Start:
		return 0, gap

	case .Center:
		return free * 0.5, gap

	case .End:
		return free, gap

	case .Space_Between:
		if count > 1 {
			return 0, gap + space / f32(count - 1)
		}

	case .Space_Around:
		if count > 0 {
			slot := space / f32(count)
			return slot * 0.5, gap + slot
		}

	case .Space_Evenly:
		slot := space / f32(count + 1)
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
		start, spacing = main_start(node.align_content, free, lines, node.row_gap)
		line_y += start
	} else if free > 0 && lines > 0 {
		stretch = free / f32(lines)
	}

	for line_start := node_idx + 1; line_start < end; {
		line_end, line_w, line_h, items, autos := wrap_line(frame, node_idx, line_start, inner_w)
		line_h += stretch

		node = &frame.nodes[node_idx]
		share, rest := auto_share(inner_w - line_w, autos)
		start, item_spacing := main_start(node.justify, rest, items, node.gap)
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

			child_y := line_y + align_in(child, false, child_align, line_h, child_h)
			place(frame, item_idx, item_x, child_y, child_h)
			node = &frame.nodes[node_idx]
			item_x += child_w + after + item_spacing
		}

		align_baselines(frame, node_idx, line_start, line_end)
		line_y += line_h + spacing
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
	if node.kind != .Box || node.layout == .None {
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

		if first < 0 do first = child_idx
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

		start, _ := main_start(node.justify, free, count, node.gap)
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
	for child_idx := node_idx + 1;
	    child_idx < int(frame.nodes[node_idx].end);
	    child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if child.percent_w > 0 {
			child.w = max(child.percent_w * box_w + child.offset_w, 0)
			child.w_mode = .Fixed
		}
		if child.percent_max_w > 0 {
			child.max_w = max(child.percent_max_w * box_w + child.offset_max_w, 0)
		}
		if child.percent_min_w > 0 {
			child.min_w = max(child.percent_min_w * box_w + child.offset_min_w, 0)
			child.min_w_set = true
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
			child_w = min(preferred_w(child), max(avail, min_contribution(child)))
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

	for shadow in frame.shadows[node.shadow_first:][:node.shadow_count] {
		if shadow.inset do continue

		shadow_rect := Rect{node.box.x + shadow.x, node.box.y + shadow.y, node.box.w, node.box.h}
		shadow_bounds := rect_expand(shadow_rect, shadow.spread + shadow.blur * 1.5)
		bounds = rect_union(bounds, shadow_bounds)
	}

	if node.kind == .Text {
		text_info := text_of(frame, node)
		shadows := frame.shadows[text_info.shadow_first:][:text_info.shadow_count]
		for line in frame.lines[text_info.line_first:][:text_info.line_count] {
			line_rect := Rect{node.box.x + line.x, node.box.y + line.y, line.w, line.h}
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
	}

	bounds = xform_rect(node.xform, bounds)
	end := int(node.end)
	clip := node.clip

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

	for child_idx := node_idx + 1; child_idx < end; child_idx = int(frame.nodes[child_idx].end) {
		if z_member(&frame.nodes[child_idx]) || paint_positioned(frame, child_idx) do continue

		at += paint_place(frame, child_idx, at)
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

inset_radii_y :: proc(radii_y: [4]f32, inset: [4]f32) -> [4]f32 {
	insets := [4]f32{inset[0], inset[0], inset[2], inset[2]}
	out: [4]f32
	for corner in 0 ..< 4 {
		if radii_y[corner] > 0 {
			out[corner] = max(radii_y[corner] - insets[corner], 0.001)
		}
	}

	return out
}

inset_radii :: proc(radii: [4]f32, inset: [4]f32) -> [4]f32 {
	return {
		max(radii[0] - min(inset[0], inset[3]), 0),
		max(radii[1] - min(inset[0], inset[1]), 0),
		max(radii[2] - min(inset[2], inset[1]), 0),
		max(radii[3] - min(inset[2], inset[3]), 0),
	}
}
