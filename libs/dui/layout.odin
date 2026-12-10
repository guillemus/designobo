package dui

import "core:math"

@(private)
in_flow :: #force_inline proc(node: ^Node) -> bool {
	return .Layer not_in node.flags && node.box.position != .Absolute
}

@(private)
grow_weight :: proc(size: Size) -> f32 {
	if size.value > 0 do return size.value

	return 1
}

@(private)
row_gap_of :: proc(node: ^Node) -> f32 {
	if node.box.row_gap > 0 do return node.box.row_gap

	return node.box.gap
}

@(private)
total_gap :: proc(gap: f32, count: int) -> f32 {
	if count > 1 {
		return gap * f32(count - 1)
	}
	return 0
}

@(private)
apply_size :: proc(size: Size, pref, min_size: f32) -> (f32, f32) {
	pref_out := pref
	min_out := min_size
	switch size.kind {
	case .Fixed:
		return size.value, size.value
	case .Percent:
		return size.min, size.min
	case .Fit, .Grow:
		pref_out = max(pref_out, size.min)
		min_out = max(min_out, size.min)
		if size.max > 0 {
			pref_out = min(pref_out, size.max)
			min_out = min(min_out, size.max)
		}
	}
	return pref_out, min_out
}

@(private)
clamp_size :: proc(size: Size, value: f32) -> f32 {
	clamped := max(value, size.min)
	if size.max > 0 {
		clamped = min(clamped, size.max)
	}
	return clamped
}

@(private)
grid_count :: proc(node: ^Node, inner: f32) -> int {
	if len(node.box.columns) > 0 do return len(node.box.columns)

	gap := node.box.gap
	fitting := int(math.floor((inner + gap) / (node.box.fill_min + gap)))
	return max(1, fitting)
}

@(private)
measure_w :: proc(ui: ^UI, node_idx: i32) {
	node := &ui.nodes[node_idx]
	for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
		if .Layer in ui.nodes[child_idx].flags do continue

		measure_w(ui, child_idx)
	}

	node = &ui.nodes[node_idx]
	padding := node.box.padding.left + node.box.padding.right

	pref, min_size: f32
	switch node.kind {
	case .Text:
		if node.spans != nil {
			rich_layout := layout_rich(ui, node.spans, node.style, 0, ui.temp)
			node.rich = rich_layout
			pref = rich_layout.width + padding

			min_width := rich_layout.width
			if node.wrap do min_width = rich_layout.max_word
			min_size = min_width + padding
			break
		}

		if ui.locale.pseudo && !node.selectable {
			node.text = pseudo_text(node.text, ui.temp)
		}
		text_layout := layout_text(ui, node.text, node.style, 0, ui.temp)
		node.layout = text_layout
		pref = text_layout.width
		if node.wrap {
			min_size = text_layout.max_word
		} else if !node.box.clip {
			min_size = text_layout.width
		}
		pref += padding
		min_size += padding

	case .Box:
		count := 0
		if .Grid in node.flags && len(node.box.columns) > 0 {
			column_count := len(node.box.columns)
			column_prefs := make([]f32, column_count, ui.temp)
			column_mins := make([]f32, column_count, ui.temp)

			column := 0
			for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
				child := &ui.nodes[child_idx]
				if !in_flow(child) do continue

				span := clamp(child.box.span, 1, column_count)
				if column + span > column_count {
					column = 0
				}
				add_culled_columns(ui, child, column_prefs, column_mins)
				if span == 1 {
					column_prefs[column] = max(column_prefs[column], child.pref_w)
					column_mins[column] = max(column_mins[column], child.min_w)
				}
				column = (column + span) % column_count
			}

			for column_size, column_idx in node.box.columns {
				if column_size.kind == .Fixed {
					column_prefs[column_idx] = column_size.value
					column_mins[column_idx] = column_size.value
				}
				pref += column_prefs[column_idx]
				min_size += column_mins[column_idx]
			}

			pref += node.box.gap * f32(column_count - 1)
			min_size += node.box.gap * f32(column_count - 1)
		} else if .Grid in node.flags {
			for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
				child := &ui.nodes[child_idx]
				if !in_flow(child) do continue

				pref = max(pref, child.pref_w)
				min_size = max(min_size, child.min_w)
			}
			pref = max(pref, node.box.fill_min)
		} else if node.box.dir == .Row {
			for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
				child := &ui.nodes[child_idx]
				if !in_flow(child) do continue

				count += 1

				child_pref := child.pref_w
				if child.box.width.kind == .Percent {
					child_pref = child.min_w
				}
				pref += child_pref

				if node.box.wrap {
					min_size = max(min_size, child.min_w)
				} else {
					min_size += child.min_w
				}
			}

			if count > 1 {
				pref += node.box.gap * f32(count - 1)
				if !node.box.wrap {
					min_size += node.box.gap * f32(count - 1)
				}
			}
		} else {
			for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
				child := &ui.nodes[child_idx]
				if !in_flow(child) do continue

				pref = max(pref, child.pref_w)
				min_size = max(min_size, child.min_w)
			}
		}

		image_size, intrinsic := intrinsic_size(ui, node)
		if intrinsic && node.box.width.kind == .Fit {
			pref = image_size.x
			if node.box.height.kind == .Fixed && image_size.y > 0 {
				inner_h := max(
					0,
					node.box.height.value - node.box.padding.top - node.box.padding.bottom,
				)
				pref = inner_h * image_size.x / image_size.y
			}
			min_size = 0
		}

		pref += padding
		min_size += padding
		// A scroller clips what it holds, as CSS's overflow does: squeezed, it stays inside its
		// parent with its bar in view rather than pushing both past the window's edge.
		if .Scroll_X in node.flags || .Scroll_Y in node.flags do min_size = padding
	}

	node.pref_w, node.min_w = apply_size(node.box.width, pref, min_size)
	if .Size in transition_properties(node.box.transition) {
		values := [1]f32{node.pref_w}
		shown := layout_tween(ui, node, SIZE_W_TAG, values[:], .Size)
		node.natural_w = node.pref_w
		node.pref_w = shown[0]
		node.min_w = min(node.min_w, shown[0])
		if node.box.width.kind == .Fixed {
			node.box.width.value = shown[0]
		}
	}
}

@(private)
main_size :: proc(size: Size, pref, min_size, inner: f32) -> f32 {
	switch size.kind {
	case .Fixed:
		return size.value
	case .Percent:
		return clamp_size(size, inner * size.value / 100)
	case .Grow:
		return min_size
	case .Fit:
		return pref
	}
	return pref
}

@(private)
flex_distribute :: proc(ui: ^UI, sizes: []f32, kinds: []Size, prefs, mins: []f32, inner: f32) {
	used: f32
	for size in sizes {
		used += size
	}

	remaining := inner - used
	if remaining > 0.01 {
		for _ in 0 ..< 4 {
			total_weight: f32
			for kind, item_idx in kinds {
				if kind.kind != .Grow do continue
				if kind.max > 0 && sizes[item_idx] >= kind.max {
					continue
				}

				total_weight += grow_weight(kind)
			}

			if total_weight <= 0 || remaining <= 0.01 {
				break
			}

			given: f32
			for kind, item_idx in kinds {
				if kind.kind != .Grow do continue
				if kind.max > 0 && sizes[item_idx] >= kind.max {
					continue
				}

				add := remaining * grow_weight(kind) / total_weight
				if kind.max > 0 && sizes[item_idx] + add > kind.max {
					add = kind.max - sizes[item_idx]
				}
				sizes[item_idx] += add
				given += add
			}
			remaining -= given
		}
	} else if remaining < -0.01 {
		shrinkable: f32
		for kind, item_idx in kinds {
			if kind.kind == .Fit {
				shrinkable += max(0, sizes[item_idx] - mins[item_idx])
			}
		}

		if shrinkable > 0 {
			shrink_factor := min(1, -remaining / shrinkable)
			for kind, item_idx in kinds {
				if kind.kind == .Fit {
					sizes[item_idx] -= max(0, sizes[item_idx] - mins[item_idx]) * shrink_factor
				}
			}
		}
	}
}

@(private)
add_culled_columns :: proc(ui: ^UI, child: ^Node, column_prefs: []f32, column_mins: []f32) {
	if child.grid_run == 0 do return

	run_columns := ui.grid_runs[child.grid_run - 1].columns
	for run_width, run_column in run_columns {
		column_prefs[run_column] = max(column_prefs[run_column], run_width)
		column_mins[run_column] = max(column_mins[run_column], run_width)
	}
}

@(private)
grid_tracks :: proc(ui: ^UI, node: ^Node, inner: f32) -> []f32 {
	column_count := grid_count(node, inner)
	tracks := make([]f32, column_count, ui.temp)
	gap := node.box.gap

	if len(node.box.columns) == 0 {
		track_width := (inner - gap * f32(column_count - 1)) / f32(column_count)
		for &track in tracks {
			track = track_width
		}
		return tracks
	}

	column_prefs := make([]f32, column_count, ui.temp)
	column_mins := make([]f32, column_count, ui.temp)

	column := 0
	for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
		child := &ui.nodes[child_idx]
		if !in_flow(child) do continue

		span := clamp(child.box.span, 1, column_count)
		if column + span > column_count {
			column = 0
		}
		add_culled_columns(ui, child, column_prefs, column_mins)
		if span == 1 {
			column_prefs[column] = max(column_prefs[column], child.pref_w)
			column_mins[column] = max(column_mins[column], child.min_w)
		}
		column = (column + span) % column_count
	}

	for column_size, column_idx in node.box.columns {
		tracks[column_idx] = main_size(
			column_size,
			column_prefs[column_idx],
			column_mins[column_idx],
			inner,
		)
	}

	columns_inner := inner - gap * f32(column_count - 1)
	flex_distribute(ui, tracks, node.box.columns, column_prefs, column_mins, columns_inner)
	return tracks
}

@(private)
cross_size :: proc(child: ^Node, size: Size, pref, min_size, inner: f32, stretch: bool) -> f32 {
	switch size.kind {
	case .Fixed:
		return size.value
	case .Percent:
		return clamp_size(size, inner * size.value / 100)
	case .Grow:
		return clamp_size(size, inner)
	case .Fit:
		if stretch do return clamp_size(size, inner)

		return max(min(pref, inner), min_size)
	}
	return pref
}

@(private)
relayout_text :: proc(ui: ^UI, node: ^Node) {
	if node.kind != .Text do return

	padding := node.box.padding.left + node.box.padding.right
	available := node.w - padding

	if node.rich != nil {
		if node.wrap && available < node.rich.width - 0.01 {
			node.rich = layout_rich(ui, node.spans, node.style, max(available, 1), ui.temp)
		}
		return
	}

	if node.layout == nil do return

	too_wide := available < node.layout.width - 0.01
	if node.wrap {
		if too_wide {
			node.layout = layout_text(ui, node.text, node.style, max(available, 1), ui.temp)
		}
	} else if node.box.clip && too_wide {
		node.layout = ellipsize(ui, node, available)
		node.flags += {.Truncated}
	}
}

@(private)
ellipsize :: proc(ui: ^UI, node: ^Node, available: f32) -> ^Text_Layout {
	text_layout := node.layout
	if len(text_layout.lines) == 0 do return text_layout

	font := resolve_font(ui, node.style)
	ellipsis := shape(ui, font, node.style.size, "…")
	first_line := text_layout.lines[0]

	cut := first_line.start
	for cluster in first_line.shape.clusters {
		if cluster.x + cluster.w - first_line.x0 + ellipsis.width > available {
			break
		}

		cut = first_line.para_start + int(cluster.offset) + 1
		for cut < len(node.text) && (node.text[cut] & 0xC0) == 0x80 {
			cut += 1
		}
	}

	shortened := concat2(ui, node.text[:min(cut, len(node.text))], "…")
	return layout_text(ui, shortened, node.style, 0, ui.temp)
}

concat2 :: proc(ui: ^UI, a, b: string) -> string {
	buffer := make([]u8, len(a) + len(b), ui.temp)
	copy(buffer, a)
	copy(buffer[len(a):], b)
	return string(buffer)
}

@(private)
distribute_w :: proc(ui: ^UI, node_idx: i32) {
	node := &ui.nodes[node_idx]
	if node.kind == .Text {
		relayout_text(ui, node)
		return
	}

	padding := node.box.padding.left + node.box.padding.right
	inner := max(0, max(node.w, node.natural_w) - padding)

	count := 0
	for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
		if in_flow(&ui.nodes[child_idx]) {
			count += 1
		}
	}

	if .Grid in node.flags {
		tracks := grid_tracks(ui, node, inner)
		node.tracks = tracks
		column_count := len(tracks)

		column := 0
		for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
			child := &ui.nodes[child_idx]
			if !in_flow(child) do continue

			span := clamp(child.box.span, 1, column_count)
			if column + span > column_count {
				column = 0
			}

			width: f32
			for track_idx in column ..< column + span {
				width += tracks[track_idx]
			}
			width += node.box.gap * f32(span - 1)
			if child.box.width.kind == .Fixed {
				width = min(width, child.box.width.value)
			}

			child.w = width
			column = (column + span) % column_count
		}
	} else if node.box.dir == .Row && !node.box.wrap {
		sizes := make([]f32, count, ui.temp)
		kinds := make([]Size, count, ui.temp)
		prefs := make([]f32, count, ui.temp)
		mins := make([]f32, count, ui.temp)

		item_idx := 0
		for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
			child := &ui.nodes[child_idx]
			if !in_flow(child) do continue

			kinds[item_idx] = child.box.width
			prefs[item_idx] = child.pref_w
			mins[item_idx] = child.min_w
			sizes[item_idx] = main_size(child.box.width, child.pref_w, child.min_w, inner)
			item_idx += 1
		}

		gaps := total_gap(node.box.gap, count)
		flex_distribute(ui, sizes, kinds, prefs, mins, inner - gaps)

		item_idx = 0
		for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
			child := &ui.nodes[child_idx]
			if !in_flow(child) do continue

			child.w = sizes[item_idx]
			item_idx += 1
		}
	} else if node.box.dir == .Row {
		for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
			child := &ui.nodes[child_idx]
			if !in_flow(child) do continue

			width := main_size(child.box.width, child.pref_w, child.min_w, inner)
			if child.box.width.kind == .Grow {
				width = max(child.pref_w, child.min_w)
			}
			child.w = min(width, inner)
		}
		wrap_grow(ui, node, inner)
	} else {
		stretch := node.box.align == .Stretch
		for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
			child := &ui.nodes[child_idx]
			if !in_flow(child) do continue

			child.w = cross_size(
				child,
				child.box.width,
				child.pref_w,
				child.min_w,
				inner,
				stretch || starts_rtl(child),
			)
		}
	}

	for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
		child := &ui.nodes[child_idx]
		if .Layer in child.flags do continue

		if child.box.position == .Absolute {
			child.w = cross_size(child, child.box.width, child.pref_w, child.min_w, inner, false)
		}
		distribute_w(ui, child_idx)
	}
}

@(private)
wrap_grow :: proc(ui: ^UI, node: ^Node, inner: f32) {
	child_idx := node.first
	for child_idx >= 0 {
		for child_idx >= 0 && !in_flow(&ui.nodes[child_idx]) {
			child_idx = ui.nodes[child_idx].next
		}
		if child_idx < 0 do break

		first := child_idx
		last := child_idx
		used: f32
		line_count := 0
		for child_idx >= 0 {
			child := &ui.nodes[child_idx]
			if !in_flow(child) {
				child_idx = child.next
				continue
			}

			add := child.w
			if line_count > 0 {
				add += node.box.gap
			}
			if line_count > 0 && used + add > inner + 0.01 {
				break
			}

			used += add
			line_count += 1
			last = child_idx
			child_idx = child.next
		}

		remaining := inner - used

		total_weight: f32
		for line_idx := first; line_idx >= 0; line_idx = ui.nodes[line_idx].next {
			child := &ui.nodes[line_idx]
			if in_flow(child) && child.box.width.kind == .Grow {
				total_weight += grow_weight(child.box.width)
			}
			if line_idx == last do break
		}

		if remaining > 0 && total_weight > 0 {
			for line_idx := first; line_idx >= 0; line_idx = ui.nodes[line_idx].next {
				child := &ui.nodes[line_idx]
				if in_flow(child) && child.box.width.kind == .Grow {
					weight := grow_weight(child.box.width)
					child.w = clamp_size(
						child.box.width,
						child.w + remaining * weight / total_weight,
					)
				}
				if line_idx == last do break
			}
		}
	}
}

@(private)
measure_h :: proc(ui: ^UI, node_idx: i32) {
	node := &ui.nodes[node_idx]
	for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
		if .Layer in ui.nodes[child_idx].flags do continue

		measure_h(ui, child_idx)
	}

	node = &ui.nodes[node_idx]
	padding := node.box.padding.top + node.box.padding.bottom

	pref, min_size: f32
	switch node.kind {
	case .Text:
		if node.rich != nil {
			pref = node.rich.height
		} else if node.layout != nil {
			pref = node.layout.height
		}
		min_size = pref

	case .Box:
		if .Grid in node.flags {
			rows := grid_rows(ui, node)
			node.row_heights = rows
			row_gap := row_gap_of(node)
			for row_h in rows {
				pref += row_h
			}
			if len(rows) > 1 {
				pref += row_gap * f32(len(rows) - 1)
			}
			min_size = pref
		} else if node.box.dir == .Row && node.box.wrap {
			inner_w := node.w - node.box.padding.left - node.box.padding.right
			pref = wrap_height(ui, node, inner_w, false)
			min_size = pref
		} else if node.box.dir == .Row {
			for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
				child := &ui.nodes[child_idx]
				if !in_flow(child) do continue

				pref = max(pref, child.pref_h)
				min_size = max(min_size, child.min_h)
			}
		} else {
			count := 0
			for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
				child := &ui.nodes[child_idx]
				if !in_flow(child) do continue

				count += 1

				if child.box.height.kind == .Percent {
					pref += child.min_h
				} else {
					pref += child.pref_h
				}
				min_size += child.min_h
			}

			if count > 1 {
				pref += node.box.gap * f32(count - 1)
				min_size += node.box.gap * f32(count - 1)
			}
		}

		image_size, intrinsic := intrinsic_size(ui, node)
		if intrinsic && node.box.height.kind == .Fit {
			pref = image_size.y
			if image_size.x > 0 && node.w > 0 {
				inner_w := max(0, node.w - node.box.padding.left - node.box.padding.right)
				pref = inner_w * image_size.y / image_size.x
			}
			min_size = pref
		}

		if .Scroll_Y in node.flags do min_size = 0
	}

	pref += padding
	min_size += padding
	node.pref_h, node.min_h = apply_size(node.box.height, pref, min_size)
	if .Size in transition_properties(node.box.transition) {
		values := [1]f32{node.pref_h}
		shown := layout_tween(ui, node, SIZE_H_TAG, values[:], .Size)
		node.natural_h = max(node.pref_h, pref)
		node.pref_h = shown[0]
		node.min_h = min(node.min_h, shown[0])
		if node.box.height.kind == .Fixed {
			node.box.height.value = shown[0]
		}
	}
}

@(private)
grid_rows :: proc(ui: ^UI, node: ^Node) -> []f32 {
	column_count := max(1, len(node.tracks))
	rows := make([dynamic]f32, 0, 8, ui.temp)

	column := 0
	row_h: f32
	started := false
	for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
		child := &ui.nodes[child_idx]
		if !in_flow(child) do continue

		span := clamp(child.box.span, 1, column_count)
		if column + span > column_count || (started && column == 0) {
			append(&rows, row_h)
			row_h = 0
			column = 0
		}

		started = true
		row_h = max(row_h, child.pref_h)
		column += span
		if column >= column_count do column = 0
	}

	if started do append(&rows, row_h)
	return rows[:]
}

@(private)
wrap_height :: proc(ui: ^UI, node: ^Node, inner: f32, place_children: bool) -> f32 {
	total: f32
	line_total := 0
	row_gap := row_gap_of(node)
	y := node.y + node.box.padding.top

	child_idx := node.first
	for child_idx >= 0 {
		for child_idx >= 0 && !in_flow(&ui.nodes[child_idx]) {
			child_idx = ui.nodes[child_idx].next
		}
		if child_idx < 0 do break

		first := child_idx
		last := child_idx
		used: f32
		line_count := 0
		line_h: f32
		for child_idx >= 0 {
			child := &ui.nodes[child_idx]
			if !in_flow(child) {
				child_idx = child.next
				continue
			}

			add := child.w
			if line_count > 0 {
				add += node.box.gap
			}
			if line_count > 0 && used + add > inner + 0.01 {
				break
			}

			used += add
			line_count += 1

			child_h := child.pref_h
			if place_children do child_h = child.h
			line_h = max(line_h, child_h)

			last = child_idx
			child_idx = child.next
		}

		if place_children {
			free := inner - used
			x := node.x + node.box.padding.left

			extra: f32
			switch node.box.justify {
			case .Start:
			case .Center:
				x += free / 2
			case .End:
				x += free
			case .Between:
				if line_count > 1 {
					extra = free / f32(line_count - 1)
				}
			}

			for line_idx := first; line_idx >= 0; line_idx = ui.nodes[line_idx].next {
				child := &ui.nodes[line_idx]
				if in_flow(child) {
					if node.box.align == .Stretch {
						child.h = line_h
					}
					child.x = x
					child.y = y + align_off(node.box.align, line_h, child.h)
					x += child.w + node.box.gap + extra
				}
				if line_idx == last do break
			}
			y += line_h + row_gap
		}

		if line_total > 0 do total += row_gap
		total += line_h
		line_total += 1
	}
	return total
}

@(private)
starts_rtl :: proc(node: ^Node) -> bool {
	if node.kind != .Text do return false

	if node.layout != nil && len(node.layout.lines) > 0 {
		return node.layout.lines[0].rtl
	}
	if node.rich != nil && len(node.rich.lines) > 0 {
		return node.rich.lines[0].rtl
	}
	return false
}

@(private)
align_off :: proc(align: Align, space, size: f32) -> f32 {
	switch align {
	case .Start, .Stretch:
		return 0
	case .Center:
		return (space - size) / 2
	case .End:
		return space - size
	}
	return 0
}

@(private)
distribute_h :: proc(ui: ^UI, node_idx: i32) {
	node := &ui.nodes[node_idx]
	if node.kind == .Text do return

	padding := node.box.padding.top + node.box.padding.bottom
	inner := max(0, max(node.h, node.natural_h) - padding)

	count := 0
	for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
		if in_flow(&ui.nodes[child_idx]) {
			count += 1
		}
	}

	if .Grid in node.flags {
		column_count := max(1, len(node.tracks))
		column := 0
		row := 0
		started := false
		for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
			child := &ui.nodes[child_idx]
			if !in_flow(child) do continue

			span := clamp(child.box.span, 1, column_count)
			if column + span > column_count || (started && column == 0) {
				if started do row += 1
				column = 0
			}
			started = true

			row_h := child.pref_h
			if row < len(node.row_heights) {
				row_h = node.row_heights[row]
			}

			stretch := node.box.align == .Stretch
			child.h = cross_size(
				child,
				child.box.height,
				child.pref_h,
				child.min_h,
				row_h,
				stretch,
			)

			column += span
			if column >= column_count do column = 0
		}
	} else if node.box.dir == .Column {
		sizes := make([]f32, count, ui.temp)
		kinds := make([]Size, count, ui.temp)
		prefs := make([]f32, count, ui.temp)
		mins := make([]f32, count, ui.temp)

		item_idx := 0
		for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
			child := &ui.nodes[child_idx]
			if !in_flow(child) do continue

			kinds[item_idx] = child.box.height
			prefs[item_idx] = child.pref_h
			mins[item_idx] = child.min_h
			sizes[item_idx] = main_size(child.box.height, child.pref_h, child.min_h, inner)
			item_idx += 1
		}

		gaps := total_gap(node.box.gap, count)
		if .Scroll_Y in node.flags {
			for kind, kind_idx in kinds {
				if kind.kind == .Grow {
					sizes[kind_idx] = max(prefs[kind_idx], mins[kind_idx])
				}
			}
		} else {
			flex_distribute(ui, sizes, kinds, prefs, mins, inner - gaps)
		}

		item_idx = 0
		for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
			child := &ui.nodes[child_idx]
			if !in_flow(child) do continue

			child.h = sizes[item_idx]
			item_idx += 1
		}
	} else if node.box.wrap {
		for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
			child := &ui.nodes[child_idx]
			if !in_flow(child) do continue

			child.h = cross_size(
				child,
				child.box.height,
				child.pref_h,
				child.min_h,
				child.pref_h,
				false,
			)
		}
	} else {
		stretch := node.box.align == .Stretch
		for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
			child := &ui.nodes[child_idx]
			if !in_flow(child) do continue

			child.h = cross_size(
				child,
				child.box.height,
				child.pref_h,
				child.min_h,
				inner,
				stretch,
			)
		}
	}

	for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
		child := &ui.nodes[child_idx]
		if .Layer in child.flags do continue

		if child.box.position == .Absolute {
			child.h = cross_size(child, child.box.height, child.pref_h, child.min_h, inner, false)
		}
		distribute_h(ui, child_idx)
	}
}

@(private)
place :: proc(ui: ^UI, node_idx: i32) {
	node := &ui.nodes[node_idx]
	if node.kind == .Text do return
	if .Rows in node.flags && rows_place(ui, node_idx) do return

	padding_left := node.box.padding.left
	padding_top := node.box.padding.top
	inner_w := max(0, node.w - padding_left - node.box.padding.right)
	inner_h := max(0, node.h - padding_top - node.box.padding.bottom)
	content_x := node.x + padding_left
	content_y := node.y + padding_top

	count := 0
	for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
		if in_flow(&ui.nodes[child_idx]) {
			count += 1
		}
	}

	if .Grid in node.flags {
		column_count := max(1, len(node.tracks))
		row_gap := row_gap_of(node)
		column := 0
		row := 0
		y := content_y
		started := false
		for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
			child := &ui.nodes[child_idx]
			if !in_flow(child) do continue

			span := clamp(child.box.span, 1, column_count)
			if column + span > column_count || (started && column == 0) {
				if started {
					finished_row_h: f32 = 0
					if row < len(node.row_heights) {
						finished_row_h = node.row_heights[row]
					}
					y += finished_row_h + row_gap
					row += 1
				}
				column = 0
			}
			started = true

			x := content_x
			for track_idx in 0 ..< column {
				x += node.tracks[track_idx] + node.box.gap
			}

			row_h := child.h
			if row < len(node.row_heights) {
				row_h = node.row_heights[row]
			}

			child.x = x
			child.y = y + align_off(node.box.align, row_h, child.h)

			column += span
			if column >= column_count do column = 0
		}
	} else if node.box.dir == .Row && node.box.wrap {
		wrap_height(ui, node, inner_w, true)
	} else {
		is_row := node.box.dir == .Row

		used: f32
		for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
			child := &ui.nodes[child_idx]
			if !in_flow(child) do continue

			if is_row {
				used += child.w
			} else {
				used += child.h
			}
		}
		if count > 1 {
			used += node.box.gap * f32(count - 1)
		}

		space := inner_h
		if is_row do space = inner_w
		free := space - used

		offset: f32
		extra: f32
		switch node.box.justify {
		case .Start:
		case .Center:
			offset = free / 2
		case .End:
			offset = free
		case .Between:
			if count > 1 {
				extra = max(0, free) / f32(count - 1)
			}
		}

		scrolls := .Scroll_X in node.flags || .Scroll_Y in node.flags
		if free < 0 && scrolls {
			offset = 0
		}

		for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
			child := &ui.nodes[child_idx]
			if !in_flow(child) do continue

			if is_row {
				child.x = content_x + offset
				child.y = content_y + align_off(node.box.align, inner_h, child.h)
				offset += child.w + node.box.gap + extra
			} else {
				child.y = content_y + offset
				child.x = content_x + align_off(node.box.align, inner_w, child.w)
				offset += child.h + node.box.gap + extra
			}
		}
	}

	right, bottom: f32
	for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
		child := &ui.nodes[child_idx]
		if !in_flow(child) do continue

		right = max(right, child.x + child.w - content_x)
		bottom = max(bottom, child.y + child.h - content_y)
	}
	node.content_w = right + padding_left + node.box.padding.right
	node.content_h = bottom + padding_top + node.box.padding.bottom

	for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
		child := &ui.nodes[child_idx]
		if .Layer in child.flags do continue

		if child.box.position == .Absolute {
			child.x =
				node.x +
				child.box.anchor.x * node.w -
				child.box.pivot.x * child.w +
				child.box.offset.x
			child.y =
				node.y +
				child.box.anchor.y * node.h -
				child.box.pivot.y * child.h +
				child.box.offset.y
		}
		move_child(ui, node, child)
		if child.box.position != .Absolute && node.scroll != {} {
			shift_tree(ui, child_idx, -node.scroll)
		}
		if child.box.position == .Sticky {
			stick(ui, node_idx, child)
		}
		place(ui, child_idx)
	}
}

@(private)
move_child :: proc(ui: ^UI, node, child: ^Node) {
	if .Position in transition_properties(child.box.transition) {
		values := [2]f32{child.x - node.x, child.y - node.y}
		shown := layout_tween(ui, child, POSITION_TAG, values[:], .Position)
		child.x = node.x + shown[0]
		child.y = node.y + shown[1]
	}
	child.x += child.box.translate.x
	child.y += child.box.translate.y
}

// Holds a sticky child at the top of the nearest scroll area until its parent's end, or the next
// sticky sibling, pushes it out.
@(private)
stick :: proc(ui: ^UI, parent_idx: i32, child: ^Node) {
	scroller := parent_idx
	for scroller >= 0 && !(.Scroll_Y in ui.nodes[scroller].flags) {
		scroller = ui.nodes[scroller].parent
	}
	if scroller < 0 do return

	parent := &ui.nodes[parent_idx]
	top := ui.nodes[scroller].y
	end := parent.y + parent.h
	if scroller == parent_idx {
		end = parent.y - parent.scroll.y + parent.content_h
	}
	bottom := end - parent.box.padding.bottom - child.h
	for next_idx := child.next; next_idx >= 0; next_idx = ui.nodes[next_idx].next {
		next := &ui.nodes[next_idx]
		if next.box.position != .Sticky do continue

		bottom = min(bottom, next.y - parent.scroll.y - parent.box.gap - child.h)
		break
	}
	child.y = max(child.y, min(top, bottom))
}

@(private)
shift_tree :: proc(ui: ^UI, node_idx: i32, delta: Vec2) {
	ui.nodes[node_idx].x += delta.x
	ui.nodes[node_idx].y += delta.y
}

layout :: proc(ui: ^UI) {
	zone(.Layout)

	if len(ui.nodes) == 0 do return

	measure_w(ui, 0)
	root := &ui.nodes[0]
	root.w = ui.size.x
	distribute_w(ui, 0)

	measure_h(ui, 0)
	root = &ui.nodes[0]
	root.h = ui.size.y
	distribute_h(ui, 0)

	root = &ui.nodes[0]
	root.x = 0
	root.y = 0
	place(ui, 0)
	if ui.rtl do mirror_tree(ui, 0)

	for layer in ui.layers {
		layout_layer(ui, layer)
		if ui.rtl do mirror_tree(ui, layer.node)
	}
}

// Flips a placed subtree around its root's vertical centre line, leaving text inside each box as is.
// Layers inside it are skipped: they get their own pass once placed.
@(private)
mirror_tree :: proc(ui: ^UI, root_idx: i32) {
	mirror_sides :: proc(node: ^Node) {
		node.box.padding.left, node.box.padding.right =
			node.box.padding.right, node.box.padding.left
		sides := &node.box.border_sides
		sides.left, sides.right = sides.right, sides.left
	}

	root := &ui.nodes[root_idx]
	axis := 2 * root.x + root.w
	mirror_sides(root)
	end := root.end
	for node_idx := root_idx + 1; node_idx <= end; node_idx += 1 {
		node := &ui.nodes[node_idx]
		if .Layer in node.flags {
			node_idx = node.end
			continue
		}
		node.x = axis - node.x - node.w
		mirror_sides(node)
	}
}

// Moves every edge onto a device pixel, so 1 px borders and lines stay crisp and text starts on
// a pixel at any scale. Both edges round on their own, so neighbours that touch keep touching.
@(private)
snap_to_pixels :: proc(ui: ^UI) {
	density: f32 = 1
	if ui.density > 0 do density = ui.density
	for &node in ui.nodes {
		left := math.round(node.x * density) / density
		top := math.round(node.y * density) / density
		// Text keeps its measured size so a rounded-down width never rewraps it.
		if node.kind != .Text {
			if node.w > 0 {
				right := math.round((node.x + node.w) * density) / density
				node.w = right - left
			}
			if node.h > 0 {
				bottom := math.round((node.y + node.h) * density) / density
				node.h = bottom - top
			}
		}
		node.x = left
		node.y = top
	}
}

@(private)
find_node :: proc(ui: ^UI, id: Id) -> i32 {
	for node, node_idx in ui.nodes {
		if node.id == id do return i32(node_idx)
	}
	return -1
}

node_rect :: proc(node: ^Node) -> Rect {
	return {node.x, node.y, node.w, node.h}
}

LAYER_MARGIN :: 8
LAYER_MIN_HEIGHT :: 40

@(private)
layout_layer :: proc(ui: ^UI, layer: Layer) {
	node_idx := layer.node
	margin: f32 = LAYER_MARGIN
	view_w := ui.size.x
	view_h := ui.size.y

	measure_w(ui, node_idx)
	node := &ui.nodes[node_idx]

	anchor := layer.anchor
	anchor_rect := anchor.rect
	if anchor.to != 0 {
		if anchor_idx := find_node(ui, anchor.to); anchor_idx >= 0 {
			anchor_rect = node_rect(&ui.nodes[anchor_idx])
		} else if previous, ok := prev_get(ui, anchor.to); ok {
			anchor_rect = previous.rect
		}
	}

	if anchor.mode == .Fill {
		node.w = view_w
	} else {
		width := node.pref_w
		if anchor.match_width {
			width = max(width, anchor_rect.w)
		}
		node.w = min(width, view_w - 2 * margin)
	}

	distribute_w(ui, node_idx)
	measure_h(ui, node_idx)
	node = &ui.nodes[node_idx]

	w := node.w
	h := node.pref_h
	x, y: f32
	switch anchor.mode {
	case .Fill:
		x = 0
		y = 0
		h = view_h
	case .Point, .Rect:
		side := anchor.side
		if ui.rtl {
			#partial switch side {
			case .Left:
				side = .Right
			case .Right:
				side = .Left
			}
			#partial switch anchor.align {
			case .Start:
				anchor.align = .End
			case .End:
				anchor.align = .Start
			}
		}
		if anchor.mode == .Point {
			anchor_rect = {anchor.rect.x, anchor.rect.y, 0, 0}
		}

		below := view_h - margin - (anchor_rect.y + anchor_rect.h + anchor.offset)
		above := anchor_rect.y - anchor.offset - margin
		right_space := view_w - margin - (anchor_rect.x + anchor_rect.w + anchor.offset)
		left_space := anchor_rect.x - anchor.offset - margin

		space := [Side]f32 {
			.Bottom = below,
			.Top    = above,
			.Right  = right_space,
			.Left   = left_space,
		}
		opposite := [Side]Side {
			.Bottom = .Top,
			.Top    = .Bottom,
			.Right  = .Left,
			.Left   = .Right,
		}
		size := w
		if side == .Bottom || side == .Top do size = h
		other := opposite[side]
		if size > space[side] {
			switch anchor.placement {
			case .Default, .Flip:
				if space[other] > space[side] {
					side = other
				}
			case .Flip_Shift:
				if size <= space[other] {
					side = other
				}
			case .Shift:
			}
		}
		shift :=
			anchor.placement == .Shift || (anchor.placement == .Flip_Shift && size > space[side])

		switch side {
		case .Bottom:
			y = anchor_rect.y + anchor_rect.h + anchor.offset
			if shift {
				h = min(h, view_h - 2 * margin)
			} else {
				h = min(h, max(below, LAYER_MIN_HEIGHT))
			}
		case .Top:
			if shift {
				h = min(h, view_h - 2 * margin)
			} else {
				h = min(h, max(above, LAYER_MIN_HEIGHT))
			}
			y = anchor_rect.y - anchor.offset - h
		case .Right:
			x = anchor_rect.x + anchor_rect.w + anchor.offset
		case .Left:
			x = anchor_rect.x - anchor.offset - w
		}

		if side == .Bottom || side == .Top {
			switch anchor.align {
			case .Start, .Stretch:
				x = anchor_rect.x
			case .Center:
				x = anchor_rect.x + (anchor_rect.w - w) / 2
			case .End:
				x = anchor_rect.x + anchor_rect.w - w
			}
		} else {
			h = min(h, view_h - 2 * margin)
			switch anchor.align {
			case .Start, .Stretch:
				y = anchor_rect.y
			case .Center:
				y = anchor_rect.y + (anchor_rect.h - h) / 2
			case .End:
				y = anchor_rect.y + anchor_rect.h - h
			}
			y += anchor.cross
		}

		x = clamp(x, margin, max(margin, view_w - margin - w))
		y = clamp(y, margin, max(margin, view_h - margin - h))
	}

	node.h = h
	if h < node.pref_h - 0.5 {
		node.flags += {.Clip}
	}

	distribute_h(ui, node_idx)
	node = &ui.nodes[node_idx]
	node.x = x + node.box.translate.x
	node.y = y + node.box.translate.y
	place(ui, node_idx)
}
