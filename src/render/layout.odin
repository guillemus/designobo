package renderer

import "core:math"

// Flexbox-like layout in four passes over the pre-order node array, like Clay/Yoga-lite:
//   1. max-content widths bottom-up (text measured unwrapped)
//   2. final widths top-down (fill shares free space, hug text shrinks to fit), then text wraps
//   3. content heights bottom-up (wrapped text height feeds hug parents)
//   4. final heights and positions top-down
// Children of a box are visited as: c = i + 1; c < end; c = nodes[c].end.
// Sizes are border-box sizes; strokes are paint only and take no layout space.

layout_frame :: proc(fr: ^Frame) {
	fr.text_pending = false
	clear(&fr.glyphs)
	clear(&fr.lines)
	clear(&fr.decos)
	clear(&fr.grid)

	if len(fr.nodes) == 0 {
		return
	}

	measure_w(fr, 0)
	resolve_w(fr, 0, pref_w(&fr.nodes[0]))
	measure_h(fr, 0)
	place(fr, 0, 0, 0, pref_h(&fr.nodes[0]))
	compute_bounds(fr, 0, XFORM_IDENTITY)
	paint_order(fr)
}

in_flow :: #force_inline proc(parent: ^Node, child: ^Node) -> bool {
	return parent.layout != .None && !child.absolute
}

// CSS order: max-width first, then min-width wins.
clamp_w :: #force_inline proc(n: ^Node, w: f32) -> f32 {
	return max(min(w, n.max_w), n.min_w)
}

clamp_h :: #force_inline proc(n: ^Node, h: f32) -> f32 {
	return max(min(h, n.max_h), n.min_h)
}

pref_w :: #force_inline proc(n: ^Node) -> f32 {
	return clamp_w(n, n.w_mode == .Fixed ? n.w : n.content_w)
}

pref_h :: #force_inline proc(n: ^Node) -> f32 {
	return clamp_h(n, n.h_mode == .Fixed ? n.h : n.content_h)
}

self_align :: #force_inline proc(parent, child: ^Node) -> Align {
	return child.align_self == .Auto ? parent.align : Align(u8(child.align_self) - 1)
}

// Margins, as on CSS flex items: a child's outer size is its box plus its margins (negative
// ones shrink it), auto sides count 0 until they take free space. Sides: 0 top, 1 right,
// 2 bottom, 3 left.
margin_x :: #force_inline proc(n: ^Node) -> f32 {
	return n.margin[1] + n.margin[3]
}

margin_y :: #force_inline proc(n: ^Node) -> f32 {
	return n.margin[0] + n.margin[2]
}

autos_x :: #force_inline proc(n: ^Node) -> int {
	return card(n.margin_auto & {1, 3})
}

autos_y :: #force_inline proc(n: ^Node) -> int {
	return card(n.margin_auto & {0, 2})
}

// The margin before (start) or after a child on an axis, with `share` for an auto side.
margin_at :: #force_inline proc(n: ^Node, side: int, share: f32) -> f32 {
	return side in n.margin_auto ? share : n.margin[side]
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
align_in :: proc(n: ^Node, horizontal: bool, align: Align, avail, size: f32) -> f32 {
	lo, hi := horizontal ? 3 : 0, horizontal ? 1 : 2
	m0, m1 := n.margin[lo], n.margin[hi]
	a0, a1 := lo in n.margin_auto, hi in n.margin_auto

	if !a0 && !a1 {
		return m0 + cross_off(align, avail - m0 - m1, size)
	}

	free := max(avail - size - m0 - m1, 0)
	switch {
	case a0 && a1:
		return free * 0.5
	case a0:
		return free
	}

	return m0
}

measure_w :: proc(fr: ^Frame, i: int) {
	n := &fr.nodes[i]

	// Like CSS, a percentage width contributes its content to the parent's.
	if n.pct_w > 0 {
		n.w_mode = .Hug
	}

	switch n.kind {
	case .Text:
		n.content_w = text_max_content(fr, n)
		n.min_content = text_min_content(fr, n)
		return

	case .Rect, .Image, .Svg:
		n.content_w = n.pct_w > 0 ? 0 : n.w
		n.min_content = n.content_w
		return
	case .Box:
	}

	end := int(n.end)
	pad_x := n.padding[1] + n.padding[3]
	sum, widest, min_sum, min_widest: f32
	count := 0
	for c := i + 1; c < end; c = int(fr.nodes[c].end) {
		measure_w(fr, c)
		child := &fr.nodes[c]
		n := &fr.nodes[i]

		if !in_flow(n, child) {
			// Like CSS, `absolute` children do not size a hug parent. With `layout: none`
			// every child is placed by hand, so there they do (right-anchored ones follow
			// the parent's size instead of defining it).
			if n.layout == .None && .Right not_in child.anchors {
				reach := child.x + child.margin[3] + pref_w(child) - pad_x
				widest = max(widest, reach)
				min_widest = max(min_widest, reach)
			}
			continue
		}

		w := pref_w(child) + margin_x(child)
		sum += w
		widest = max(widest, w)

		m := min_contribution(child) + margin_x(child)
		min_sum += m
		min_widest = max(min_widest, m)
		count += 1
	}

	n = &fr.nodes[i]
	gaps := f32(max(count - 1, 0)) * n.gap

	switch n.layout {
	case .Row:
		n.content_w = (n.wrap ? widest : sum + gaps) + pad_x
		n.min_content = (n.wrap ? min_widest : min_sum + gaps) + pad_x

	case .Column, .None:
		n.content_w = widest + pad_x
		n.min_content = min_widest + pad_x

	case .Grid:
		max_content, min_content := grid_measure_w(fr, i)
		n = &fr.nodes[i]
		n.content_w = max_content + pad_x
		n.min_content = min_content + pad_x
	}
}

// What a child adds to its parent's min-content width: a fixed width as is, else its own
// min-content, within its min and max.
min_contribution :: #force_inline proc(n: ^Node) -> f32 {
	return clamp_w(n, n.w_mode == .Fixed ? n.w : n.min_content)
}

// CSS flex items in a row start from a basis: 0 for fill (flex: 1), max-content for hug, the
// width for fixed. Boxes are border-box, so the basis is never less than padding + border.
flex_basis :: #force_inline proc(n: ^Node) -> f32 {
	basis := n.content_w
	switch n.w_mode {
	case .Fill:
		basis = 0
	case .Fixed:
		basis = n.w
	case .Hug:
	}
	return max(basis, pad_main(n, true))
}

// Padding (border included) along an axis: what a border-box can't be smaller than.
pad_main :: #force_inline proc(n: ^Node, horizontal: bool) -> f32 {
	return horizontal ? n.padding[1] + n.padding[3] : n.padding[0] + n.padding[2]
}

// CSS min-width: auto of a flex item: it does not shrink below its min-content, unless it clips
// (overflow: hidden, and truncated text, which needs it) or sets a min width (min-width: 0).
// Images, svgs and rects keep their size.
flex_min :: #force_inline proc(n: ^Node) -> f32 {
	if n.min_w_set {
		return n.min_w
	}

	auto: f32
	switch {
	case n.clip || (n.kind == .Text && n.max_lines > 0):
		auto = 0
	case n.kind == .Rect || n.kind == .Image || n.kind == .Svg:
		auto = n.w
	case n.w_mode == .Fixed:
		auto = min(n.w, n.min_content)
	case:
		auto = n.min_content
	}

	return min(auto, n.max_w)
}

grow_of :: #force_inline proc(n: ^Node) -> f32 {
	return n.grow > 0 ? n.grow : 1
}

flex_clamp :: #force_inline proc(n: ^Node, w: f32) -> f32 {
	return max(min(w, n.max_w), flex_min(n))
}

// Sizes the in-flow children of a row's line, from first up to last, like CSS's "resolve flexible lengths":
// fill children grow from 0 by their weights, every child shrinks in proportion to its basis, and an item
// whose min or max stops it is frozen there while the others share the rest again. Sizes go
// into box.w; the caller resolves the children.
resolve_line :: proc(fr: ^Frame, i, first, last: int, inner: f32) {
	n := &fr.nodes[i]
	count := 0
	hypothetical, margins: f32

	for c := first; c < last; c = int(fr.nodes[c].end) {
		child := &fr.nodes[c]
		if in_flow(n, child) {
			hypothetical += flex_clamp(child, flex_basis(child))
			margins += margin_x(child)
			count += 1
		}
	}

	avail := inner - f32(max(count - 1, 0)) * n.gap - margins
	growing := hypothetical < avail

	open := 0
	for c := first; c < last; c = int(fr.nodes[c].end) {
		child := &fr.nodes[c]
		if !in_flow(n, child) {
			continue
		}

		basis := flex_basis(child)
		size := flex_clamp(child, basis)
		child.frozen = growing ? (child.w_mode != .Fill || basis > size) : basis < size
		child.box.w = size

		if !child.frozen {
			open += 1
		}
	}

	for _ in 0 ..= count {
		if open == 0 {
			break
		}

		free := avail
		grow, shrink: f32

		for c := first; c < last; c = int(fr.nodes[c].end) {
			child := &fr.nodes[c]
			if !in_flow(n, child) {
				continue
			}

			if child.frozen {
				free -= child.box.w
				continue
			}

			basis := flex_basis(child)
			free -= basis
			grow += grow_of(child)
			// CSS scales shrinking by the inner (content-box) base size.
			shrink += basis - pad_main(child, true)
		}

		violation: f32
		for c := first; c < last; c = int(fr.nodes[c].end) {
			child := &fr.nodes[c]
			if !in_flow(n, child) || child.frozen {
				continue
			}

			basis := flex_basis(child)
			target := basis

			if growing {
				target += free * grow_of(child) / grow
			} else if shrink > 0 {
				target += free * (basis - pad_main(child, true)) / shrink
			}

			child.box.w = target
			violation += flex_clamp(child, target) - target
		}

		for c := first; c < last; c = int(fr.nodes[c].end) {
			child := &fr.nodes[c]
			if !in_flow(n, child) || child.frozen {
				continue
			}

			clamped := flex_clamp(child, child.box.w)
			d := clamped - child.box.w

			if violation == 0 || (violation > 0 && d > 0) || (violation < 0 && d < 0) {
				child.frozen = true
				child.box.w = clamped
				open -= 1
			}
		}
	}
}

resolve_w :: proc(fr: ^Frame, i: int, w: f32) {
	n := &fr.nodes[i]
	w := clamp_w(n, w)
	n.box.w = w

	if n.kind == .Text {
		wrap := n.w_mode != .Hug || w < n.content_w - 0.01
		n.content_h = layout_text(fr, n, w, wrap)
		return
	}

	if n.kind != .Box {
		return
	}

	end := int(n.end)
	inner := max(w - n.padding[1] - n.padding[3], 0)

	for c := i + 1; c < end; c = int(fr.nodes[c].end) {
		child := &fr.nodes[c]
		if child.pct_w > 0 {
			child.w = child.pct_w * (in_flow(n, child) ? inner : w)
			child.w_mode = .Fixed
		}
	}

	if n.layout == .Grid {
		grid_resolve_w(fr, i, w)
		return
	}

	if n.layout == .Row {
		first := i + 1
		for first < end {
			// A wrapping row breaks its lines where the items' flex basis no longer fits.
			last, line, items := first, f32(0), 0

			for ; n.wrap && last < end; last = int(fr.nodes[last].end) {
				child := &fr.nodes[last]
				if !in_flow(n, child) {
					continue
				}
				w := flex_clamp(child, flex_basis(child)) + margin_x(child)
				if items > 0 && line + n.gap + w > inner + 0.01 {
					break
				}
				line += (items > 0 ? n.gap : 0) + w
				items += 1
			}

			if !n.wrap {
				last = end
			}

			resolve_line(fr, i, first, last, inner)
			n = &fr.nodes[i]
			first = last
		}

		for c := i + 1; c < end; c = int(fr.nodes[c].end) {
			child := &fr.nodes[c]
			resolve_w(fr, c, in_flow(n, child) ? child.box.w : absolute_w(child, w))
			n = &fr.nodes[i]
		}

		return
	}

	for c := i + 1; c < end; c = int(fr.nodes[c].end) {
		child := &fr.nodes[c]
		cw: f32

		switch {
		case !in_flow(n, child):
			cw = absolute_w(child, w)
		case child.w_mode == .Fill:
			cw = inner
		case self_align(n, child) == .Stretch && child.w_mode != .Fixed && autos_x(child) == 0:
			cw = max(inner - margin_x(child), 0)
		case child.w_mode == .Hug:
			cw = min(pref_w(child), max(inner - margin_x(child), 0))
		case:
			cw = pref_w(child)
		}

		resolve_w(fr, c, cw)
		n = &fr.nodes[i]
	}
}

// Shares `free` main-axis space between the fill children of node i by their weights. A child
// whose min/max clamps its part is frozen at the clamped size (kept in its box) and the rest is
// shared again, like CSS flex's freezing loop. Returns the space per unit of weight the
// unfrozen children get on top of their padding, and the space left.
distribute_fill :: proc(fr: ^Frame, i: int, free: f32, fills: int, horizontal: bool) -> (share, left: f32) {
	if fills == 0 {
		return 0, max(free, 0)
	}

	n := &fr.nodes[i]
	end := int(n.end)

	is_fill :: #force_inline proc(n, child: ^Node, horizontal: bool) -> bool {
		return in_flow(n, child) && (horizontal ? child.w_mode : child.h_mode) == .Fill
	}

	// Fill children grow from their padding, as border-box flex: 1 items do.
	open, bases: f32
	for c := i + 1; c < end; c = int(fr.nodes[c].end) {
		child := &fr.nodes[c]
		child.frozen = false
		if is_fill(n, child, horizontal) {
			open += grow_of(child)
			bases += pad_main(child, horizontal)
		}
	}

	remaining := free - bases
	share = max(remaining / open, 0)

	for _ in 0 ..< 4 {
		// CSS: a positive total violation freezes the min-clamped items, a negative one the
		// max-clamped items, zero freezes both.
		violation: f32
		for c := i + 1; c < end; c = int(fr.nodes[c].end) {
			child := &fr.nodes[c]
			if is_fill(n, child, horizontal) && !child.frozen {
				part := pad_main(child, horizontal) + share * grow_of(child)
				violation += (horizontal ? clamp_w(child, part) : clamp_h(child, part)) - part
			}
		}

		changed := false
		for c := i + 1; c < end; c = int(fr.nodes[c].end) {
			child := &fr.nodes[c]
			if !is_fill(n, child, horizontal) || child.frozen {
				continue
			}

			base := pad_main(child, horizontal)
			part := base + share * grow_of(child)
			clamped := horizontal ? clamp_w(child, part) : clamp_h(child, part)
			d := clamped - part
			if d == 0 || (violation > 0 && d < 0) || (violation < 0 && d > 0) {
				continue
			}

			child.frozen = true
			if horizontal {
				child.box.w = clamped
			} else {
				child.box.h = clamped
			}

			remaining -= clamped - base
			open -= grow_of(child)
			changed = true
		}

		if !changed || open <= 0 {
			break
		}
		share = max(remaining / open, 0)
	}

	left = open > 0 ? max(remaining - share * open, 0) : max(remaining, 0)
	return share, left
}

// Absolute children are placed against the parent's box (CSS: its padding box, since strokes
// take no space). left + right with a non-fixed width stretches between them.
absolute_w :: proc(child: ^Node, parent_w: f32) -> f32 {
	if child.w_mode == .Fixed {
		return child.w
	}

	l := .Left in child.anchors ? child.x : 0
	r := .Right in child.anchors ? child.right : 0
	avail := max(parent_w - l - r - margin_x(child), 0)

	if (.Left in child.anchors && .Right in child.anchors) || child.w_mode == .Fill {
		return avail
	}

	// CSS shrink-to-fit: min(max-content, max(min-content, available)).
	return min(child.content_w, max(avail, child.min_content))
}

absolute_h :: proc(child: ^Node, parent_h: f32) -> f32 {
	if child.h_mode == .Fixed {
		return clamp_h(child, child.h)
	}

	if (.Top in child.anchors && .Bottom in child.anchors) || child.h_mode == .Fill {
		t := .Top in child.anchors ? child.y : 0
		b := .Bottom in child.anchors ? child.bottom : 0
		return clamp_h(child, max(parent_h - t - b - margin_y(child), 0))
	}

	return clamp_h(child, child.content_h)
}

measure_h :: proc(fr: ^Frame, i: int) {
	n := &fr.nodes[i]

	switch n.kind {
	case .Text:
		return // set by layout_text
	case .Rect, .Image, .Svg:
		n.content_h = n.pct_h > 0 && n.h_mode == .Hug ? 0 : n.h
		return
	case .Box:
	}

	// A grid item's percentage height is of its cells, known when it is placed.
	resolve_pct_h(fr, i, clamp_h(n, n.h), n.h_mode == .Fixed && n.layout != .Grid)
	n = &fr.nodes[i]

	end := int(n.end)
	pad_y := n.padding[0] + n.padding[2]
	inner_w := n.box.w - n.padding[1] - n.padding[3]
	sum, tallest, abs_max: f32
	count := 0
	line_w, line_h, wrapped: f32
	line_items := 0

	// The line's baseline-aligned items: tallest reach above and below their shared baseline.
	asc, desc: f32

	for c := i + 1; c < end; c = int(fr.nodes[c].end) {
		measure_h(fr, c)
		n = &fr.nodes[i]
		child := &fr.nodes[c]

		if !in_flow(n, child) {
			if n.layout == .None && .Bottom not_in child.anchors {
				abs_max = max(abs_max, child.y + child.margin[0] + pref_h(child) - pad_y)
			}
			continue
		}

		h := pref_h(child) + margin_y(child)

		if n.layout == .Row && n.wrap {
			w := child.box.w + margin_x(child)
			if line_items > 0 && line_w + n.gap + w > inner_w + 0.01 {
				wrapped += max(line_h, asc + desc) + n.gap
				line_w, line_h, line_items = 0, 0, 0
				asc, desc = 0, 0
			}

			line_w += (line_items > 0 ? n.gap : 0) + w
			line_h = max(line_h, h)
			line_items += 1
		}

		if n.layout == .Row && self_align(n, child) == .Baseline {
			a := child.margin[0] + item_ascent(fr, c)
			asc, desc = max(asc, a), max(desc, h - a)
		}

		sum += h
		tallest = max(tallest, h)
		count += 1
	}

	n = &fr.nodes[i]
	gaps := f32(max(count - 1, 0)) * n.gap
	content: f32

	switch n.layout {
	case .Column:
		content = sum + gaps
	case .Row:
		content = n.wrap ? wrapped + max(line_h, asc + desc) : max(tallest, asc + desc)
	case .None:
		content = 0
	case .Grid:
		content = grid_content_h(fr, i)
		n = &fr.nodes[i]
	}

	n.content_h = max(content, abs_max) + pad_y
}

// Percentage heights of node i's children: of its content box (its padding box for absolute
// children) when its height is known before its content, as in CSS; they hug otherwise.
resolve_pct_h :: proc(fr: ^Frame, i: int, h: f32, known: bool) {
	n := &fr.nodes[i]
	inner := max(h - n.padding[0] - n.padding[2], 0)

	for c := i + 1; c < int(n.end); c = int(fr.nodes[c].end) {
		child := &fr.nodes[c]
		if child.pct_h == 0 {
			continue
		}

		if known {
			child.h = child.pct_h * (in_flow(n, child) ? inner : h)
			child.h_mode = .Fixed
		} else {
			child.h_mode = .Hug
		}
	}
}

cross_off :: proc(align: Align, avail, size: f32) -> f32 {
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
place :: proc(fr: ^Frame, i: int, x, y, h: f32) {
	n := &fr.nodes[i]
	n.box.x, n.box.y, n.box.h = x, y, h

	if n.kind != .Box {
		return
	}

	resolve_pct_h(fr, i, h, n.h_mode != .Hug)
	n = &fr.nodes[i]

	end := int(n.end)
	px, py := x + n.padding[3], y + n.padding[0]
	inner_w := max(n.box.w - n.padding[1] - n.padding[3], 0)
	inner_h := max(h - n.padding[0] - n.padding[2], 0)

	switch n.layout {
	case .None:
	case .Grid:
		grid_place(fr, i, px, py, inner_w, inner_h)
		n = &fr.nodes[i]

	case .Column:
		fixed: f32
		fills, count, autos := 0, 0, 0

		for c := i + 1; c < end; c = int(fr.nodes[c].end) {
			child := &fr.nodes[c]
			if !in_flow(n, child) {
				continue
			}

			count += 1
			fixed += margin_y(child)
			autos += autos_y(child)

			if child.h_mode == .Fill {
				fills += 1
			} else {
				fixed += pref_h(child)
			}
		}

		free := inner_h - fixed - f32(max(count - 1, 0)) * n.gap
		fill_h, left := distribute_fill(fr, i, free, fills, false)
		n = &fr.nodes[i]
		share, rest := auto_share(left, autos)
		cursor, spacing := main_start(n.justify, rest, count, n.gap)

		for c := i + 1; c < end; c = int(fr.nodes[c].end) {
			child := &fr.nodes[c]
			if !in_flow(n, child) {
				continue
			}

			ch := pref_h(child)
			if child.h_mode == .Fill {
				ch = child.frozen ? child.box.h : pad_main(child, false) + fill_h * grow_of(child)
			}

			cx := px + align_in(child, true, self_align(n, child), inner_w, child.box.w)
			cursor += margin_at(child, 0, share)
			after := margin_at(child, 2, share)

			place(fr, c, cx, py + cursor, ch)
			n = &fr.nodes[i]
			cursor += ch + after + spacing
		}

	case .Row:
		if n.wrap {
			place_wrapped(fr, i, px, py, inner_w)
		} else {
			used: f32
			count, autos := 0, 0

			for c := i + 1; c < end; c = int(fr.nodes[c].end) {
				child := &fr.nodes[c]
				if !in_flow(n, child) {
					continue
				}

				used += child.box.w + margin_x(child)
				autos += autos_x(child)
				count += 1
			}

			free := inner_w - used - f32(max(count - 1, 0)) * n.gap
			share, rest := auto_share(free, autos)
			cursor, spacing := main_start(n.justify, rest, count, n.gap)

			for c := i + 1; c < end; c = int(fr.nodes[c].end) {
				child := &fr.nodes[c]
				if !in_flow(n, child) {
					continue
				}

				a := self_align(n, child)
				ch := cross_h(child, a, inner_h)
				cy := py + align_in(child, false, a, inner_h, ch)
				w := child.box.w
				cursor += margin_at(child, 3, share)
				after := margin_at(child, 1, share)

				place(fr, c, px + cursor, cy, ch)
				n = &fr.nodes[i]
				cursor += w + after + spacing
			}

			align_baselines(fr, i, i + 1, end)
		}
	}

	// Absolutely positioned children (layout none, or `absolute` inside auto layout).
	for c := i + 1; c < end; c = int(fr.nodes[c].end) {
		child := &fr.nodes[c]
		if in_flow(n, child) {
			continue
		}

		ch := absolute_h(child, h)
		// Between both anchors, auto margins center or push the box as CSS does.
		cx := x + child.x + child.margin[3]
		switch {
		case .Right in child.anchors && .Left not_in child.anchors:
			cx = x + n.box.w - child.right - child.margin[1] - child.box.w
		case .Right in child.anchors:
			cx = x + child.x + align_in(child, true, .Start, n.box.w - child.x - child.right, child.box.w)
		}

		cy := y + child.y + child.margin[0]
		switch {
		case .Bottom in child.anchors && .Top not_in child.anchors:
			cy = y + h - child.bottom - child.margin[2] - ch
		case .Bottom in child.anchors:
			cy = y + child.y + align_in(child, false, .Start, h - child.y - child.bottom, ch)
		}

		place(fr, c, cx, cy, ch)
		n = &fr.nodes[i]
	}
}

// Height of a row item in a line `line_h` tall: stretched unless it has a fixed height or auto
// cross margins, as in CSS; height: 100% (fill) ignores its margins.
cross_h :: proc(child: ^Node, a: Align, line_h: f32) -> f32 {
	switch {
	case child.h_mode == .Fill:
		return clamp_h(child, line_h)
	case a == .Stretch && child.h_mode != .Fixed && autos_y(child) == 0:
		return clamp_h(child, max(line_h - margin_y(child), 0))
	}
	return pref_h(child)
}

main_start :: proc(justify: Justify, free: f32, count: int, gap: f32) -> (start, spacing: f32) {
	free := max(free, 0)
	switch justify {
	case .Start:
		return 0, gap
	case .Center:
		return free * 0.5, gap
	case .End:
		return free, gap

	case .Space_Between:
		if count > 1 {
			return 0, gap + free / f32(count - 1)
		}

	case .Space_Around:
		if count > 0 {
			s := free / f32(count)
			return s * 0.5, gap + s
		}

	case .Space_Evenly:
		s := free / f32(count + 1)
		return s, gap + s
	}

	return 0, gap
}

place_wrapped :: proc(fr: ^Frame, i: int, px, py, inner_w: f32) {
	n := &fr.nodes[i]
	end := int(n.end)
	gap := n.gap
	line_start := i + 1
	y := py

	for line_start < end {
		// Collect one line, then place it.
		line_w, line_h, asc, desc: f32
		items, autos := 0, 0
		c := line_start

		for ; c < end; c = int(fr.nodes[c].end) {
			child := &fr.nodes[c]
			if child.absolute {
				continue
			}

			w := child.box.w + margin_x(child)
			if items > 0 && line_w + gap + w > inner_w + 0.01 {
				break
			}

			line_w += (items > 0 ? gap : 0) + w
			h := pref_h(child) + margin_y(child)
			line_h = max(line_h, h)

			if self_align(&fr.nodes[i], child) == .Baseline {
				a := child.margin[0] + item_ascent(fr, c)
				asc, desc = max(asc, a), max(desc, h - a)
			}
			autos += autos_x(child)
			items += 1
		}

		line_h = max(line_h, asc + desc)
		n = &fr.nodes[i]
		share, rest := auto_share(inner_w - line_w, autos)
		start, spacing := main_start(n.justify, rest, items, gap)
		x := px + start

		for k := line_start; k < c; k = int(fr.nodes[k].end) {
			child := &fr.nodes[k]
			if child.absolute {
				continue
			}

			a := self_align(n, child)
			ch := pref_h(child)
			if a == .Stretch && child.h_mode != .Fixed && autos_y(child) == 0 {
				ch = clamp_h(child, max(line_h - margin_y(child), 0))
			}

			w := child.box.w
			x += margin_at(child, 3, share)
			after := margin_at(child, 1, share)

			place(fr, k, x, y + align_in(child, false, a, line_h, ch), ch)
			n = &fr.nodes[i]
			x += w + after + spacing
		}

		align_baselines(fr, i, line_start, c)
		y += line_h + gap
		line_start = c
	}
}

// CSS baseline alignment: items placed at the cross start move down so their first baselines line
// up with the one furthest below its top. Siblings from first up to end.
align_baselines :: proc(fr: ^Frame, i, first, end: int) {
	n := &fr.nodes[i]
	line: f32
	found := false

	for c := first; c < end; c = int(fr.nodes[c].end) {
		if in_flow(n, &fr.nodes[c]) && self_align(n, &fr.nodes[c]) == .Baseline {
			line = max(line, fr.nodes[c].margin[0] + placed_ascent(fr, c))
			found = true
		}
	}

	if !found {
		return
	}

	for c := first; c < end; c = int(fr.nodes[c].end) {
		if in_flow(n, &fr.nodes[c]) && self_align(n, &fr.nodes[c]) == .Baseline {
			dy := line - fr.nodes[c].margin[0] - placed_ascent(fr, c)
			for k in c ..< int(fr.nodes[c].end) {
				fr.nodes[k].box.y += dy
			}
		}
	}
}

// The child whose first baseline is a box's (CSS flex container baselines): a row's first
// baseline-aligned item, else the first item. -1 when it has no items.
baseline_child :: proc(fr: ^Frame, i: int) -> int {
	n := &fr.nodes[i]
	if n.kind != .Box || n.layout == .None {
		return -1
	}

	first := -1
	for c := i + 1; c < int(n.end); c = int(fr.nodes[c].end) {
		child := &fr.nodes[c]
		if !in_flow(n, child) {
			continue
		}

		if n.layout == .Row && self_align(n, child) == .Baseline {
			return c
		}
		if first < 0 {
			first = c
		}
	}

	return first
}

// Distance from a node's top to its first baseline, before it is placed: a box's items are
// assumed where a box as tall as its content puts them. Nodes without text use their bottom edge.
item_ascent :: proc(fr: ^Frame, i: int) -> f32 {
	n := &fr.nodes[i]
	if n.kind == .Text {
		ti := text_of(fr, n)
		return ti.line_count > 0 ? fr.lines[ti.line_first].baseline : pref_h(n)
	}

	c := baseline_child(fr, i)
	if c < 0 {
		return pref_h(n)
	}

	child := &fr.nodes[c]
	if n.layout == .Grid {
		return n.padding[0] + child.margin[0] + item_ascent(fr, c)
	}

	if n.layout != .Row {
		// Free height moves the first item down as place does, unless a fill item takes it.
		count := 0
		free := pref_h(n) - n.content_h

		for k := i + 1; k < int(n.end); k = int(fr.nodes[k].end) {
			if in_flow(n, &fr.nodes[k]) {
				count += 1
				if fr.nodes[k].h_mode == .Fill {
					free = 0
				}
			}
		}

		start, _ := main_start(n.justify, free, count, n.gap)
		return n.padding[0] + start + child.margin[0] + item_ascent(fr, c)
	}

	a := self_align(n, child)
	if a == .Baseline {
		// The row's tallest ascent among its baseline items, which share one baseline.
		line: f32
		for k := i + 1; k < int(n.end); k = int(fr.nodes[k].end) {
			if in_flow(n, &fr.nodes[k]) && self_align(n, &fr.nodes[k]) == .Baseline {
				line = max(line, fr.nodes[k].margin[0] + item_ascent(fr, k))
			}
		}

		return n.padding[0] + line
	}

	inner := pref_h(n) - n.padding[0] - n.padding[2]
	return n.padding[0] + align_in(child, false, a, inner, pref_h(child)) + item_ascent(fr, c)
}

// Distance from a placed node's top to its first baseline, or its bottom edge without one.
placed_ascent :: proc(fr: ^Frame, i: int) -> f32 {
	n := &fr.nodes[i]
	if n.kind == .Text {
		ti := text_of(fr, n)
		return ti.line_count > 0 ? fr.lines[ti.line_first].baseline : n.box.h
	}
	c := baseline_child(fr, i)
	if c < 0 {
		return n.box.h
	}

	return fr.nodes[c].box.y - n.box.y + placed_ascent(fr, c)
}

// Painted area of each subtree, used to cull whole subtrees against the viewport.
// Also sets each node's paint transform from its ancestors' (parent): bounds are where the
// subtree paints.
compute_bounds :: proc(fr: ^Frame, i: int, parent: Xform) -> Rect {
	n := &fr.nodes[i]
	n.xf = n.transform_count > 0 ? xform_mul(parent, node_transform(fr, n)) : parent
	b := n.box
	if n.stroke_width > 0 && n.stroke_align != .Inside {
		grow := n.stroke_align == .Outside ? n.stroke_width : n.stroke_width * 0.5
		b = rect_expand(b, grow)
	}

	for s in fr.shadows[n.shadow_first:][:n.shadow_count] {
		if s.inset {
			continue
		}
		sb := rect_expand(Rect{n.box.x + s.x, n.box.y + s.y, n.box.w, n.box.h}, s.spread + s.blur * 1.5)
		b = rect_union(b, sb)
	}

	if n.kind == .Text {
		ti := text_of(fr, n)
		for line in fr.lines[ti.line_first:][:ti.line_count] {
			b = rect_union(b, Rect{n.box.x + line.x, n.box.y + line.y, line.w, line.h})
		}
	}

	b = xform_rect(n.xf, b)
	end := int(n.end)
	clip := n.clip
	box := n.box

	// Area children may paint without touching the stroke.
	inner := box
	if n.stroke_width > 0 {
		inset := n.stroke_widths
		switch {
		case n.stroke_sides || n.stroke_align == .Inside:
		case n.stroke_align == .Center:
			inset *= 0.5
		case:
			inset = 0
		}
		inner = {box.x + inset[3], box.y + inset[0], box.w - inset[1] - inset[3], box.h - inset[0] - inset[2]}
	}

	box, inner = xform_rect(n.xf, box), xform_rect(n.xf, inner)
	xf := n.xf
	late := false

	for c := i + 1; c < end; c = int(fr.nodes[c].end) {
		cb := compute_bounds(fr, c, xf)
		if !clip {
			b = rect_union(b, cb)
		}

		if cb.w > 0 && cb.h > 0 && !rect_inside(cb, inner) {
			late = true
		}
	}

	if clip {
		b = rect_union(b, box)
	}

	fr.nodes[i].bounds = b
	fr.nodes[i].late_stroke = late && fr.nodes[i].stroke_width > 0
	return b
}

// A node's own transform in frame units: CSS's translate(origin) fns translate(-origin), with
// translate percentages of its box.
node_transform :: proc(fr: ^Frame, n: ^Node) -> Xform {
	m := XFORM_IDENTITY
	for f in fr.transforms[n.transform_first:][:n.transform_count] {
		switch f.kind {
		case .Translate:
			tx := 0 in f.pct ? f.v[0] * n.box.w : f.v[0]
			ty := 1 in f.pct ? f.v[1] * n.box.h : f.v[1]
			m = xform_mul(m, xform_translate(tx, ty))

		case .Scale:
			m = xform_mul(m, {scale = f.v[0], scale_y = f.v[1]})

		case .Rotate:
			a := f.v[0] * math.RAD_PER_DEG
			c, s := snap_unit(math.cos(a)), snap_unit(math.sin(a))
			m = xform_mul(m, {scale = c, xy = -s, yx = s, scale_y = c})

		case .Skew:
			kx, ky := math.tan(f.v[0] * math.RAD_PER_DEG), math.tan(f.v[1] * math.RAD_PER_DEG)
			m = xform_mul(m, {scale = 1, xy = kx, yx = ky, scale_y = 1})
		}
	}

	ox := n.box.x + (0 in n.origin_pct ? n.origin[0] * n.box.w : n.origin[0])
	oy := n.box.y + (1 in n.origin_pct ? n.origin[1] * n.box.h : n.origin[1])

	return xform_mul(xform_mul(xform_translate(ox, oy), m), xform_translate(-ox, -oy))
}

// Quarter turns land exactly on the axes.
snap_unit :: #force_inline proc(v: f32) -> f32 {
	return abs(v) < 1e-6 ? 0 : v
}

rect_inside :: #force_inline proc(a, outer: Rect) -> bool {
	return(
		a.x >= outer.x - 0.01 &&
		a.y >= outer.y - 0.01 &&
		a.x + a.w <= outer.x + outer.w + 0.01 &&
		a.y + a.h <= outer.y + outer.h + 0.01 \
	)
}

rect_expand :: #force_inline proc(r: Rect, d: f32) -> Rect {
	return {r.x - d, r.y - d, r.w + 2 * d, r.h + 2 * d}
}

rect_union :: proc(a, b: Rect) -> Rect {
	if b.w <= 0 && b.h <= 0 {
		return a
	}

	x0, y0 := min(a.x, b.x), min(a.y, b.y)
	x1, y1 := max(a.x + a.w, b.x + b.w), max(a.y + a.h, b.y + b.h)
	return {x0, y0, x1 - x0, y1 - y0}
}

rect_contains :: #force_inline proc(r: Rect, x, y: f32) -> bool {
	return x >= r.x && y >= r.y && x < r.x + r.w && y < r.y + r.h
}

// CSS paint order among siblings: negative z-index, in-flow children, positioned ones with
// z-index auto or 0, positive z-index; document order within each, z ascending. Positioned are
// absolute nodes, boxes holding some, which get_html writes as position: relative, and
// transformed nodes, which CSS paints as positioned ones. z is compared between siblings, and
// negative z children of a box that is no stacking context paint under its box (box_late), but
// not under its ancestors': they stay in their parent's subtree. Subtrees stay contiguous, so
// painting and hit testing walk fr.paint as they would the node array.
paint_order :: proc(fr: ^Frame) {
	clear(&fr.paint)
	clear(&fr.paint_pos)
	reorder := false
	for &n in fr.nodes {
		n.box_late = false
		if n.z_set || n.absolute || n.transform_count > 0 {
			reorder = true
		}
	}

	if !reorder {
		return
	}

	resize(&fr.paint, len(fr.nodes))
	resize(&fr.paint_pos, len(fr.nodes))
	paint_place(fr, 0, 0)

	for node, p in fr.paint {
		if int(node) != p {
			return
		}
	}

	clear(&fr.paint)
	clear(&fr.paint_pos)
}

// Puts node i's subtree in paint order from position p.
paint_place :: proc(fr: ^Frame, i, p: int) {
	fr.paint[p] = u32(i)
	fr.paint_pos[i] = u32(p)
	end := int(fr.nodes[i].end)
	at := p + 1

	place_z :: proc(fr: ^Frame, i, end: int, at: ^int, negative: bool) {
		z := negative ? i64(min(i32)) - 1 : 0
		for {
			next, found := i32(0), false
			for c := i + 1; c < end; c = int(fr.nodes[c].end) {
				k := &fr.nodes[c]
				if k.z_set && (k.z < 0) == negative && k.z != 0 && i64(k.z) > z && (!found || k.z < next) {
					next, found = k.z, true
				}
			}

			if !found {
				return
			}

			for c := i + 1; c < end; c = int(fr.nodes[c].end) {
				if fr.nodes[c].z_set && fr.nodes[c].z == next {
					paint_place(fr, c, at^)
					at^ += int(fr.nodes[c].end) - c
				}
			}

			z = i64(next)
		}
	}

	place_z(fr, i, end, &at, true)
	n := &fr.nodes[i]
	// The frame's root is the page: its background is the canvas, under everything.
	n.box_late = at > p + 1 && i > 0 && !n.z_set && !n.isolate && n.opacity >= 0.999 && n.transform_count == 0

	for positioned in ([2]bool{false, true}) {
		for c := i + 1; c < end; c = int(fr.nodes[c].end) {
			k := &fr.nodes[c]
			if k.z_set && k.z != 0 || paint_positioned(fr, c) != positioned {
				continue
			}

			paint_place(fr, c, at)
			at += int(k.end) - c
		}
	}

	place_z(fr, i, end, &at, false)
}

paint_positioned :: proc(fr: ^Frame, i: int) -> bool {
	n := &fr.nodes[i]
	if n.absolute || n.z_set || n.transform_count > 0 {
		return true
	}

	for c := i + 1; c < int(n.end); c = int(fr.nodes[c].end) {
		if fr.nodes[c].absolute {
			return true
		}
	}

	return false
}

// Where node i, at paint position p, paints its box when box_late: after its negative z
// children, which paint_place puts first.
box_late_at :: proc(fr: ^Frame, i, p: int) -> int {
	at := p + 1
	for c := i + 1; c < int(fr.nodes[i].end); c = int(fr.nodes[c].end) {
		if fr.nodes[c].z_set && fr.nodes[c].z < 0 {
			at += int(fr.nodes[c].end) - c
		}
	}

	return at
}

// The node painted at position p of the frame's paint order, and node i's position.
paint_node :: #force_inline proc(fr: ^Frame, p: int) -> int {
	return len(fr.paint) == len(fr.nodes) ? int(fr.paint[p]) : p
}

paint_index :: #force_inline proc(fr: ^Frame, i: int) -> int {
	return len(fr.paint_pos) == len(fr.nodes) ? int(fr.paint_pos[i]) : i
}
