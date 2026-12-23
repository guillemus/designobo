package dui

import "core:math"
import "core:slice"

@(private)
in_flow :: #force_inline proc(node: ^Node) -> bool {
	return .Layer not_in node.flags && node.position != .Absolute
}

@(private)
grow_weight :: #force_inline proc(size: Size) -> f32 {
	if size.value > 0 do return size.value

	return 1
}

@(private)
grow_weight_val :: #force_inline proc(v: f32) -> f32 {
	if v > 0 do return v

	return 1
}

@(private)
row_gap_of :: #force_inline proc(ui: ^UI, node: ^Node) -> f32 {
	if node.extra_idx >= 0 {
		rg := ui.node_extras[node.extra_idx].row_gap
		if rg > 0 do return rg
	}
	return node.gap
}

@(private)
total_gap :: #force_inline proc(gap: f32, count: int) -> f32 {
	if count > 1 {
		return gap * f32(count - 1)
	}
	return 0
}

@(private)
apply_size :: #force_inline proc(size: Size, pref, min_size: f32) -> (f32, f32) {
	pref_out := pref
	min_out := min_size
	switch size.kind {
	case .Fixed:
		return size.value, size.value
	case .Percent:
		smallest := max(size.min, 0)
		return smallest, smallest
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
clamp_size :: #force_inline proc(size: Size, value: f32) -> f32 {
	clamped := max(value, size.min)
	if size.max > 0 {
		clamped = min(clamped, size.max)
	}
	return clamped
}

@(private)
GRID_COLUMNS_MAX :: 4096

@(private)
grid_count :: proc(ui: ^UI, node: ^Node, inner: f32) -> int {
	ex := node_extra(ui, node)
	if ex != nil && len(ex.columns) > 0 do return len(ex.columns)

	gap := node.gap
	fill_min := ex.fill_min if ex != nil else 0
	step := fill_min + gap
	if step <= 0 do return 1

	// No column is thinner than a pixel, and a width can be past what an int holds.
	return int(clamp(math.floor((inner + gap) / step), 1, clamp(inner, 1, GRID_COLUMNS_MAX)))
}

@(private)
node_span :: #force_inline proc(ui: ^UI, node: ^Node, column_count: int) -> int {
	invariant(column_count > 0, "dui: grid span measured with no columns")
	span := 1
	if node.extra_idx >= 0 {
		span = int(ui.node_extras[node.extra_idx].span)
	}
	return clamp(span, 1, column_count)
}

@(private)
measure_text_w :: #force_inline proc(ui: ^UI, node: ^Node) {
	padding := node.pad.left + node.pad.right
	nt := &ui.node_texts[node.text_idx]
	pref, min_size: f32
	if nt.spans != nil {
		rich_layout := layout_rich_node(ui, node, 0)
		nt.rich = rich_layout
		pref = rich_layout.width + padding
		min_width := rich_layout.width
		if .Wrap in node.bits do min_width = rich_layout.max_word
		min_size = min_width + padding
	} else {
		if ui.locale.pseudo && .Selectable not_in node.bits {
			nt.text = pseudo_text(nt.text, ui.temp)
		}
		text_layout := layout_text(ui, nt.text, nt.style, 0, ui.temp)
		nt.layout = text_layout
		pref = text_layout.width
		if .Wrap in node.bits {
			min_size = text_layout.max_word
		} else if .Clip not_in node.bits {
			min_size = text_layout.width
		}
		pref += padding
		min_size += padding
	}

	if .Has_Bounds not_in node.bits {
		switch node.width_kind {
		case .Fixed:
			node.pref_s, node.min_s = node.width_val, node.width_val
		case .Percent:
			node.pref_s, node.min_s = 0, 0
		case .Fit, .Grow:
			node.pref_s, node.min_s = pref, min_size
		}
	} else {
		node.pref_s, node.min_s = apply_size(node_width(ui, node), pref, min_size)
	}
	invariant(node.pref_s >= node.min_s - 0.01, "dui: preferred width is below minimum width")
}

@(private)
measure_w_fresh :: #force_no_inline proc(ui: ^UI, node_idx: i32) {
	nodes := ui.nodes[:]
	node := &nodes[node_idx]
	if node.kind == .Text {
		measure_text_w(ui, node)
		return
	}
	if .Memo_Hit in node.bits {
		cache, ok := ui.memos[node.id]
		invariant(ok, "dui: memo hit node has no memo cache")
		if ok {
			invariant(cache.pref_w >= cache.min_w - 0.01, "dui: memo preferred width is below minimum width")
			node.pref_s = cache.pref_w
			node.min_s = cache.min_w
			return
		}
	}
	is_memo_rec := .Memo_Record in node.bits
	defer if is_memo_rec {
		cache, ok := ui.memos[node.id]
		invariant(ok, "dui: memo record node has no memo cache")
		if ok {
			cache.pref_w = node.pref_s
			cache.min_w = node.min_s
		}
	}

	// Fixed-width box without bounds or size transition: measure children in one loop, skip aggregation.
	if node.width_kind == .Fixed &&
	   node.bits & {.Has_Bounds, .Has_Size_Trans} == {} &&
	   .Grid not_in node.flags {
		for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
			child := &nodes[child_idx]
			if .Layer in child.flags do continue
			if child.kind == .Text {
				measure_text_w(ui, child)
			} else {
				measure_w(ui, child_idx)
			}
		}
		node.pref_s, node.min_s = node.width_val, node.width_val
		return
	}

	padding := node.pad.left + node.pad.right
	pref, min_size: f32

	if .Grid in node.flags {
		for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
			child := &nodes[child_idx]
			if .Layer in child.flags do continue
			if child.kind == .Text {
				measure_text_w(ui, child)
			} else {
				measure_w(ui, child_idx)
			}
		}
		ex := node_extra(ui, node)
		if ex != nil && len(ex.columns) > 0 {
			column_count := len(ex.columns)
			column_prefs := make([]f32, column_count, ui.temp)
			column_mins := make([]f32, column_count, ui.temp)

			column := 0
			for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
				child := &nodes[child_idx]
				if !in_flow(child) do continue

				span := node_span(ui, child, column_count)
				if column + span > column_count {
					column = 0
				}
				add_cell_widths(ui, child, span, column_prefs[column:], column_mins[column:])
				own_width := child.width_kind == .Fit || child.width_kind == .Grow
				if own_width && child.kind != .Text && .Culled not_in child.flags && !ui.no_cull {
					cell_width_note(ui, child)
				}
				column += span
				invariant(column <= column_count, "dui: grid column cursor passed the last column")
			}

			for column_size, column_idx in ex.columns {
				if column_size.kind == .Fixed {
					column_prefs[column_idx] = column_size.value
					column_mins[column_idx] = column_size.value
				}
				pref += column_prefs[column_idx]
				min_size += column_mins[column_idx]
			}

			pref += node.gap * f32(column_count - 1)
			min_size += node.gap * f32(column_count - 1)
		} else {
			for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
				child := &nodes[child_idx]
				if !in_flow(child) do continue

				pref = max(pref, child.pref_s)
				min_size = max(min_size, child.min_s)
			}
			if ex != nil do pref = max(pref, ex.fill_min)
		}
	} else if node.dir == .Row {
		count := 0
		wrap := .Wrap in node.bits
		for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
			child := &nodes[child_idx]
			if .Layer in child.flags do continue
			if child.kind == .Text {
				measure_text_w(ui, child)
			} else {
				measure_w(ui, child_idx)
			}
			if child.position == .Absolute do continue

			count += 1
			child_pref := child.pref_s
			if child.width_kind == .Percent {
				child_pref = child.min_s
			}
			pref += child_pref

			if wrap {
				min_size = max(min_size, child.min_s)
			} else {
				min_size += child.min_s
			}
		}

		if count > 1 {
			g := node.gap * f32(count - 1)
			pref += g
			if !wrap {
				min_size += g
			}
		}
	} else {
		for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
			child := &nodes[child_idx]
			if .Layer in child.flags do continue
			if child.kind == .Text {
				measure_text_w(ui, child)
			} else {
				measure_w(ui, child_idx)
			}
			if child.position == .Absolute do continue

			pref = max(pref, child.pref_s)
			min_size = max(min_size, child.min_s)
		}
	}

	if .Intrinsic in node.flags {
		image_size, intrinsic := intrinsic_size(ui, node)
		if intrinsic && node.width_kind == .Fit {
			pref = image_size.x
			if node.height_kind == .Fixed && image_size.y > 0 {
				inner_h := max(0, node.height_val - node.pad.top - node.pad.bottom)
				pref = inner_h * image_size.x / image_size.y
			}
			min_size = 0
		}
	}

	// A gap or padding below zero pulls in what is there, at most to nothing.
	pref = max(pref + padding, 0)
	min_size = clamp(min_size + padding, 0, pref)
	// A scroller clips what it holds, as CSS's overflow does: squeezed, it stays inside its
	// parent with its bar in view rather than pushing both past the window's edge.
	if .Scroll_X in node.flags || .Scroll_Y in node.flags do min_size = clamp(padding, 0, pref)

	if .Has_Bounds not_in node.bits {
		switch node.width_kind {
		case .Fixed:
			node.pref_s, node.min_s = node.width_val, node.width_val
		case .Percent:
			node.pref_s, node.min_s = 0, 0
		case .Fit, .Grow:
			node.pref_s, node.min_s = pref, min_size
		}
	} else {
		node.pref_s, node.min_s = apply_size(node_width(ui, node), pref, min_size)
	}

	if .Has_Size_Trans in node.bits {
		values := [1]f32{node.pref_s}
		shown := layout_tween(ui, node, SIZE_W_TAG, values[:], .Size)
		ex := node_extra_mut(ui, node)
		ex.natural_w = node.pref_s
		node.pref_s = shown[0]
		node.min_s = min(node.min_s, shown[0])
		if node.width_kind == .Fixed {
			node.width_val = shown[0]
		}
	}
	invariant(node.pref_s >= node.min_s - 0.01, "dui: preferred width is below minimum width")
}

@(private)
main_size :: #force_inline proc(size: Size, pref, min_size, inner: f32) -> f32 {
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
flex_distribute_tracks :: proc(sizes: []f32, kinds: []Size, mins: []f32, inner: f32) {
	invariant(len(sizes) == len(kinds), "dui: flex track sizes and kinds differ in length")
	invariant(len(sizes) == len(mins), "dui: flex track sizes and mins differ in length")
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

	when DUI_ASSERTS {
		for kind, item_idx in kinds {
			if kind.kind == .Fit {
				invariant(sizes[item_idx] >= mins[item_idx] - 0.01, "dui: fit track shrank below its minimum")
			}
			if kind.kind == .Grow && kind.max > 0 {
				grow_limit := max(kind.max, mins[item_idx])
				invariant(sizes[item_idx] <= grow_limit + 0.01, "dui: grow track grew past its maximum")
			}
		}
	}
}

@(private)
holds_culled :: proc(ui: ^UI, node: ^Node) -> bool {
	if len(ui.cull_items) == 0 || node.first < 0 do return false

	for &inner in ui.nodes[node.first:node.end + 1] {
		if .Culled in inner.flags do return true
	}
	return false
}

@(private)
cell_width_note :: proc(ui: ^UI, cell: ^Node) {
	if cell.id in ui.cell_widths && holds_culled(ui, cell) do return

	ui.cell_widths[cell.id] = {cell.pref_s, cell.min_s}
}

// The widths a child asks of the columns of its grid, the first of them the one it is in.
@(private)
add_cell_widths :: proc(ui: ^UI, child: ^Node, span: int, column_prefs, column_mins: []f32) {
	invariant(len(column_prefs) == len(column_mins), "dui: grid column prefs and mins differ in length")
	if .Culled in child.flags {
		grid_run := ui.node_extras[child.extra_idx].grid_run
		if grid_run > 0 {
			invariant(int(grid_run) <= len(ui.grid_runs), "dui: grid run index is out of range")
			run_columns := ui.grid_runs[grid_run - 1].columns
			invariant(len(run_columns) <= len(column_prefs), "dui: grid run has more columns than the grid")
			for run_width, run_column in run_columns {
				column_prefs[run_column] = max(column_prefs[run_column], run_width.pref)
				column_mins[run_column] = max(column_mins[run_column], run_width.min)
			}
			return
		}
	}
	if span != 1 do return

	width := Cell_Width{child.pref_s, child.min_s}
	if .Culled in child.flags {
		width = culled_cell_width(ui, child.id, node_width(ui, child))
	} else if holds_culled(ui, child) {
		// What is left out of it takes the width it was given, not the least it can do with.
		width = ui.cell_widths[child.id] or_else width
	}
	column_prefs[0] = max(column_prefs[0], width.pref)
	column_mins[0] = max(column_mins[0], width.min)
}

@(private)
grid_tracks :: proc(ui: ^UI, node: ^Node, inner: f32) -> []f32 {
	column_count := grid_count(ui, node, inner)
	tracks := make([]f32, column_count, ui.temp)
	gap := node.gap
	ex := node_extra(ui, node)

	if ex == nil || len(ex.columns) == 0 {
		track_width := (inner - gap * f32(column_count - 1)) / f32(column_count)
		for &track in tracks {
			track = track_width
		}
		return tracks
	}

	column_prefs := make([]f32, column_count, ui.temp)
	column_mins := make([]f32, column_count, ui.temp)
	nodes := ui.nodes[:]

	column := 0
	for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
		child := &nodes[child_idx]
		if !in_flow(child) do continue

		span := node_span(ui, child, column_count)
		if column + span > column_count {
			column = 0
		}
		add_cell_widths(ui, child, span, column_prefs[column:], column_mins[column:])
		column += span
		invariant(column <= column_count, "dui: grid column cursor passed the last column")
	}

	for column_size, column_idx in ex.columns {
		tracks[column_idx] = main_size(
			column_size,
			column_prefs[column_idx],
			column_mins[column_idx],
			inner,
		)
	}

	columns_inner := inner - gap * f32(column_count - 1)
	flex_distribute_tracks(tracks, ex.columns, column_mins, columns_inner)
	return tracks
}

@(private)
cross_size :: #force_inline proc(size: Size, pref, min_size, inner: f32, stretch: bool) -> f32 {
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

	padding := node.pad.left + node.pad.right
	available := node.w - padding
	nt := &ui.node_texts[node.text_idx]

	if nt.rich != nil {
		if .Wrap in node.bits && available < nt.rich.width - 0.01 {
			nt.rich = layout_rich_node(ui, node, max(available, 1))
		}
		return
	}

	if nt.layout == nil do return

	too_wide := available < nt.layout.width - 0.01
	if .Wrap in node.bits {
		if too_wide {
			nt.layout = layout_text(ui, nt.text, nt.style, max(available, 1), ui.temp)
		}
	} else if .Clip in node.bits && too_wide {
		nt.layout = ellipsize(ui, nt, available)
		node.flags += {.Truncated}
		if .Truncation_Tip in node.bits && .Hit not_in node.flags {
			append(&ui.cut_texts, node.id)
		}
	}
}

@(private)
ellipsize :: proc(ui: ^UI, nt: ^Node_Text, available: f32) -> ^Text_Layout {
	text_layout := nt.layout
	if len(text_layout.lines) == 0 do return text_layout

	font := resolve_font(ui, nt.style)
	ellipsis := shape(ui, font, nt.style.size, "…")
	first_line := text_layout.lines[0]

	cut := first_line.start
	for cluster in first_line.shape.clusters {
		if cluster.x + cluster.w - first_line.x0 + ellipsis.width > available {
			break
		}

		cut = first_line.para_start + int(cluster.offset) + 1
		for cut < len(nt.text) && (nt.text[cut] & 0xC0) == 0x80 {
			cut += 1
		}
	}

	shortened := concat2(ui, nt.text[:min(cut, len(nt.text))], "…")
	return layout_text(ui, shortened, nt.style, 0, ui.temp)
}

concat2 :: proc(ui: ^UI, a, b: string) -> string {
	buffer := make([]u8, len(a) + len(b), ui.temp)
	copy(buffer, a)
	copy(buffer[len(a):], b)
	return string(buffer)
}

@(private)
distribute_w_fresh :: #force_no_inline proc(ui: ^UI, node_idx: i32) {
	nodes := ui.nodes[:]
	node := &nodes[node_idx]
	if node.kind == .Text {
		relayout_text(ui, node)
		return
	}
	if node.first < 0 do return

	padding := node.pad.left + node.pad.right
	base_w := node.w
	if .Has_Size_Trans in node.bits && node.extra_idx >= 0 {
		base_w = max(base_w, ui.node_extras[node.extra_idx].natural_w)
	}
	inner := max(0, base_w - padding)

	// Fast path: single-child non-grid box (e.g. cells, buttons, wrappers).
	if node.first == node.last && .Grid not_in node.flags {
		child_idx := node.first
		child := &nodes[child_idx]
		if .Layer in child.flags do return
		if child.position == .Absolute {
			child.w = cross_size(node_width(ui, child), child.pref_s, child.min_s, inner, false)
		} else if node.dir == .Row && .Wrap not_in node.bits {
			w_size := node_width(ui, child)
			sz := main_size(w_size, child.pref_s, child.min_s, inner)
			remaining := inner - sz
			if remaining > 0.01 && w_size.kind == .Grow {
				add := remaining
				if w_size.max > 0 && sz + add > w_size.max do add = max(0, w_size.max - sz)
				sz += add
			} else if remaining < -0.01 && w_size.kind == .Fit {
				shrinkable := max(0, sz - child.min_s)
				if shrinkable > 0 {
					sz -= shrinkable * min(1, -remaining / shrinkable)
				}
			}
			child.w = sz
		} else if node.dir == .Row {
			w_size := node_width(ui, child)
			width := main_size(w_size, child.pref_s, child.min_s, inner)
			if w_size.kind == .Grow do width = max(child.pref_s, child.min_s)
			width = min(width, inner)
			if w_size.kind == .Grow && inner - width > 0 {
				width = clamp_size(w_size, inner)
			}
			child.w = width
		} else {
			child.w = cross_size(
				node_width(ui, child),
				child.pref_s,
				child.min_s,
				inner,
				node.align == .Stretch || starts_rtl(ui, child),
			)
		}
		if child.kind == .Text {
			if child.bits & {.Wrap, .Clip} != {} {
				relayout_text(ui, child)
			}
		} else if child.first >= 0 {
			distribute_w(ui, child_idx)
		}
		return
	}

	if .Grid in node.flags {
		tracks := grid_tracks(ui, node, inner)
		ex := node_extra_mut(ui, node)
		ex.tracks = tracks
		column_count := len(tracks)

		column := 0
		for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
			child := &nodes[child_idx]
			if !in_flow(child) do continue

			span := node_span(ui, child, column_count)
			if column + span > column_count {
				column = 0
			}

			width: f32
			for track_idx in column ..< column + span {
				width += tracks[track_idx]
			}
			width += node.gap * f32(span - 1)
			if child.width_kind == .Fixed {
				width = min(width, child.width_val)
			}

			child.w = max(width, 0)
			column += span
			invariant(column <= column_count, "dui: grid column cursor passed the last column")
		}
	} else if node.dir == .Row && .Wrap not_in node.bits {
		// Zero-allocation in-place flex distribution along row width.
		count := 0
		used: f32
		grow_count := 0
		total_weight: f32
		any_grow_max := false
		shrinkable: f32

		for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
			child := &nodes[child_idx]
			if !in_flow(child) do continue

			count += 1
			w_size := node_width(ui, child)
			sz := main_size(w_size, child.pref_s, child.min_s, inner)
			child.w = sz
			used += sz
			if w_size.kind == .Grow {
				grow_count += 1
				total_weight += grow_weight(w_size)
				if w_size.max > 0 do any_grow_max = true
			} else if w_size.kind == .Fit {
				shrinkable += max(0, sz - child.min_s)
			}
		}

		remaining := inner - total_gap(node.gap, count) - used
		if remaining > 0.01 && grow_count > 0 {
			if !any_grow_max {
				inv_weight := remaining / total_weight
				for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
					child := &nodes[child_idx]
					if !in_flow(child) || child.width_kind != .Grow do continue
					child.w += grow_weight_val(child.width_val) * inv_weight
				}
			} else {
				for _ in 0 ..< 4 {
					tw: f32
					for child_idx := node.first;
					    child_idx >= 0;
					    child_idx = nodes[child_idx].next {
						child := &nodes[child_idx]
						if !in_flow(child) || child.width_kind != .Grow do continue
						w_size := node_width(ui, child)
						if w_size.max > 0 && child.w >= w_size.max do continue
						tw += grow_weight(w_size)
					}
					if tw <= 0 || remaining <= 0.01 do break

					given: f32
					for child_idx := node.first;
					    child_idx >= 0;
					    child_idx = nodes[child_idx].next {
						child := &nodes[child_idx]
						if !in_flow(child) || child.width_kind != .Grow do continue
						w_size := node_width(ui, child)
						if w_size.max > 0 && child.w >= w_size.max do continue
						add := remaining * grow_weight(w_size) / tw
						if w_size.max > 0 && child.w + add > w_size.max {
							add = w_size.max - child.w
						}
						child.w += add
						given += add
					}
					remaining -= given
				}
			}
		} else if remaining < -0.01 && shrinkable > 0 {
			shrink_factor := min(1, -remaining / shrinkable)
			for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
				child := &nodes[child_idx]
				if !in_flow(child) || child.width_kind != .Fit do continue
				child.w -= max(0, child.w - child.min_s) * shrink_factor
			}
		}
	} else if node.dir == .Row {
		any_grow := false
		for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
			child := &nodes[child_idx]
			if .Layer in child.flags do continue
			if child.position == .Absolute {
				child.w = cross_size(
					node_width(ui, child),
					child.pref_s,
					child.min_s,
					inner,
					false,
				)
			} else if child.width_kind == .Fixed {
				child.w = min(child.width_val, inner)
			} else {
				w_size := node_width(ui, child)
				width := main_size(w_size, child.pref_s, child.min_s, inner)
				if w_size.kind == .Grow {
					any_grow = true
					width = max(child.pref_s, child.min_s)
				}
				child.w = min(width, inner)
			}
			if child.width_kind != .Grow || child.position == .Absolute {
				if child.kind == .Text {
					if child.bits & {.Wrap, .Clip} != {} do relayout_text(ui, child)
				} else if child.first >= 0 {
					distribute_w(ui, child_idx)
				}
			}
		}
		if any_grow {
			wrap_grow(ui, node, inner)
			for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
				child := &nodes[child_idx]
				if .Layer in child.flags || child.width_kind != .Grow do continue
				if child.kind == .Text {
					if child.bits & {.Wrap, .Clip} != {} do relayout_text(ui, child)
				} else if child.first >= 0 {
					distribute_w(ui, child_idx)
				}
			}
		}
		return
	} else {
		stretch := node.align == .Stretch
		for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
			child := &nodes[child_idx]
			if .Layer in child.flags do continue
			if child.position == .Absolute {
				child.w = cross_size(
					node_width(ui, child),
					child.pref_s,
					child.min_s,
					inner,
					false,
				)
			} else if child.width_kind == .Fixed {
				child.w = child.width_val
			} else if child.width_kind == .Grow && .Has_Bounds not_in child.bits {
				child.w = inner
			} else {
				child.w = cross_size(
					node_width(ui, child),
					child.pref_s,
					child.min_s,
					inner,
					stretch || starts_rtl(ui, child),
				)
			}
			if child.kind == .Text {
				if child.bits & {.Wrap, .Clip} != {} do relayout_text(ui, child)
			} else if child.first >= 0 {
				distribute_w(ui, child_idx)
			}
		}
		return
	}

	for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
		child := &nodes[child_idx]
		if .Layer in child.flags do continue

		if child.position == .Absolute {
			child.w = cross_size(node_width(ui, child), child.pref_s, child.min_s, inner, false)
		}
		if child.kind == .Text {
			if child.bits & {.Wrap, .Clip} != {} {
				relayout_text(ui, child)
			}
		} else if child.first >= 0 {
			distribute_w(ui, child_idx)
		}
	}
}

@(private)
wrap_grow :: proc(ui: ^UI, node: ^Node, inner: f32) {
	nodes := ui.nodes[:]
	child_idx := node.first
	for child_idx >= 0 {
		for child_idx >= 0 && !in_flow(&nodes[child_idx]) {
			child_idx = nodes[child_idx].next
		}
		if child_idx < 0 do break

		first := child_idx
		last := child_idx
		used: f32
		line_count := 0
		total_weight: f32
		for child_idx >= 0 {
			child := &nodes[child_idx]
			if !in_flow(child) {
				child_idx = child.next
				continue
			}

			add := child.w
			if line_count > 0 {
				add += node.gap
			}
			if line_count > 0 && used + add > inner + 0.01 {
				break
			}

			used += add
			line_count += 1
			if child.width_kind == .Grow {
				total_weight += grow_weight_val(child.width_val)
			}
			last = child_idx
			child_idx = child.next
		}

		invariant(line_count > 0, "dui: wrap line has no children")
		remaining := inner - used
		if remaining > 0 && total_weight > 0 {
			for line_idx := first; line_idx >= 0; line_idx = nodes[line_idx].next {
				child := &nodes[line_idx]
				if in_flow(child) && child.width_kind == .Grow {
					w_size := node_width(ui, child)
					weight := grow_weight(w_size)
					child.w = clamp_size(w_size, child.w + remaining * weight / total_weight)
				}
				if line_idx == last do break
			}
		}
	}
}

@(private)
measure_text_h :: #force_inline proc(ui: ^UI, node: ^Node) {
	padding := node.pad.top + node.pad.bottom
	nt := &ui.node_texts[node.text_idx]
	pref: f32
	if nt.rich != nil {
		pref = nt.rich.height
	} else if nt.layout != nil {
		pref = nt.layout.height
	}
	pref += padding
	if .Has_Bounds not_in node.bits {
		switch node.height_kind {
		case .Fixed:
			node.pref_s, node.min_s = node.height_val, node.height_val
		case .Percent:
			node.pref_s, node.min_s = 0, 0
		case .Fit, .Grow:
			node.pref_s, node.min_s = pref, pref
		}
	} else {
		node.pref_s, node.min_s = apply_size(node_height(ui, node), pref, pref)
	}
}

@(private)
measure_h_fresh :: #force_no_inline proc(ui: ^UI, node_idx: i32) {
	nodes := ui.nodes[:]
	node := &nodes[node_idx]
	if node.kind == .Text {
		measure_text_h(ui, node)
		return
	}
	if .Memo_Hit in node.bits {
		cache, ok := ui.memos[node.id]
		invariant(ok, "dui: memo hit node has no memo cache")
		if ok {
			invariant(cache.pref_h >= cache.min_h - 0.01, "dui: memo preferred height is below minimum height")
			node.pref_s = cache.pref_h
			node.min_s = cache.min_h
			return
		}
	}
	is_memo_rec := .Memo_Record in node.bits
	defer if is_memo_rec {
		cache, ok := ui.memos[node.id]
		invariant(ok, "dui: memo record node has no memo cache")
		if ok {
			cache.pref_h = node.pref_s
			cache.min_h = node.min_s
		}
	}

	// Fixed-height box without bounds/transition/grid: measure children and skip aggregation.
	if node.height_kind == .Fixed &&
	   node.bits & {.Has_Bounds, .Has_Size_Trans} == {} &&
	   .Grid not_in node.flags {
		for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
			child := &nodes[child_idx]
			if .Layer in child.flags do continue
			if child.kind == .Text {
				measure_text_h(ui, child)
			} else {
				measure_h(ui, child_idx)
			}
		}
		node.pref_s, node.min_s = node.height_val, node.height_val
		return
	}

	padding := node.pad.top + node.pad.bottom
	pref, min_size: f32

	if .Grid in node.flags {
		for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
			child := &nodes[child_idx]
			if .Layer in child.flags do continue
			if child.kind == .Text {
				measure_text_h(ui, child)
			} else {
				measure_h(ui, child_idx)
			}
		}
		rows := grid_rows(ui, node)
		ex := node_extra_mut(ui, node)
		ex.row_heights = rows
		row_gap := row_gap_of(ui, node)
		for row_h in rows {
			pref += row_h
		}
		if len(rows) > 1 {
			pref += row_gap * f32(len(rows) - 1)
		}
		min_size = pref
	} else if node.dir == .Row && .Wrap in node.bits {
		for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
			child := &nodes[child_idx]
			if .Layer in child.flags do continue
			if child.kind == .Text {
				measure_text_h(ui, child)
			} else {
				measure_h(ui, child_idx)
			}
		}
		inner_w := node.w - node.pad.left - node.pad.right
		pref = wrap_height(ui, node, inner_w, false)
		min_size = pref
	} else if node.dir == .Row {
		for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
			child := &nodes[child_idx]
			if .Layer in child.flags do continue
			if child.kind == .Text {
				measure_text_h(ui, child)
			} else {
				measure_h(ui, child_idx)
			}
			if child.position == .Absolute do continue

			pref = max(pref, child.pref_s)
			min_size = max(min_size, child.min_s)
		}
	} else {
		count := 0
		for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
			child := &nodes[child_idx]
			if .Layer in child.flags do continue
			if child.kind == .Text {
				measure_text_h(ui, child)
			} else {
				measure_h(ui, child_idx)
			}
			if child.position == .Absolute do continue

			count += 1
			if child.height_kind == .Percent {
				pref += child.min_s
			} else {
				pref += child.pref_s
			}
			min_size += child.min_s
		}

		if count > 1 {
			g := node.gap * f32(count - 1)
			pref += g
			min_size += g
		}
		if .Rows in node.flags do pref += rows_unbuilt_height(ui, node)
	}

	if .Intrinsic in node.flags {
		image_size, intrinsic := intrinsic_size(ui, node)
		if intrinsic && node.height_kind == .Fit {
			pref = image_size.y
			if image_size.x > 0 && node.w > 0 {
				inner_w := max(0, node.w - node.pad.left - node.pad.right)
				pref = inner_w * image_size.y / image_size.x
			}
			min_size = pref
		}
	}

	if .Scroll_Y in node.flags do min_size = 0

	pref = max(pref + padding, 0)
	min_size = clamp(min_size + padding, 0, pref)
	if .Has_Bounds not_in node.bits {
		switch node.height_kind {
		case .Fixed:
			node.pref_s, node.min_s = node.height_val, node.height_val
		case .Percent:
			node.pref_s, node.min_s = 0, 0
		case .Fit, .Grow:
			node.pref_s, node.min_s = pref, min_size
		}
	} else {
		node.pref_s, node.min_s = apply_size(node_height(ui, node), pref, min_size)
	}

	if .Has_Size_Trans in node.bits {
		values := [1]f32{node.pref_s}
		shown := layout_tween(ui, node, SIZE_H_TAG, values[:], .Size)
		ex := node_extra_mut(ui, node)
		ex.natural_h = max(node.pref_s, pref)
		node.pref_s = shown[0]
		node.min_s = min(node.min_s, shown[0])
		if node.height_kind == .Fixed {
			node.height_val = shown[0]
		}
	}
	invariant(node.pref_s >= node.min_s - 0.01, "dui: preferred height is below minimum height")
}

@(private)
grid_rows :: proc(ui: ^UI, node: ^Node) -> []f32 {
	ex := node_extra(ui, node)
	invariant(ex != nil, "dui: grid node has no extra")
	invariant(
		ex == nil || len(ex.tracks) > 0 || node.first < 0,
		"dui: grid with children has no tracks",
	)
	column_count := max(1, len(ex.tracks) if ex != nil else 0)
	rows := make([dynamic]f32, 0, 8, ui.temp)
	nodes := ui.nodes[:]

	column := 0
	row_h: f32
	for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
		child := &nodes[child_idx]
		if !in_flow(child) do continue

		span := node_span(ui, child, column_count)
		if column + span > column_count {
			append(&rows, row_h)
			row_h = 0
			column = 0
		}

		row_h = max(row_h, child.pref_s)
		column += span
		invariant(column <= column_count, "dui: grid column cursor passed the last column")
	}

	if column > 0 do append(&rows, row_h)
	return rows[:]
}

@(private)
wrap_height :: proc(ui: ^UI, node: ^Node, inner: f32, place_children: bool) -> f32 {
	nodes := ui.nodes[:]
	total: f32
	line_total := 0
	row_gap := row_gap_of(ui, node)
	y := node.y + node.pad.top

	if place_children && node.justify == .Start && node.align == .Start {
		x0 := node.x + node.pad.left
		x := x0
		used: f32
		line_count := 0
		line_h: f32
		for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
			child := &nodes[child_idx]
			if !in_flow(child) do continue

			add := child.w
			if line_count > 0 do add += node.gap
			if line_count > 0 && used + add > inner + 0.01 {
				if line_total > 0 do total += row_gap
				total += line_h
				line_total += 1
				y += line_h + row_gap
				x = x0
				used = 0
				line_count = 0
				line_h = 0
				add = child.w
			}

			child.x = x
			child.y = y
			x += child.w + node.gap
			used += add
			line_count += 1
			line_h = max(line_h, child.h)
		}
		if line_count > 0 {
			if line_total > 0 do total += row_gap
			total += line_h
		}
		return total
	}

	child_idx := node.first
	for child_idx >= 0 {
		for child_idx >= 0 && !in_flow(&nodes[child_idx]) {
			child_idx = nodes[child_idx].next
		}
		if child_idx < 0 do break

		first := child_idx
		last := child_idx
		used: f32
		line_count := 0
		line_h: f32
		for child_idx >= 0 {
			child := &nodes[child_idx]
			if !in_flow(child) {
				child_idx = child.next
				continue
			}

			add := child.w
			if line_count > 0 {
				add += node.gap
			}
			if line_count > 0 && used + add > inner + 0.01 {
				break
			}

			used += add
			line_count += 1

			child_h := child.pref_s
			if place_children do child_h = child.h
			line_h = max(line_h, child_h)

			last = child_idx
			child_idx = child.next
		}

		invariant(line_count > 0, "dui: wrap line has no children")
		if place_children {
			free := inner - used
			x := node.x + node.pad.left

			extra: f32
			switch node.justify {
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

			for line_idx := first; line_idx >= 0; line_idx = nodes[line_idx].next {
				child := &nodes[line_idx]
				if in_flow(child) {
					if node.align == .Stretch {
						child.h = line_h
					}
					child.x = x
					child.y = y + align_off(node.align, line_h, child.h)
					x += child.w + node.gap + extra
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
starts_rtl :: #force_inline proc(ui: ^UI, node: ^Node) -> bool {
	if node.kind != .Text do return false

	nt := &ui.node_texts[node.text_idx]
	if nt.layout != nil && len(nt.layout.lines) > 0 {
		return nt.layout.lines[0].rtl
	}
	if nt.rich != nil && len(nt.rich.lines) > 0 {
		return nt.rich.lines[0].rtl
	}
	return false
}

@(private)
align_off :: #force_inline proc(align: Align, space, size: f32) -> f32 {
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
distribute_h_fresh :: #force_no_inline proc(ui: ^UI, node_idx: i32) {
	nodes := ui.nodes[:]
	node := &nodes[node_idx]
	if node.kind == .Text || node.first < 0 do return

	padding := node.pad.top + node.pad.bottom
	base_h := node.h
	if .Has_Size_Trans in node.bits && node.extra_idx >= 0 {
		base_h = max(base_h, ui.node_extras[node.extra_idx].natural_h)
	}
	inner := max(0, base_h - padding)

	// Fast path: single-child non-grid box.
	if node.first == node.last && .Grid not_in node.flags {
		child_idx := node.first
		child := &nodes[child_idx]
		if .Layer in child.flags do return
		if child.position == .Absolute {
			child.h = cross_size(node_height(ui, child), child.pref_s, child.min_s, inner, false)
		} else if node.dir == .Column {
			if .Scroll_Y in node.flags {
				h_size := node_height(ui, child)
				if h_size.kind == .Grow {
					child.h = max(child.pref_s, child.min_s)
				} else {
					child.h = main_size(h_size, child.pref_s, child.min_s, inner)
				}
			} else {
				h_size := node_height(ui, child)
				sz := main_size(h_size, child.pref_s, child.min_s, inner)
				remaining := inner - sz
				if remaining > 0.01 && h_size.kind == .Grow {
					add := remaining
					if h_size.max > 0 && sz + add > h_size.max do add = max(0, h_size.max - sz)
					sz += add
				} else if remaining < -0.01 && h_size.kind == .Fit {
					shrinkable := max(0, sz - child.min_s)
					if shrinkable > 0 {
						sz -= shrinkable * min(1, -remaining / shrinkable)
					}
				}
				child.h = sz
			}
		} else if .Wrap in node.bits {
			child.h = cross_size(
				node_height(ui, child),
				child.pref_s,
				child.min_s,
				child.pref_s,
				false,
			)
		} else {
			child.h = cross_size(
				node_height(ui, child),
				child.pref_s,
				child.min_s,
				inner,
				node.align == .Stretch,
			)
		}
		if child.first >= 0 {
			distribute_h(ui, child_idx)
		}
		return
	}

	if .Grid in node.flags {
		ex := node_extra(ui, node)
		tracks := ex.tracks if ex != nil else nil
		row_heights := ex.row_heights if ex != nil else nil
		column_count := max(1, len(tracks))
		column := 0
		row := 0
		stretch := node.align == .Stretch
		for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
			child := &nodes[child_idx]
			if !in_flow(child) do continue

			span := node_span(ui, child, column_count)
			if column + span > column_count {
				row += 1
				column = 0
			}

			invariant(row < len(row_heights), "dui: grid child row is past the measured rows")
			row_h := child.pref_s
			if row < len(row_heights) {
				row_h = row_heights[row]
			}

			child.h = cross_size(node_height(ui, child), child.pref_s, child.min_s, row_h, stretch)

			column += span
		}
	} else if node.dir == .Column {
		scroll_y := .Scroll_Y in node.flags
		if scroll_y {
			for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
				child := &nodes[child_idx]
				if !in_flow(child) do continue

				h_size := node_height(ui, child)
				if h_size.kind == .Grow {
					child.h = max(child.pref_s, child.min_s)
				} else {
					child.h = main_size(h_size, child.pref_s, child.min_s, inner)
				}
			}
		} else {
			count := 0
			used: f32
			grow_count := 0
			total_weight: f32
			any_grow_max := false
			shrinkable: f32

			for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
				child := &nodes[child_idx]
				if !in_flow(child) do continue

				count += 1
				h_size := node_height(ui, child)
				sz := main_size(h_size, child.pref_s, child.min_s, inner)
				child.h = sz
				used += sz
				if h_size.kind == .Grow {
					grow_count += 1
					total_weight += grow_weight(h_size)
					if h_size.max > 0 do any_grow_max = true
				} else if h_size.kind == .Fit {
					shrinkable += max(0, sz - child.min_s)
				}
			}

			remaining := inner - total_gap(node.gap, count) - used
			if remaining > 0.01 && grow_count > 0 {
				if !any_grow_max {
					inv_weight := remaining / total_weight
					for child_idx := node.first;
					    child_idx >= 0;
					    child_idx = nodes[child_idx].next {
						child := &nodes[child_idx]
						if !in_flow(child) || child.height_kind != .Grow do continue
						child.h += grow_weight_val(child.height_val) * inv_weight
					}
				} else {
					for _ in 0 ..< 4 {
						tw: f32
						for child_idx := node.first;
						    child_idx >= 0;
						    child_idx = nodes[child_idx].next {
							child := &nodes[child_idx]
							if !in_flow(child) || child.height_kind != .Grow do continue
							h_size := node_height(ui, child)
							if h_size.max > 0 && child.h >= h_size.max do continue
							tw += grow_weight(h_size)
						}
						if tw <= 0 || remaining <= 0.01 do break

						given: f32
						for child_idx := node.first;
						    child_idx >= 0;
						    child_idx = nodes[child_idx].next {
							child := &nodes[child_idx]
							if !in_flow(child) || child.height_kind != .Grow do continue
							h_size := node_height(ui, child)
							if h_size.max > 0 && child.h >= h_size.max do continue
							add := remaining * grow_weight(h_size) / tw
							if h_size.max > 0 && child.h + add > h_size.max {
								add = h_size.max - child.h
							}
							child.h += add
							given += add
						}
						remaining -= given
					}
				}
			} else if remaining < -0.01 && shrinkable > 0 {
				shrink_factor := min(1, -remaining / shrinkable)
				for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
					child := &nodes[child_idx]
					if !in_flow(child) || child.height_kind != .Fit do continue
					child.h -= max(0, child.h - child.min_s) * shrink_factor
				}
			}
		}
	} else if .Wrap in node.bits {
		for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
			child := &nodes[child_idx]
			if .Layer in child.flags do continue
			if child.position == .Absolute {
				child.h = cross_size(
					node_height(ui, child),
					child.pref_s,
					child.min_s,
					inner,
					false,
				)
			} else if child.height_kind == .Fixed {
				child.h = child.height_val
			} else {
				child.h = cross_size(
					node_height(ui, child),
					child.pref_s,
					child.min_s,
					child.pref_s,
					false,
				)
			}
			if child.first >= 0 do distribute_h(ui, child_idx)
		}
		return
	} else {
		stretch := node.align == .Stretch
		for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
			child := &nodes[child_idx]
			if .Layer in child.flags do continue
			if child.position == .Absolute {
				child.h = cross_size(
					node_height(ui, child),
					child.pref_s,
					child.min_s,
					inner,
					false,
				)
			} else if child.height_kind == .Fixed {
				child.h = child.height_val
			} else {
				child.h = cross_size(
					node_height(ui, child),
					child.pref_s,
					child.min_s,
					inner,
					stretch,
				)
			}
			if child.first >= 0 do distribute_h(ui, child_idx)
		}
		return
	}

	for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
		child := &nodes[child_idx]
		if .Layer in child.flags do continue

		if child.position == .Absolute {
			child.h = cross_size(node_height(ui, child), child.pref_s, child.min_s, inner, false)
		}
		if child.first >= 0 {
			distribute_h(ui, child_idx)
		}
	}
}

@(private)
place_fresh :: #force_no_inline proc(ui: ^UI, node_idx: i32) {
	nodes := ui.nodes[:]
	node := &nodes[node_idx]
	// A list with no rows left still has its size to update.
	if .Rows in node.flags && rows_place(ui, node_idx) do return
	if node.kind == .Text || node.first < 0 do return

	padding_left := node.pad.left
	padding_top := node.pad.top
	inner_w := max(0, node.w - padding_left - node.pad.right)
	inner_h := max(0, node.h - padding_top - node.pad.bottom)
	scrolls := .Scroll_X in node.flags || .Scroll_Y in node.flags
	// A scroll area's content is laid out from 0 and moved after, so that its size doesn't round
	// otherwise with where the area is.
	origin: Vec2
	if scrolls {
		origin = {node.x, node.y}
		node.x = 0
		node.y = 0
	}
	content_x := node.x + padding_left
	content_y := node.y + padding_top

	if .Grid in node.flags {
		ex := node_extra(ui, node)
		tracks := ex.tracks if ex != nil else nil
		row_heights := ex.row_heights if ex != nil else nil
		column_count := max(1, len(tracks))
		row_gap := row_gap_of(ui, node)
		column := 0
		row := 0
		x := content_x
		y := content_y
		for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
			child := &nodes[child_idx]
			if !in_flow(child) do continue

			span := node_span(ui, child, column_count)
			if column + span > column_count {
				x = content_x
				if row < len(row_heights) {
					y += row_heights[row] + row_gap
				} else {
					y += row_gap
				}
				row += 1
				column = 0
			}

			invariant(row < len(row_heights), "dui: grid child row is past the measured rows")
			row_h := child.h
			if row < len(row_heights) {
				row_h = row_heights[row]
			}

			child.x = x
			child.y = y + align_off(node.align, row_h, child.h)

			invariant(
				column + span <= column_count,
				"dui: grid cell spans past the last column",
			)
			if column + span < column_count {
				for track_idx in column ..< column + span {
					x += tracks[track_idx] + node.gap
				}
			}
			column += span
		}
	} else if node.dir == .Row && .Wrap in node.bits {
		wrap_height(ui, node, inner_w, true)
	} else {
		is_row := node.dir == .Row
		offset: f32
		extra: f32

		if node.justify != .Start {
			count := 0
			used: f32
			for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
				child := &nodes[child_idx]
				if !in_flow(child) do continue

				count += 1
				used += child.w if is_row else child.h
			}
			if count > 1 {
				used += node.gap * f32(count - 1)
			}

			space := inner_w if is_row else inner_h
			free := space - used

			switch node.justify {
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

			if free < 0 && scrolls {
				offset = 0
			}
		}

		gap := node.gap + extra
		align := node.align
		if !scrolls {
			has_sticky := false
			if is_row {
				for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
					child := &nodes[child_idx]
					if .Layer in child.flags do continue
					if child.position == .Absolute {
						anchor, pivot, off: Vec2
						if child.extra_idx >= 0 {
							cex := &ui.node_extras[child.extra_idx]
							anchor = cex.anchor
							pivot = cex.pivot
							off = cex.offset
						}
						child.x = node.x + anchor.x * node.w - pivot.x * child.w + off.x
						child.y = node.y + anchor.y * node.h - pivot.y * child.h + off.y
					} else {
						child.x = content_x + offset
						child.y = content_y + align_off(align, inner_h, child.h)
						offset += child.w + gap
						if child.position == .Sticky {
							has_sticky = true
							continue
						}
					}
					if child.bits & {.Has_Pos_Trans, .Has_Translate} != {} {
						move_child(ui, node, child)
					}
					if child.first >= 0 || .Rows in child.flags {
						place(ui, child_idx)
					}
				}
			} else {
				for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
					child := &nodes[child_idx]
					if .Layer in child.flags do continue
					if child.position == .Absolute {
						anchor, pivot, off: Vec2
						if child.extra_idx >= 0 {
							cex := &ui.node_extras[child.extra_idx]
							anchor = cex.anchor
							pivot = cex.pivot
							off = cex.offset
						}
						child.x = node.x + anchor.x * node.w - pivot.x * child.w + off.x
						child.y = node.y + anchor.y * node.h - pivot.y * child.h + off.y
					} else {
						child.y = content_y + offset
						child.x = content_x + align_off(align, inner_w, child.w)
						offset += child.h + gap
						if child.position == .Sticky {
							has_sticky = true
							continue
						}
					}
					if child.bits & {.Has_Pos_Trans, .Has_Translate} != {} {
						move_child(ui, node, child)
					}
					if child.first >= 0 || .Rows in child.flags {
						place(ui, child_idx)
					}
				}
			}
			if has_sticky {
				for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
					child := &nodes[child_idx]
					if child.position != .Sticky || .Layer in child.flags do continue
					if child.bits & {.Has_Pos_Trans, .Has_Translate} != {} {
						move_child(ui, node, child)
					}
					stick(ui, node_idx, child)
					if child.first >= 0 || .Rows in child.flags {
						place(ui, child_idx)
					}
				}
			}
			return
		}

		if is_row {
			for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
				child := &nodes[child_idx]
				if !in_flow(child) do continue

				child.x = content_x + offset
				child.y = content_y + align_off(align, inner_h, child.h)
				offset += child.w + gap
			}
		} else {
			for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
				child := &nodes[child_idx]
				if !in_flow(child) do continue

				child.y = content_y + offset
				child.x = content_x + align_off(align, inner_w, child.w)
				offset += child.h + gap
			}
		}
	}

	// Only scroll containers read content_w / content_h.
	scroll_off: Vec2
	if scrolls {
		right, bottom: f32
		for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
			child := &nodes[child_idx]
			if !in_flow(child) do continue

			right = max(right, child.x + child.w - content_x)
			bottom = max(bottom, child.y + child.h - content_y)
			child.x += origin.x
			child.y += origin.y
		}
		node.x = origin.x
		node.y = origin.y
		ex := node_extra_mut(ui, node)
		ex.content_w = max(right + padding_left + node.pad.right, 0)
		ex.content_h = max(bottom + padding_top + node.pad.bottom, 0)
		scroll_off = ex.scroll
	}

	has_scroll := scroll_off != {}
	for child_idx := node.first; child_idx >= 0; child_idx = nodes[child_idx].next {
		child := &nodes[child_idx]
		if .Layer in child.flags do continue

		if child.position == .Absolute {
			anchor, pivot, off: Vec2
			if child.extra_idx >= 0 {
				cex := &ui.node_extras[child.extra_idx]
				anchor = cex.anchor
				pivot = cex.pivot
				off = cex.offset
			}
			child.x = node.x + anchor.x * node.w - pivot.x * child.w + off.x
			child.y = node.y + anchor.y * node.h - pivot.y * child.h + off.y
		}
		if child.bits & {.Has_Pos_Trans, .Has_Translate} != {} {
			move_child(ui, node, child)
		}
		if child.position != .Absolute && has_scroll {
			child.x -= scroll_off.x
			child.y -= scroll_off.y
		}
		if child.position == .Sticky {
			stick(ui, node_idx, child)
		}
		if child.first >= 0 || .Rows in child.flags {
			place(ui, child_idx)
		}
	}
}

@(private)
move_child :: proc(ui: ^UI, node, child: ^Node) {
	if .Has_Pos_Trans in child.bits {
		values := [2]f32{child.x - node.x, child.y - node.y}
		shown := layout_tween(ui, child, POSITION_TAG, values[:], .Position)
		child.x = node.x + shown[0]
		child.y = node.y + shown[1]
	}
	if .Has_Translate in child.bits {
		invariant(child.extra_idx >= 0, "dui: node with a translate has no extra")
		tr := ui.node_extras[child.extra_idx].translate
		child.x += tr.x
		child.y += tr.y
	}
}

// Holds a sticky child at the top of the nearest scroll area until its parent's end, or the next
// sticky sibling, pushes it out.
@(private)
stick :: proc(ui: ^UI, parent_idx: i32, child: ^Node) {
	nodes := ui.nodes[:]
	scroller := parent_idx
	for scroller >= 0 && !(.Scroll_Y in nodes[scroller].flags) {
		scroller = nodes[scroller].parent
	}
	if scroller < 0 do return

	parent := &nodes[parent_idx]
	top := nodes[scroller].y
	end := parent.y + parent.h
	parent_scroll_y: f32
	if parent.extra_idx >= 0 {
		parent_scroll_y = ui.node_extras[parent.extra_idx].scroll.y
	}
	if scroller == parent_idx {
		content_h := ui.node_extras[parent.extra_idx].content_h if parent.extra_idx >= 0 else 0
		end = parent.y - parent_scroll_y + content_h
	}
	bottom := end - parent.pad.bottom - child.h
	for next_idx := child.next; next_idx >= 0; next_idx = nodes[next_idx].next {
		next := &nodes[next_idx]
		if next.position != .Sticky do continue

		bottom = min(bottom, next.y - parent_scroll_y - parent.gap - child.h)
		break
	}
	child.y = max(child.y, min(top, bottom))
}

layout :: proc(ui: ^UI) {
	zone(.Layout)

	if len(ui.nodes) == 0 do return

	layout_memos_evict(ui)
	rich_memos_evict(ui)
	slots := &ui.layout_memos.slots
	if len(slots) < len(ui.nodes) {
		if slots^ == nil do slots^ = make([dynamic]Layout_Slot, ui.allocator)
		resize(slots, len(ui.nodes))
	}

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
	when DUI_ASSERTS {
		for &node, node_idx in ui.nodes {
			invariant(node.w >= 0, "dui: node has negative width")
			invariant(node.h >= 0, "dui: node has negative height")
			invariant(!math.is_nan(node.x), "dui: node x is NaN")
			invariant(!math.is_nan(node.y), "dui: node y is NaN")
			if node_idx > 0 {
				invariant(
					node.parent >= 0 && int(node.parent) < node_idx,
					"dui: node parent is not an earlier node",
				)
				invariant(
					i32(node_idx) <= ui.nodes[node.parent].end,
					"dui: node lies past its parent's end",
				)
				invariant(node.end <= ui.nodes[node.parent].end, "dui: node ends past its parent's end")
			}
			invariant(
				node.end >= i32(node_idx) && int(node.end) < len(ui.nodes),
				"dui: node end is out of range",
			)
			if node.next >= 0 {
				invariant(int(node.next) < len(ui.nodes), "dui: node next sibling is out of range")
				invariant(node.next != i32(node_idx), "dui: node is its own next sibling")
				invariant(ui.nodes[node.next].parent == node.parent, "dui: node next sibling has another parent")
			}
		}
	}
}

// Flips a placed subtree around its root's vertical centre line, leaving text inside each box as is.
// Layers inside it are skipped: they get their own pass once placed.
@(private)
mirror_tree :: proc(ui: ^UI, root_idx: i32) {
	mirror_sides :: proc(ui: ^UI, node: ^Node) {
		node.pad.left, node.pad.right = node.pad.right, node.pad.left
		if .Has_Border_Sides in node.bits {
			invariant(node.extra_idx >= 0, "dui: node with border sides has no extra")
			sides := &ui.node_extras[node.extra_idx].border_sides
			sides.left, sides.right = sides.right, sides.left
		}
	}

	root := &ui.nodes[root_idx]
	axis := 2 * root.x + root.w
	mirror_sides(ui, root)
	end := root.end
	for node_idx := root_idx + 1; node_idx <= end; node_idx += 1 {
		node := &ui.nodes[node_idx]
		if .Layer in node.flags {
			invariant(node.end <= end, "dui: layer ends past the mirrored subtree")
			node_idx = node.end
			continue
		}
		node.x = axis - node.x - node.w
		mirror_sides(ui, node)
	}
}

@(private)
SNAP_UNIT :: 16384

// Below density 0.5 the leftover can pass 2 px, past what i16 holds at SNAP_UNIT.
@(private)
snap_leftover :: #force_inline proc(leftover: f32) -> i16 {
	return i16(clamp(leftover * SNAP_UNIT, -32767, 32767))
}

@(private, default_calling_convention = "none")
foreign _ {
	@(link_name = "llvm.floor.f32")
	floor_f32 :: proc(x: f32) -> f32 ---
}

// Rounds half up on both sides of 0, so that what moves by whole pixels rounds the same anywhere.
@(private)
round_f32 :: #force_inline proc(x: f32) -> f32 {
	return floor_f32(x + 0.5)
}

// The device pixel a point is drawn at.
@(private)
snap_point :: proc(ui: ^UI, point: Vec2) -> Vec2 {
	density: f32 = 1
	if ui.density > 0 do density = ui.density
	return {round_f32(point.x * density) / density, round_f32(point.y * density) / density}
}

// Moves every edge onto a device pixel, so 1 px borders and lines stay crisp and text starts on
// a pixel at any scale. Both edges round on their own, so neighbours that touch keep touching.
@(private)
snap_to_pixels :: proc(ui: ^UI) {
	density: f32 = 1
	if ui.density > 0 do density = ui.density
	for node_idx in ui.memo_nodes do memo_check_place(ui, node_idx, density)
	if density == 1 {
		for &node in ui.nodes {
			left := round_f32(node.x)
			top := round_f32(node.y)
			if node.kind != .Text {
				if node.w > 0 do node.w = round_f32(node.x + node.w) - left
				height := node.h
				if node.h > 0 do node.h = round_f32(node.y + node.h) - top
				node.snapped = snap_leftover(height - node.h)
			}
			node.x = left
			node.y = top
		}
		return
	}
	inv_density := 1 / density
	for &node in ui.nodes {
		left := round_f32(node.x * density) * inv_density
		top := round_f32(node.y * density) * inv_density
		// Text keeps its measured size so a rounded-down width never rewraps it.
		if node.kind != .Text {
			if node.w > 0 {
				right := round_f32((node.x + node.w) * density) * inv_density
				node.w = right - left
			}
			height := node.h
			if node.h > 0 {
				bottom := round_f32((node.y + node.h) * density) * inv_density
				node.h = bottom - top
			}
			node.snapped = snap_leftover(height - node.h)
		}
		node.x = left
		node.y = top
	}
}

@(private)
find_node :: proc(ui: ^UI, id: Id) -> i32 {
	for &node, node_idx in ui.nodes {
		if node.id == id do return i32(node_idx)
	}
	return -1
}

node_rect :: #force_inline proc(node: ^Node) -> Rect {
	return {node.x, node.y, node.w, node.h}
}

LAYER_MARGIN :: 8
LAYER_MIN_HEIGHT :: 40

@(private)
layout_layer :: proc(ui: ^UI, layer: Layer) {
	node_idx := layer.node
	invariant(node_idx >= 0 && int(node_idx) < len(ui.nodes), "dui: layer node is out of range")
	invariant(.Layer in ui.nodes[node_idx].flags, "dui: layer node is not flagged as a layer")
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
			append(&ui.rect_reads, Rect_Read{anchor.to, previous.rect})
		}
	}

	if anchor.mode == .Fill {
		node.w = view_w
	} else {
		width := node.pref_s
		if anchor.match_width {
			width = max(width, anchor_rect.w)
		}
		node.w = min(width, view_w - 2 * margin)
	}

	distribute_w(ui, node_idx)
	measure_h(ui, node_idx)
	node = &ui.nodes[node_idx]

	w := node.w
	h := node.pref_s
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
	if h < node.pref_s - 0.5 {
		node.flags += {.Clip}
	}

	distribute_h(ui, node_idx)
	node = &ui.nodes[node_idx]
	tx, ty: f32
	if .Has_Translate in node.bits {
		tr := ui.node_extras[node.extra_idx].translate
		tx, ty = tr.x, tr.y
	}
	node.x = x + tx
	node.y = y + ty
	place(ui, node_idx)
}

// A subtree of at most this many nodes keeps its layout for the next frame, which replays it when
// nothing it reads changed. Rebuilt rows of a long list then cost little more than a compare.
LAYOUT_MEMO_MAX_NODES :: 32
LAYOUT_MEMO_MAX :: 1 << 16
// Nodes kept across all memos, about 32 MB.
LAYOUT_MEMO_MAX_KEPT :: 1 << 18

// What layout reads outside the node's first cache line and text, or can't replay.
@(private)
LAYOUT_MEMO_FLAGS :: Node_Flags {
	.Layer,
	.Scroll_X,
	.Scroll_Y,
	.Grid,
	.Fill_Grid,
	.Intrinsic,
	.Rows,
	.Truncated,
}

@(private)
LAYOUT_MEMO_BITS :: Node_Bits{.Has_Size_Trans, .Has_Pos_Trans, .Has_Translate, .Memo_Hit, .Memo_Record}

// The first cache line holds the links, then flags, then the rest of what layout reads of a node.
#assert(offset_of(Node, first) == 0 && offset_of(Node, next) == 4 && offset_of(Node, parent) == 8)
#assert(offset_of(Node, last) == 12 && offset_of(Node, end) == 16 && offset_of(Node, flags) == 20)
#assert(offset_of(Node, x) == 64)
#assert(offset_of(Shape_Entry, shaped) == 0)

// What a node's layout read: its first cache line, its links made relative to the subtree's root,
// whose sibling and parent lie outside, and from its extra its min and max sizes and row gap.
Layout_Memo_Input :: struct {
	line:      [8]u64,
	bounds:    [5]u32,
	has_extra: bool,
}

Layout_Memo_Output :: struct {
	x, y, w, h:    f32,
	pref_s, min_s: f32,
}

// A single line that layout_line laid out from its shape.
Layout_Memo_Text :: struct {
	node:       i32,
	text_start: i32,
	text_end:   i32,
	font:       Font,
	style:      Text_Style,
	shaped:     ^Shaped,
}

// A recorded subtree. Its nodes, texts and bytes are ranges of the pools in Layout_Memos, which
// keep them in the order layout visits them, so replaying a list reads them in a stream.
Layout_Memo :: struct {
	id:         Id,
	used:       bool,
	// The frame that last recorded or replayed it, and the root that did.
	frame:      u64,
	node:       i32,
	pref_w:     f32,
	min_w:      f32,
	first_node: i32,
	node_count: i32,
	first_text: i32,
	text_count: i32,
	first_byte: i32,
	byte_count: i32,
	byte_cap:   i32,
}

// A subtree root's this frame: the memo found for it, whether it replays it, and its measured
// width, which heights overwrite.
Layout_Slot :: struct {
	frame:  u64,
	memo:   i32,
	hit:    bool,
	pref_w: f32,
	min_w:  f32,
}

Layout_Memos :: struct {
	memos:      [dynamic]Layout_Memo,
	// The memos in use, and those free for new ones.
	live:       [dynamic]i32,
	unused:     [dynamic]i32,
	by_id:      map[Id]i32,
	// A slot per id in front of by_id, which saves most map lookups: a memo's index plus one.
	fast:       []i32,
	inputs:     [dynamic]Layout_Memo_Input,
	outputs:    [dynamic]Layout_Memo_Output,
	texts:      [dynamic]Layout_Memo_Text,
	bytes:      [dynamic]u8,
	// Pool entries no memo holds any more.
	dead_nodes: int,
	dead_texts: int,
	dead_bytes: int,
	// Per node, this frame.
	slots:      [dynamic]Layout_Slot,
	// What picks a text's font besides its style, when the memos were recorded.
	fonts:      Font_Set,
	bold_text:  bool,
}

@(private)
layout_memo_candidate :: #force_inline proc(ui: ^UI, node: ^Node, node_idx: i32) -> bool {
	descendants := node.end - node_idx
	return descendants > 0 && descendants < LAYOUT_MEMO_MAX_NODES && !ui.locale.pseudo && !ui.check_skips
}

// The memo recorded for id, or -1.
@(private)
layout_memo_find :: #force_inline proc(ui: ^UI, id: Id) -> i32 {
	memos := &ui.layout_memos
	if len(memos.fast) == 0 do return -1

	slot := &memos.fast[u64(id) & u64(len(memos.fast) - 1)]
	if slot^ > 0 && memos.memos[slot^ - 1].id == id do return slot^ - 1

	memo_idx, found := memos.by_id[id]
	if !found do return -1

	slot^ = memo_idx + 1
	return memo_idx
}

@(private)
layout_memo_link :: #force_inline proc(link, root_idx: i32) -> u64 {
	if link < 0 do return u64(max(u32))
	return u64(u32(link - root_idx))
}

// The first three words of a node's line, with its links relative to root_idx.
@(private)
layout_memo_links :: #force_inline proc(node: ^Node, root_idx: i32, is_root: bool) -> [3]u64 {
	next := layout_memo_link(node.next, root_idx)
	parent := layout_memo_link(node.parent, root_idx)
	if is_root {
		next = u64(max(u32))
		parent = u64(max(u32))
	}
	return {
		layout_memo_link(node.first, root_idx) | next << 32,
		parent | layout_memo_link(node.last, root_idx) << 32,
		u64(u32(node.end - root_idx)) | u64(transmute(u32)node.flags) << 32,
	}
}

@(private)
layout_memo_input :: proc(ui: ^UI, node: ^Node, root_idx: i32, is_root: bool) -> Layout_Memo_Input {
	input := Layout_Memo_Input {
		line      = (^[8]u64)(node)^,
		has_extra = node.extra_idx >= 0,
	}
	links := layout_memo_links(node, root_idx, is_root)
	input.line[0] = links[0]
	input.line[1] = links[1]
	input.line[2] = links[2]
	if input.has_extra do input.bounds = layout_memo_bounds(ui, node)
	return input
}

@(private)
layout_memo_bounds :: #force_inline proc(ui: ^UI, node: ^Node) -> [5]u32 {
	ex := &ui.node_extras[node.extra_idx]
	return {
		transmute(u32)ex.min_w,
		transmute(u32)ex.max_w,
		transmute(u32)ex.min_h,
		transmute(u32)ex.max_h,
		transmute(u32)ex.row_gap,
	}
}

// All of a style that layout reads: everything but its colour.
@(private)
same_text_style :: #force_inline proc(a, b: Text_Style) -> bool {
	return(
		a.font == b.font &&
		transmute(u32)a.size == transmute(u32)b.size &&
		a.weight == b.weight &&
		transmute(u32)a.line_height == transmute(u32)b.line_height &&
		a.mono == b.mono &&
		a.italic == b.italic &&
		a.dir == b.dir \
	)
}

// Whether the subtree at root_idx reads exactly what it read when the memo was recorded, the frame
// before: a shape it holds is then still alive.
@(private)
layout_memo_matches :: proc(ui: ^UI, memo: ^Layout_Memo, root_idx: i32) -> bool {
	if memo.frame + 1 != ui.frame do return false

	nodes := ui.nodes[root_idx:ui.nodes[root_idx].end + 1]
	if len(nodes) != int(memo.node_count) do return false

	memos := &ui.layout_memos
	inputs := memos.inputs[memo.first_node:][:memo.node_count]
	texts := memos.texts[memo.first_text:][:memo.text_count]
	text_count := 0
	for &node, i in nodes {
		saved := &inputs[i]
		line := (^[8]u64)(&node)
		links := layout_memo_links(&node, root_idx, i == 0)
		diff := links[0] ~ saved.line[0]
		diff |= links[1] ~ saved.line[1]
		diff |= links[2] ~ saved.line[2]
		diff |= line[3] ~ saved.line[3]
		diff |= line[4] ~ saved.line[4]
		diff |= line[5] ~ saved.line[5]
		diff |= line[6] ~ saved.line[6]
		diff |= line[7] ~ saved.line[7]
		if diff != 0 || (node.extra_idx >= 0) != saved.has_extra do return false
		if saved.has_extra && layout_memo_bounds(ui, &node) != saved.bounds do return false
		if node.kind != .Text do continue

		saved_text := &texts[text_count]
		text_count += 1
		nt := &ui.node_texts[node.text_idx]
		if nt.spans != nil || nt.rich != nil || !same_text_style(nt.style, saved_text.style) do return false
		if nt.text != string(memos.bytes[saved_text.text_start:saved_text.text_end]) do return false
	}
	invariant(text_count == len(texts), "dui: layout memo has texts its nodes lack")
	return true
}

// Its texts must be single lines that replay can copy.
@(private)
layout_memo_cacheable :: proc(ui: ^UI, nodes: []Node) -> bool {
	for &node in nodes {
		if node.flags & LAYOUT_MEMO_FLAGS != {} || node.bits & LAYOUT_MEMO_BITS != {} do return false
		if node.position != .Flow do return false
		if node.kind != .Text do continue

		nt := &ui.node_texts[node.text_idx]
		if nt.spans != nil || nt.rich != nil || nt.layout == nil do return false
		text_layout := nt.layout
		one_line := len(text_layout.lines) == 1 && raw_data(text_layout.lines) == &text_layout.single[0]
		if !one_line do return false
		line := &text_layout.single[0]
		if line.rtl || line.runs != nil || line.shape == nil || line.shape.pending do return false
		when DUI_ASSERTS {
			size := nt.style.size
			line_h := line_height_of(nt.style)
			rebuilt := layout_line(ui, nt.text, text_layout.font, size, line_h, line.shape, ui.temp)
			same :=
				rebuilt.width == text_layout.width &&
				rebuilt.height == text_layout.height &&
				rebuilt.max_word == text_layout.max_word &&
				rebuilt.ascent == text_layout.ascent &&
				rebuilt.single[0].end == line.end &&
				rebuilt.single[0].width == line.width &&
				rebuilt.single[0].x0 == line.x0
			invariant(same, "dui: layout_line doesn't rebuild a text a layout memo keeps")
		}
	}
	return true
}

@(private)
layout_memo_record :: proc(ui: ^UI, root_idx: i32, slot: ^Layout_Slot) {
	memos := &ui.layout_memos
	nodes := ui.nodes[root_idx:ui.nodes[root_idx].end + 1]
	memo_idx := slot.memo
	if memo_idx < 0 do memo_idx = layout_memo_find(ui, nodes[0].id)
	// Another subtree with this id replays or recorded it this frame.
	if memo_idx >= 0 {
		memo := &memos.memos[memo_idx]
		if memo.frame == ui.frame && memo.node != root_idx do return
	}

	if memo_idx < 0 {
		if len(memos.by_id) >= LAYOUT_MEMO_MAX do return

		memo_idx = layout_memo_new(ui, nodes[0].id)
	}
	// Kept empty, it never matches but saves the next frame looking it up in the map.
	if !layout_memo_cacheable(ui, nodes) {
		memo := &memos.memos[memo_idx]
		layout_memo_drop_ranges(memos, memo)
		memo.frame = ui.frame
		memo.node = root_idx
		slot.memo = memo_idx
		return
	}
	if len(memos.inputs) - memos.dead_nodes + len(nodes) > LAYOUT_MEMO_MAX_KEPT do return

	text_count := 0
	byte_count := 0
	for &node in nodes {
		if node.kind != .Text do continue

		text_count += 1
		byte_count += len(ui.node_texts[node.text_idx].text)
	}

	// Rewritten in place when it fits, which keeps the pools in visiting order.
	memo := &memos.memos[memo_idx]
	if int(memo.node_count) != len(nodes) {
		memos.dead_nodes += int(memo.node_count)
		memo.first_node = i32(len(memos.inputs))
		memo.node_count = i32(len(nodes))
		resize(&memos.inputs, len(memos.inputs) + len(nodes))
		resize(&memos.outputs, len(memos.outputs) + len(nodes))
	}
	if int(memo.text_count) != text_count {
		memos.dead_texts += int(memo.text_count)
		memo.first_text = i32(len(memos.texts))
		memo.text_count = i32(text_count)
		resize(&memos.texts, len(memos.texts) + text_count)
	}
	if int(memo.byte_cap) < byte_count {
		memos.dead_bytes += int(memo.byte_cap)
		memo.first_byte = i32(len(memos.bytes))
		memo.byte_cap = i32(byte_count)
		resize(&memos.bytes, len(memos.bytes) + byte_count)
	}
	memo.byte_count = i32(byte_count)

	inputs := memos.inputs[memo.first_node:][:memo.node_count]
	outputs := memos.outputs[memo.first_node:][:memo.node_count]
	texts := memos.texts[memo.first_text:][:memo.text_count]
	text_idx := 0
	byte_at := int(memo.first_byte)
	for &node, i in nodes {
		inputs[i] = layout_memo_input(ui, &node, root_idx, i == 0)
		outputs[i] = {
			x      = node.x,
			y      = node.y,
			w      = node.w,
			h      = node.h,
			pref_s = node.pref_s,
			min_s  = node.min_s,
		}
		if node.kind != .Text do continue

		nt := &ui.node_texts[node.text_idx]
		copy(memos.bytes[byte_at:], nt.text)
		texts[text_idx] = {
			node       = i32(i),
			text_start = i32(byte_at),
			text_end   = i32(byte_at + len(nt.text)),
			font       = nt.layout.font,
			style      = nt.style,
			shaped     = nt.layout.single[0].shape,
		}
		text_idx += 1
		byte_at += len(nt.text)
	}
	memo.frame = ui.frame
	memo.node = root_idx
	memo.pref_w = slot.pref_w
	memo.min_w = slot.min_w
	slot.memo = memo_idx
}

@(private)
layout_memo_new :: proc(ui: ^UI, id: Id) -> i32 {
	memos := &ui.layout_memos
	memo_idx: i32
	if len(memos.unused) > 0 {
		memo_idx = pop(&memos.unused)
	} else {
		if memos.memos == nil {
			memos.memos = make([dynamic]Layout_Memo, 0, 256, ui.allocator)
			memos.inputs = make([dynamic]Layout_Memo_Input, 0, 1024, ui.allocator)
			memos.outputs = make([dynamic]Layout_Memo_Output, 0, 1024, ui.allocator)
			memos.texts = make([dynamic]Layout_Memo_Text, 0, 256, ui.allocator)
			memos.bytes = make([dynamic]u8, 0, 4096, ui.allocator)
			memos.live = make([dynamic]i32, 0, 256, ui.allocator)
			memos.unused = make([dynamic]i32, 0, 64, ui.allocator)
			memos.by_id = make(map[Id]i32, 256, ui.allocator)
		}
		memo_idx = i32(len(memos.memos))
		append(&memos.memos, Layout_Memo{})
	}
	memos.memos[memo_idx] = {
		id   = id,
		used = true,
	}
	append(&memos.live, memo_idx)
	memos.by_id[id] = memo_idx

	fast_size := max(len(memos.fast), 1024)
	for fast_size < len(memos.by_id) * 4 {
		fast_size *= 2
	}
	if fast_size != len(memos.fast) {
		delete(memos.fast, ui.allocator)
		memos.fast = make([]i32, fast_size, ui.allocator)
	}
	memos.fast[u64(id) & u64(fast_size - 1)] = memo_idx + 1
	return memo_idx
}

@(private)
layout_memo_drop_ranges :: proc(memos: ^Layout_Memos, memo: ^Layout_Memo) {
	memos.dead_nodes += int(memo.node_count)
	memos.dead_texts += int(memo.text_count)
	memos.dead_bytes += int(memo.byte_cap)
	memo^ = {
		id     = memo.id,
		used   = memo.used,
		frame  = memo.frame,
		node   = memo.node,
		pref_w = memo.pref_w,
		min_w  = memo.min_w,
	}
}

// Drops the memos last frame didn't use: only those can match. A new font set drops them all.
@(private)
layout_memos_evict :: proc(ui: ^UI) {
	memos := &ui.layout_memos
	if memos.fonts != ui.fonts || memos.bold_text != ui.system.bold_text {
		layout_memos_clear(ui)
		memos.fonts = ui.fonts
		memos.bold_text = ui.system.bold_text
	}

	for live_at := 0; live_at < len(memos.live); {
		memo_idx := memos.live[live_at]
		memo := &memos.memos[memo_idx]
		if memo.frame + 1 >= ui.frame {
			live_at += 1
			continue
		}

		delete_key(&memos.by_id, memo.id)
		slot := &memos.fast[u64(memo.id) & u64(len(memos.fast) - 1)]
		if slot^ == memo_idx + 1 do slot^ = 0
		layout_memo_drop_ranges(memos, memo)
		memo.used = false
		append(&memos.unused, memo_idx)
		unordered_remove(&memos.live, live_at)
	}
	many_dead :=
		memos.dead_nodes > len(memos.inputs) / 2 ||
		memos.dead_texts > len(memos.texts) / 2 ||
		memos.dead_bytes > len(memos.bytes) / 2
	if many_dead && memos.dead_nodes + memos.dead_texts + memos.dead_bytes > 4096 {
		layout_memos_compact(ui)
	}
}

// Copies the live ranges into new pools, in the order they were in.
@(private)
layout_memos_compact :: proc(ui: ^UI) {
	memos := &ui.layout_memos
	order := make([dynamic]i32, 0, len(memos.live), ui.temp)
	for memo_idx in memos.live {
		if memos.memos[memo_idx].node_count > 0 do append(&order, memo_idx)
	}
	all_memos := memos.memos[:]
	context.user_ptr = &all_memos
	slice.sort_by(order[:], proc(a, b: i32) -> bool {
		memos := (^[]Layout_Memo)(context.user_ptr)^
		return memos[a].first_node < memos[b].first_node
	})

	live_nodes := len(memos.inputs) - memos.dead_nodes
	live_texts := len(memos.texts) - memos.dead_texts
	live_bytes := len(memos.bytes) - memos.dead_bytes
	inputs := make([dynamic]Layout_Memo_Input, 0, max(live_nodes, 1024), ui.allocator)
	outputs := make([dynamic]Layout_Memo_Output, 0, max(live_nodes, 1024), ui.allocator)
	texts := make([dynamic]Layout_Memo_Text, 0, max(live_texts, 256), ui.allocator)
	bytes := make([dynamic]u8, 0, max(live_bytes, 4096), ui.allocator)
	for memo_idx in order {
		memo := &memos.memos[memo_idx]
		first_node := i32(len(inputs))
		append(&inputs, ..memos.inputs[memo.first_node:][:memo.node_count])
		append(&outputs, ..memos.outputs[memo.first_node:][:memo.node_count])
		first_text := i32(len(texts))
		append(&texts, ..memos.texts[memo.first_text:][:memo.text_count])
		first_byte := i32(len(bytes))
		append(&bytes, ..memos.bytes[memo.first_byte:][:memo.byte_count])
		for &saved_text in texts[first_text:] {
			saved_text.text_start += first_byte - memo.first_byte
			saved_text.text_end += first_byte - memo.first_byte
		}
		memo.first_node = first_node
		memo.first_text = first_text
		memo.first_byte = first_byte
		memo.byte_cap = memo.byte_count
	}
	delete(memos.inputs)
	delete(memos.outputs)
	delete(memos.texts)
	delete(memos.bytes)
	memos.inputs = inputs
	memos.outputs = outputs
	memos.texts = texts
	memos.bytes = bytes
	memos.dead_nodes = 0
	memos.dead_texts = 0
	memos.dead_bytes = 0
}

// Their texts point into shapes, which are going.
@(private)
layout_memos_clear :: proc(ui: ^UI) {
	memos := &ui.layout_memos
	clear(&memos.memos)
	clear(&memos.live)
	clear(&memos.unused)
	clear(&memos.by_id)
	slice.zero(memos.fast)
	clear(&memos.inputs)
	clear(&memos.outputs)
	clear(&memos.texts)
	clear(&memos.bytes)
	memos.dead_nodes = 0
	memos.dead_texts = 0
	memos.dead_bytes = 0
}

layout_memos_destroy :: proc(ui: ^UI) {
	memos := &ui.layout_memos
	delete(memos.memos)
	delete(memos.live)
	delete(memos.unused)
	delete(memos.by_id)
	delete(memos.fast, ui.allocator)
	delete(memos.inputs)
	delete(memos.outputs)
	delete(memos.texts)
	delete(memos.bytes)
	delete(memos.slots)
}

@(private)
layout_hit :: #force_inline proc(ui: ^UI, node_idx: i32) -> ^Layout_Memo {
	slot := &ui.layout_memos.slots[node_idx]
	if slot.frame != ui.frame || !slot.hit do return nil
	return &ui.layout_memos.memos[slot.memo]
}

// Replays the whole subtree once its width matches: its heights and places too, which the later
// passes keep when what they give its root matches, and overwrite otherwise.
@(private)
layout_memo_replay :: proc(ui: ^UI, memo: ^Layout_Memo, root_idx: i32) {
	memos := &ui.layout_memos
	nodes := ui.nodes[root_idx:][:memo.node_count]
	outputs := memos.outputs[memo.first_node:][:memo.node_count]
	for i in 1 ..< len(nodes) {
		node := &nodes[i]
		saved := &outputs[i]
		node.x = saved.x
		node.y = saved.y
		node.w = saved.w
		node.h = saved.h
		node.pref_s = saved.pref_s
		node.min_s = saved.min_s
	}
	for &saved_text in memos.texts[memo.first_text:][:memo.text_count] {
		nt := &ui.node_texts[nodes[saved_text.node].text_idx]
		shaped := saved_text.shaped
		invariant(!shaped.pending, "dui: a layout memo holds a pending shape")
		// What shape does on a hit: the shape stays alive while it's shown.
		(^Shape_Entry)(shaped).frame = ui.frame
		line_h := line_height_of(nt.style)
		nt.layout = layout_line(ui, nt.text, saved_text.font, nt.style.size, line_h, shaped, ui.temp)
	}
}

@(private)
same_bits :: #force_inline proc(a, b: f32) -> bool {
	return transmute(u32)a == transmute(u32)b
}

// The passes below replay a matching subtree's memo while what its parent gives it is unchanged,
// and lay it out afresh, then record it, otherwise.
@(private)
measure_w :: proc(ui: ^UI, node_idx: i32) {
	node := &ui.nodes[node_idx]
	if !layout_memo_candidate(ui, node, node_idx) {
		measure_w_fresh(ui, node_idx)
		return
	}

	// Unless the tree above changed, the memo this node had last frame.
	memos := &ui.layout_memos
	memo_idx := memos.slots[node_idx].memo
	last_frame := memos.slots[node_idx].frame + 1 == ui.frame
	same_memo := last_frame && memo_idx >= 0 && int(memo_idx) < len(memos.memos)
	if !same_memo || memos.memos[memo_idx].id != node.id || !memos.memos[memo_idx].used {
		memo_idx = layout_memo_find(ui, node.id)
	}
	hit := memo_idx >= 0 && layout_memo_matches(ui, &ui.layout_memos.memos[memo_idx], node_idx)
	if hit {
		memo := &ui.layout_memos.memos[memo_idx]
		memo.frame = ui.frame
		memo.node = node_idx
		node.pref_s = memo.pref_w
		node.min_s = memo.min_w
	} else {
		measure_w_fresh(ui, node_idx)
		node = &ui.nodes[node_idx]
	}
	ui.layout_memos.slots[node_idx] = {
		frame  = ui.frame,
		memo   = memo_idx,
		hit    = hit,
		pref_w = node.pref_s,
		min_w  = node.min_s,
	}
}

@(private)
distribute_w :: proc(ui: ^UI, node_idx: i32) {
	if memo := layout_hit(ui, node_idx); memo != nil {
		outputs := ui.layout_memos.outputs[memo.first_node:]
		if same_bits(ui.nodes[node_idx].w, outputs[0].w) {
			layout_memo_replay(ui, memo, node_idx)
			return
		}
		ui.layout_memos.slots[node_idx].hit = false
		// The widths and texts its own layout needs, which the hit skipped.
		measure_w_fresh(ui, node_idx)
	}
	distribute_w_fresh(ui, node_idx)
}

@(private)
measure_h :: proc(ui: ^UI, node_idx: i32) {
	if memo := layout_hit(ui, node_idx); memo != nil {
		node := &ui.nodes[node_idx]
		saved := &ui.layout_memos.outputs[memo.first_node]
		node.pref_s = saved.pref_s
		node.min_s = saved.min_s
		return
	}
	measure_h_fresh(ui, node_idx)
}

@(private)
distribute_h :: proc(ui: ^UI, node_idx: i32) {
	if memo := layout_hit(ui, node_idx); memo != nil {
		if same_bits(ui.nodes[node_idx].h, ui.layout_memos.outputs[memo.first_node].h) do return

		ui.layout_memos.slots[node_idx].hit = false
	}
	distribute_h_fresh(ui, node_idx)
}

@(private)
place :: proc(ui: ^UI, node_idx: i32) {
	slot := &ui.layout_memos.slots[node_idx]
	if slot.frame != ui.frame {
		place_fresh(ui, node_idx)
		return
	}

	if slot.hit {
		node := &ui.nodes[node_idx]
		memo := &ui.layout_memos.memos[slot.memo]
		saved := &ui.layout_memos.outputs[memo.first_node]
		if same_bits(node.x, saved.x) && same_bits(node.y, saved.y) do return

		slot.hit = false
	}
	place_fresh(ui, node_idx)
	layout_memo_record(ui, node_idx, &ui.layout_memos.slots[node_idx])
}
