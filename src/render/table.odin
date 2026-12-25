package renderer

// Tables inside layout.odin's passes. A table node's children are its rows and a row's are its
// cells (Node.table says which). Its Grid_Info holds the table's column and row counts, the gap
// between columns is the table's gap and between rows its row_gap, and each cell's Grid_Info
// holds its placement: column, row, column span and row span (the span is cut to the rows left,
// in table_row_span). frame.grid holds, from grid_first: each column's min and max content widths,
// its final width, the part of the table's width it asks for, whether it has a px width, and each
// row's height.
//   measure_w: place the cells, then size the columns from their min and max content widths
//   resolve_w: give the columns their widths, from the table's width, and resolve each cell
//   measure_h: size the rows from the cells' heights, spanning cells over their rows
//   place:     give the rows the height the table is given, then place each cell in its rows
// A column never goes below its min content, and what is left goes first to the columns with a
// percentage, then to those with a px width and then to the others, as CSS's auto table layout does.
//
// frame.grid grows while children are laid out (a nested grid or table), so a slice of it is
// only taken after the children are done: table_sizes is called again wherever a child may run.

@(private = "file")
Table_Sizes :: struct {
	min, max, width: []f32,
	percent, fixed:  []f32, // fixed is 1 for a column with a px width
	height:          []f32,
}

@(private = "file")
table_sizes :: proc(frame: ^Frame, table_idx: int) -> Table_Sizes {
	info := grid_of(frame, &frame.nodes[table_idx])
	cols := int(info.grid_columns)
	rows := int(info.grid_rows)
	area := frame.grid[info.grid_first:][:5 * cols + rows]

	return Table_Sizes {
		min = area[0:cols],
		max = area[cols:2 * cols],
		width = area[2 * cols:3 * cols],
		percent = area[3 * cols:4 * cols],
		fixed = area[4 * cols:5 * cols],
		height = area[5 * cols:][:rows],
	}
}

// table_caption_idx is a table's caption, its first child, or -1 without one.
@(private = "file")
table_caption_idx :: proc(frame: ^Frame, table_idx: int) -> int {
	first := table_idx + 1
	if first < int(frame.nodes[table_idx].end) && frame.nodes[first].table == .Caption do return first
	return -1
}

// table_col_width is column c's px width from its column elements, 0 when it is auto.
@(private = "file")
table_col_width :: proc(frame: ^Frame, table_idx, c: int) -> f32 {
	columns := grid_of(frame, &frame.nodes[table_idx]).columns
	if c >= int(columns.count) do return 0

	size := frame.tracks[columns.first + u32(c)].min
	if size.unit != .Px do return 0
	return size.value
}

// table_col_percent is column c's percentage width from its column elements, 0 without one.
@(private = "file")
table_col_percent :: proc(frame: ^Frame, table_idx, c: int) -> f32 {
	columns := grid_of(frame, &frame.nodes[table_idx]).columns
	if c >= int(columns.count) do return 0

	size := frame.tracks[columns.first + u32(c)].min
	if size.unit != .Percent do return 0
	return size.value
}

// table_spacing is the table's space between columns and between rows, its cells' edges
// included.
table_spacing :: proc(frame: ^Frame, table_idx: int) -> [2]f32 {
	return {frame.nodes[table_idx].gap, grid_of(frame, &frame.nodes[table_idx]).row_gap}
}

@(private = "file")
cell_span :: proc(info: ^Grid_Info) -> (col, row, col_span: int) {
	return int(info.cell[0]), int(info.cell[1]), max(int(info.cell[2]), 1)
}

// table_row_span is a cell's row span, cut to the rows from its own row to the table's last.
@(private = "file")
table_row_span :: proc(info: ^Grid_Info, rows, row: int) -> int {
	return clamp(int(info.cell[3]), 1, rows - row)
}

// table_place_cells puts each cell in its column and row, as CSS's auto placement does: row by
// row, each in the first columns its row has free, and the table's column and row counts.
@(private = "file")
table_place_cells :: proc(frame: ^Frame, table_idx: int) {
	end := int(frame.nodes[table_idx].end)
	rows := 0
	for row_idx := table_idx + 1; row_idx < end; row_idx = int(frame.nodes[row_idx].end) {
		if frame.nodes[row_idx].table == .Caption do continue
		rows += 1
	}

	occupied := make([][dynamic]bool, rows)
	defer {
		for row in occupied do delete(row)
		delete(occupied)
	}

	cols := 0
	row := 0
	for row_idx := table_idx + 1; row_idx < end; row_idx = int(frame.nodes[row_idx].end) {
		if frame.nodes[row_idx].table == .Caption do continue
		cell_end := int(frame.nodes[row_idx].end)
		col := 0
		for cell_idx := row_idx + 1;
		    cell_idx < cell_end;
		    cell_idx = int(frame.nodes[cell_idx].end) {
			info := grid_add(frame, &frame.nodes[cell_idx])
			_, _, col_span := cell_span(info)
			row_span := table_row_span(info, rows, row)

			for is_taken(occupied[row], col) do col += 1
			for r in row ..< row + row_span {
				for len(occupied[r]) < col + col_span do append(&occupied[r], false)
				for c in col ..< col + col_span do occupied[r][c] = true
			}

			info.cell[0] = u16(col)
			info.cell[1] = u16(row)
			col += col_span
			cols = max(cols, col)
		}
		row += 1
	}

	info := grid_add(frame, &frame.nodes[table_idx])
	info.grid_columns = u16(cols)
	info.grid_rows = u16(rows)
}

@(private = "file")
is_taken :: proc(row: [dynamic]bool, col: int) -> bool {
	return col < len(row) && row[col]
}

@(private = "file")
cell_min_max :: proc(cell: ^Node) -> (min_w, max_w: f32) {
	min_w = clamp_w(cell, cell.min_content)
	max_w = clamp_w(cell, cell.content_w)
	if cell.w_mode == .Fixed do max_w = clamp_w(cell, max(cell.w, min_w))
	return min_w, max(max_w, min_w)
}

// spread gives a spanning cell's extra `need` to the sizes it spans, in proportion to their
// weights, equally when the weights are all 0.
@(private = "file")
spread :: proc(sizes, weights: []f32, need: f32) {
	if need <= 0 || len(sizes) == 0 do return

	total: f32
	for w in weights do total += w
	for &size, i in sizes {
		share := need / f32(len(sizes))
		if total > 0 do share = need * weights[i] / total
		size += share
	}
}

// spread_percent gives the percentage of a spanning cell to the columns it spans without one of
// their own, in proportion to their max content.
@(private = "file")
spread_percent :: proc(sizes: ^Table_Sizes, col, span: int, percent: f32) {
	if percent <= 0 do return

	left := percent
	autos := 0
	total: f32
	for c in col ..< col + span {
		left -= sizes.percent[c]
		if sizes.percent[c] > 0 do continue
		autos += 1
		total += sizes.max[c]
	}
	if left <= 0 || autos == 0 do return

	for c in col ..< col + span {
		if sizes.percent[c] > 0 do continue
		share := left / f32(autos)
		if total > 0 do share = left * sizes.max[c] / total
		sizes.percent[c] = share
	}
}

// spread_cells sizes the columns from the cells that span span columns: a single one widens its
// column, a spanning one spreads what it needs past the columns' own sizes.
@(private = "file")
spread_cells :: proc(frame: ^Frame, table_idx, span_want: int, spacing: f32) {
	end := int(frame.nodes[table_idx].end)
	for row_idx := table_idx + 1; row_idx < end; row_idx = int(frame.nodes[row_idx].end) {
		if frame.nodes[row_idx].table == .Caption do continue
		cell_end := int(frame.nodes[row_idx].end)
		for cell_idx := row_idx + 1;
		    cell_idx < cell_end;
		    cell_idx = int(frame.nodes[cell_idx].end) {
			cell := &frame.nodes[cell_idx]
			col, _, span := cell_span(grid_of(frame, cell))
			sizes := table_sizes(frame, table_idx)
			if span != span_want || col + span > len(sizes.min) do continue

			min_w, max_w := cell_min_max(cell)
			if span == 1 {
				sizes.min[col] = max(sizes.min[col], min_w)
				sizes.percent[col] = max(sizes.percent[col], cell.percent_w)
				// A cell with a px width says how wide the column is at most, whatever is in the others.
				cell_fixed: f32 = 0
				if cell.w_mode == .Fixed do cell_fixed = 1
				if cell_fixed > sizes.fixed[col] do sizes.max[col] = 0
				if cell_fixed >= sizes.fixed[col] do sizes.max[col] = max(sizes.max[col], max_w)
				sizes.fixed[col] = max(sizes.fixed[col], cell_fixed)
				sizes.max[col] = max(sizes.max[col], sizes.min[col])
				continue
			}

			gaps := f32(span - 1) * spacing
			sum_min, sum_max: f32
			for c in col ..< col + span {
				sum_min += sizes.min[c]
				sum_max += sizes.max[c]
			}
			spread(sizes.min[col:col + span], sizes.max[col:col + span], min_w - gaps - sum_min)
			spread(sizes.max[col:col + span], sizes.max[col:col + span], max_w - gaps - sum_max)
			spread_percent(&sizes, col, span, cell.percent_w)
		}
	}
}

// table_measure_w sizes the columns from the cells' min and max content widths and returns the
// table's max and min content widths, padding included.
table_measure_w :: proc(frame: ^Frame, table_idx: int) -> (max_content, min_content: f32) {
	table_place_cells(frame, table_idx)
	caption_max, caption_min: f32
	if caption := table_caption_idx(frame, table_idx); caption >= 0 {
		measure_w(frame, caption)
		caption_max = frame.nodes[caption].content_w
		caption_min = frame.nodes[caption].min_content
	}
	end := int(frame.nodes[table_idx].end)
	for row_idx := table_idx + 1; row_idx < end; row_idx = int(frame.nodes[row_idx].end) {
		if frame.nodes[row_idx].table == .Caption do continue
		cell_end := int(frame.nodes[row_idx].end)
		for cell_idx := row_idx + 1;
		    cell_idx < cell_end;
		    cell_idx = int(frame.nodes[cell_idx].end) {
			measure_w(frame, cell_idx)
		}
	}

	info := grid_of(frame, &frame.nodes[table_idx])
	cols := int(info.grid_columns)
	rows := int(info.grid_rows)
	info.grid_first = u32(len(frame.grid))
	resize(&frame.grid, len(frame.grid) + 5 * cols + rows)
	spacing := table_spacing(frame, table_idx)
	for &value in frame.grid[info.grid_first:][:5 * cols] do value = 0
	for span in 1 ..= max(cols, 1) {
		spread_cells(frame, table_idx, span, spacing[0])
	}

	for c in 0 ..< cols {
		width := table_col_width(frame, table_idx, c)
		sizes := table_sizes(frame, table_idx)
		sizes.min[c] = max(sizes.min[c], width)
		sizes.max[c] = max(sizes.max[c], width)
		if width > 0 do sizes.fixed[c] = 1
		sizes.percent[c] = max(sizes.percent[c], table_col_percent(frame, table_idx, c))
	}

	node := &frame.nodes[table_idx]
	gaps := f32(cols + 1) * spacing[0]
	sizes := table_sizes(frame, table_idx)
	percents_left: f32 = 1
	rest: f32
	for c in 0 ..< cols {
		max_content += sizes.max[c]
		min_content += sizes.min[c]
		// The columns can't ask for more than the whole table.
		sizes.percent[c] = min(sizes.percent[c], percents_left)
		percents_left -= sizes.percent[c]
		if sizes.percent[c] == 0 do rest += sizes.max[c]
	}

	// A table wide enough for its columns to have the part they ask for.
	MAX_TABLE :: 1e6
	percents_max: f32
	for c in 0 ..< cols {
		if sizes.percent[c] > 0 do percents_max = max(percents_max, sizes.max[c] / sizes.percent[c])
	}
	if percents_left < 1 && rest > 0 {
		percents_max = max(percents_max, rest / max(percents_left, 1e-6))
	}
	max_content = max(max_content, min(percents_max, MAX_TABLE))

	pad_x := node.padding[1] + node.padding[3]
	return max(max_content + gaps, caption_max) + pad_x,
		max(min_content + gaps, caption_min) + pad_x
}

// table_resolve_w gives the table w wide (its border box): its columns take the width the cells
// need, and each cell takes the width of the columns it spans. A column with a width of its own
// keeps it and the rest goes to the auto columns; table-layout: fixed sizes the columns from the
// first row alone.
table_resolve_w :: proc(frame: ^Frame, table_idx: int, w: f32) {
	spacing := table_spacing(frame, table_idx)
	cols := len(table_sizes(frame, table_idx).width)
	node := &frame.nodes[table_idx]
	inner := max(w - node.padding[1] - node.padding[3], 0)
	if caption := table_caption_idx(frame, table_idx); caption >= 0 {
		resolve_w(frame, caption, inner)
	}
	avail := max(inner - f32(cols + 1) * spacing[0], 0)

	percent := make([]f32, cols, context.temp_allocator)
	fixed := make([]bool, cols, context.temp_allocator)
	cell_width := make([]f32, cols, context.temp_allocator)
	end := int(frame.nodes[table_idx].end)
	for row_idx := table_idx + 1; row_idx < end; row_idx = int(frame.nodes[row_idx].end) {
		if frame.nodes[row_idx].table == .Caption do continue
		if node.fixed_layout && row_idx != table_idx + 1 do break

		cell_end := int(frame.nodes[row_idx].end)
		for cell_idx := row_idx + 1;
		    cell_idx < cell_end;
		    cell_idx = int(frame.nodes[cell_idx].end) {
			cell := &frame.nodes[cell_idx]
			col, _, span := cell_span(grid_of(frame, cell))
			if span == 1 do percent[col] = cell.percent_w
			if span != 1 || cell.w_mode != .Fixed do continue

			// An earlier pass may have resolved the cell's percentages, which its column leaves out.
			percents_resolve_w(frame, cell_idx, 0)
			fixed[col] = true
			min_w, _ := cell_min_max(cell)
			cell_width[col] = max(cell.w, min_w)
		}
	}

	sizes := table_sizes(frame, table_idx)
	if node.fixed_layout {
		for c in 0 ..< cols {
			if width := table_col_width(frame, table_idx, c); width > 0 {
				fixed[c] = true
				cell_width[c] = max(width, sizes.min[c])
			}
			if col_percent := table_col_percent(frame, table_idx, c); col_percent > 0 {
				percent[c] = col_percent
			}
		}
		fixed_columns(sizes.width, cell_width, percent, fixed, avail)
	} else {
		auto_columns(sizes, avail)
	}

	end = int(frame.nodes[table_idx].end)
	for row_idx := table_idx + 1; row_idx < end; row_idx = int(frame.nodes[row_idx].end) {
		if frame.nodes[row_idx].table == .Caption do continue
		cell_end := int(frame.nodes[row_idx].end)
		for cell_idx := row_idx + 1;
		    cell_idx < cell_end;
		    cell_idx = int(frame.nodes[cell_idx].end) {
			col, _, span := cell_span(grid_of(frame, &frame.nodes[cell_idx]))
			widths := table_sizes(frame, table_idx).width
			span_w := f32(span - 1) * spacing[0]
			for c in col ..< col + span do span_w += widths[c]

			// Percentages are of the table's width. The columns are sized without them, so they don't
			// widen the cell.
			cell := &frame.nodes[cell_idx]
			min_w := cell.min_w
			percents_resolve_w(frame, cell_idx, inner)
			cell.min_w = min_w
			// Its max width kept its column from growing with its content; the cell fills the column.
			max_w := cell.max_w
			cell.max_w = max(f32)
			resolve_w(frame, cell_idx, span_w)
			frame.nodes[cell_idx].max_w = max_w
		}
	}
}

// fixed_columns sizes the columns of table-layout: fixed. The auto ones share what the others
// leave; without any, the others grow to fill the table.
@(private = "file")
fixed_columns :: proc(widths, cell_width, percent: []f32, fixed: []bool, avail: f32) {
	used, fixed_sum, percent_sum: f32
	auto_count := 0
	for &width, c in widths {
		width = 0
		switch {
		case fixed[c]:
			width = cell_width[c]
			fixed_sum += width
		case percent[c] > 0:
			width = percent[c] * avail
			percent_sum += width
		case:
			auto_count += 1
		}
		used += width
	}

	left := avail - used
	if left <= 0 do return

	for &width, c in widths {
		is_auto := !fixed[c] && percent[c] <= 0
		switch {
		case auto_count > 0:
			if is_auto do width = left / f32(auto_count)
		case fixed_sum > 0:
			if fixed[c] do width += left * width / fixed_sum
		case percent_sum > 0:
			width += left * width / percent_sum
		}
	}
}

// auto_columns sizes the columns of an auto table. They go from their min content to their
// percentage, then to their px width and last to their max content, as far as the width reaches.
@(private = "file")
auto_columns :: proc(sizes: Table_Sizes, avail: f32) {
	cols := len(sizes.width)
	wanted :: proc(sizes: Table_Sizes, c, step: int, avail: f32) -> f32 {
		if step == 0 do return sizes.min[c]
		if sizes.percent[c] > 0 do return max(sizes.percent[c] * avail, sizes.min[c])
		if step == 3 || step == 2 && sizes.fixed[c] > 0 do return sizes.max[c]
		return sizes.min[c]
	}

	below: f32
	for step in 0 ..= 3 {
		sum: f32
		for c in 0 ..< cols do sum += wanted(sizes, c, step, avail)
		if step > 0 && avail < sum {
			part := max(avail - below, 0) / (sum - below)
			for c in 0 ..< cols {
				from := wanted(sizes, c, step - 1, avail)
				sizes.width[c] = from + part * (wanted(sizes, c, step, avail) - from)
			}
			return
		}

		for c in 0 ..< cols do sizes.width[c] = wanted(sizes, c, step, avail)
		if avail <= sum do return
		below = sum
	}

	spread_extra(sizes, avail - below)
}

// spread_extra gives the columns the width past their max content: to the auto ones in proportion
// to it, else to those with a px width, else to those with a percentage.
@(private = "file")
spread_extra :: proc(sizes: Table_Sizes, extra: f32) {
	kind :: proc(sizes: Table_Sizes, c: int) -> int {
		if sizes.percent[c] > 0 do return 2
		return int(sizes.fixed[c])
	}

	for taker in 0 ..= 2 {
		count := 0
		total: f32
		for c in 0 ..< len(sizes.width) {
			if kind(sizes, c) != taker do continue
			count += 1
			if taker == 2 {
				total += sizes.percent[c]
			} else {
				total += sizes.max[c]
			}
		}
		if count == 0 do continue

		for c in 0 ..< len(sizes.width) {
			if kind(sizes, c) != taker do continue
			weight := sizes.max[c]
			if taker == 2 do weight = sizes.percent[c]
			share := extra / f32(count)
			if total > 0 do share = extra * weight / total
			sizes.width[c] += share
		}
		return
	}
}

// table_measure_h sizes the rows from the cells' heights, and returns the table's content height,
// padding included. A cell spanning rows that are short of its height adds the rest to them.
table_measure_h :: proc(frame: ^Frame, table_idx: int) -> f32 {
	caption_h: f32
	if caption := table_caption_idx(frame, table_idx); caption >= 0 {
		measure_h(frame, caption)
		caption_h = preferred_h(&frame.nodes[caption])
	}
	end := int(frame.nodes[table_idx].end)
	for row_idx := table_idx + 1; row_idx < end; row_idx = int(frame.nodes[row_idx].end) {
		if frame.nodes[row_idx].table == .Caption do continue
		cell_end := int(frame.nodes[row_idx].end)
		for cell_idx := row_idx + 1;
		    cell_idx < cell_end;
		    cell_idx = int(frame.nodes[cell_idx].end) {
			measure_h(frame, cell_idx)
		}
	}

	sizes := table_sizes(frame, table_idx)
	rows := len(sizes.height)
	for &value in sizes.height do value = 0
	spacing := table_spacing(frame, table_idx)

	row := 0
	for row_idx := table_idx + 1; row_idx < end; row_idx = int(frame.nodes[row_idx].end) {
		if frame.nodes[row_idx].table == .Caption do continue
		if frame.nodes[row_idx].h_mode == .Fixed {
			sizes.height[row] = max(sizes.height[row], frame.nodes[row_idx].h)
		}
		row += 1
	}

	for need, row in baseline_heights(frame, table_idx, rows) {
		sizes.height[row] = max(sizes.height[row], need)
	}

	for span in 1 ..= max(rows, 1) {
		for row_idx := table_idx + 1; row_idx < end; row_idx = int(frame.nodes[row_idx].end) {
			if frame.nodes[row_idx].table == .Caption do continue
			cell_end := int(frame.nodes[row_idx].end)
			for cell_idx := row_idx + 1;
			    cell_idx < cell_end;
			    cell_idx = int(frame.nodes[cell_idx].end) {
				cell := &frame.nodes[cell_idx]
				info := grid_of(frame, cell)
				_, row, _ := cell_span(info)
				row_span := table_row_span(info, rows, row)
				if row_span != span do continue

				sizes = table_sizes(frame, table_idx)
				if span == 1 {
					sizes.height[row] = max(sizes.height[row], preferred_h(cell))
					continue
				}

				sum: f32
				for r in row ..< row + span do sum += sizes.height[r]
				need := preferred_h(cell) - f32(span - 1) * spacing[1] - sum
				spread(sizes.height[row:row + span], sizes.height[row:row + span], need)
			}
		}
	}

	sizes = table_sizes(frame, table_idx)
	content: f32
	for height in sizes.height do content += height

	node := &frame.nodes[table_idx]
	pad_y := node.padding[0] + node.padding[2]
	return content + f32(rows + 1) * spacing[1] + pad_y + caption_h
}

// table_place places the rows and cells in the table's content box at (content_x, content_y).
// Extra height the table is given goes to the rows in proportion to their heights.
table_place :: proc(
	frame: ^Frame,
	table_idx: int,
	content_x, content_y_in, inner_w, inner_h_in: f32,
) {
	caption_h: f32
	if caption := table_caption_idx(frame, table_idx); caption >= 0 {
		caption_h = preferred_h(&frame.nodes[caption])
		place(frame, caption, content_x, content_y_in, caption_h)
	}
	content_y := content_y_in + caption_h
	inner_h := max(inner_h_in - caption_h, 0)

	spacing := table_spacing(frame, table_idx)
	sizes := table_sizes(frame, table_idx)
	rows := len(sizes.height)

	used: f32
	for height in sizes.height do used += height
	spread(sizes.height, sizes.height, inner_h - used - f32(rows + 1) * spacing[1])

	row_y := make([]f32, rows, context.temp_allocator)
	y := content_y + spacing[1]
	for r in 0 ..< rows {
		row_y[r] = y
		y += table_sizes(frame, table_idx).height[r] + spacing[1]
	}

	end := int(frame.nodes[table_idx].end)
	row := 0
	for row_idx := table_idx + 1; row_idx < end; row_idx = int(frame.nodes[row_idx].end) {
		if frame.nodes[row_idx].table == .Caption do continue
		row_node := &frame.nodes[row_idx]
		row_node.box.x = content_x + spacing[0]
		row_node.box.y = row_y[row]
		row_node.box.w = max(inner_w - 2 * spacing[0], 0)
		row_node.box.h = table_sizes(frame, table_idx).height[row]

		cell_end := int(frame.nodes[row_idx].end)
		for cell_idx := row_idx + 1;
		    cell_idx < cell_end;
		    cell_idx = int(frame.nodes[cell_idx].end) {
			info := grid_of(frame, &frame.nodes[cell_idx])
			col, _, _ := cell_span(info)
			row_span := table_row_span(info, rows, row)
			heights := table_sizes(frame, table_idx).height

			x := content_x + spacing[0]
			for c in 0 ..< col {
				x += table_sizes(frame, table_idx).width[c] + spacing[0]
			}
			h := f32(row_span - 1) * spacing[1]
			for r in row ..< row + row_span do h += heights[r]

			cell := &frame.nodes[cell_idx]
			cell.justify = valign_justify(cell.valign)
			place(frame, cell_idx, x, row_y[row], h)
		}
		align_baselines(frame, row_idx)
		row += 1
	}
}

@(private = "file")
valign_justify :: proc(valign: Valign) -> Justify {
	switch valign {
	case .Top, .Baseline:
		return .Start
	case .Middle:
		return .Center
	case .Bottom:
		return .End
	}

	return .Start
}

// Border is one border on one edge of the grid: the candidates for an edge are the cells and
// rows on either side and the table's outer border. The widest wins, a cell over a row over the
// table on a tie, and then the first, which is the cell left or above.
//
// painter is the cell that draws the edge, the later one of its two so that no background covers
// it, and other is the earlier one. Both are -1 without a cell.
@(private = "file")
Border :: struct {
	width:   f32,
	color:   Color,
	style:   Stroke_Style,
	rank:    int,
	painter: int,
	other:   int,
}

@(private = "file")
RANK_TABLE :: 1

@(private = "file")
RANK_ROW :: 2

@(private = "file")
RANK_CELL :: 3

// Edge_Grid is a collapsed table's edges: across[y * cols + x] is the one above row y, over column
// x, and down[y * (cols + 1) + x] the one left of column x, in row y.
@(private = "file")
Edge_Grid :: struct {
	cols, rows:   int,
	across, down: []Border,
}

// Cell_Edges is the grid's edges along one side of a cell.
@(private = "file")
Cell_Edges :: struct {
	edges:              []Border,
	first, step, count: int,
}

@(private = "file")
side_border :: proc(node: ^Node, side, rank: int) -> Border {
	return Border {
		width = node.stroke_widths[side],
		color = node.stroke_colors[side],
		style = node.stroke_styles[side],
		rank = rank,
	}
}

@(private = "file")
strongest :: proc(borders: []Border) -> Border {
	best: Border
	for border in borders {
		if stronger(border, best) do best = border
	}
	return best
}

@(private = "file")
stronger :: proc(a, b: Border) -> bool {
	return a.width > b.width || (a.width == b.width && a.width > 0 && a.rank > b.rank)
}

@(private = "file")
cell_edges :: proc(frame: ^Frame, grid: ^Edge_Grid, cell_idx, side: int) -> Cell_Edges {
	info := grid_of(frame, &frame.nodes[cell_idx])
	col, row, col_span := cell_span(info)
	row_span := table_row_span(info, grid.rows, row)
	line := grid.cols + 1

	switch side {
	case 0:
		return {grid.across, row * grid.cols + col, 1, col_span}
	case 1:
		return {grid.down, row * line + col + col_span, line, row_span}
	case 2:
		return {grid.across, (row + row_span) * grid.cols + col, 1, col_span}
	}
	return {grid.down, row * line + col, line, row_span}
}

// edges_hand_over leaves a side whose edges don't all look the same to the cells across it, as a
// cell draws each of its sides as one line.
@(private = "file")
edges_hand_over :: proc(side: Cell_Edges, cell_idx: int) {
	first := side.edges[side.first]
	alike := true
	for i in 1 ..< side.count {
		edge := side.edges[side.first + i * side.step]
		if edge.width != first.width || edge.color != first.color || edge.style != first.style {
			alike = false
		}
	}
	if alike do return

	for i in 0 ..< side.count {
		edge := &side.edges[side.first + i * side.step]
		if edge.painter == cell_idx && edge.other >= 0 do edge.painter = edge.other
	}
}

// edge_joint is how line ends at the grid point (x, y): the width of the lines crossing it there,
// negative when a stronger one takes the joint and line stops at it.
@(private = "file")
edge_joint :: proc(grid: ^Edge_Grid, x, y: int, line: Border, horizontal: bool) -> f32 {
	left, right, above, below: Border
	if x > 0 do left = grid.across[y * grid.cols + x - 1]
	if x < grid.cols do right = grid.across[y * grid.cols + x]
	if y > 0 do above = grid.down[(y - 1) * (grid.cols + 1) + x]
	if y < grid.rows do below = grid.down[y * (grid.cols + 1) + x]

	width := max(left.width, right.width)
	if horizontal do width = max(above.width, below.width)
	for edge in ([4]Border{left, right, above, below}) {
		if stronger(edge, line) do return -width
	}
	return width
}

// collapse_node swaps a box's CSS border, which the design already pads it by, for the inset
// it has when collapsed, and moves its min sizes with it.
@(private = "file")
collapse_node :: proc(frame: ^Frame, node: ^Node, inset: [4]f32) {
	border := node.stroke_widths
	old_w := node.padding[1] + node.padding[3] + border[1] + border[3]
	old_h := node.padding[0] + node.padding[2] + border[0] + border[2]
	for i in 0 ..< 4 do node.padding[i] += inset[i] - border[i]
	new_w := node.padding[1] + node.padding[3] + inset[1] + inset[3]
	new_h := node.padding[0] + node.padding[2] + inset[0] + inset[2]
	if node.min_w <= old_w do node.min_w = new_w
	if node.min_h <= old_h do node.min_h = new_h
	if node.percents != 0 {
		percents := &frame.percents[node.percents - 1]
		percents.padding_px = node.padding
		percents.min_w_px = node.min_w
		percents.min_h_px = node.min_h
	}

	node.collapse = true
	node.edge_inset = inset
}

// table_collapse resolves border-collapse: collapse once the table's subtree is built. Each grid
// edge is drawn once, as its winning border, by a cell beside it (push_collapsed), whether the
// border is a cell's, a row's or the table's. A cell's inset is half of each side's winner, so
// cells meet on the edge's centre line. The table's is half of the widest on its top and bottom
// and of the first row's on its left and right. The table itself only draws the outer sides it
// wins where a row is short of cells, inside its box. A side that spans several edges takes the
// winner of its first edge.
table_collapse :: proc(frame: ^Frame, table_idx: int) {
	table_place_cells(frame, table_idx)
	table_info := grid_of(frame, &frame.nodes[table_idx])
	cols := int(table_info.grid_columns)
	rows := int(table_info.grid_rows)
	table_end := int(frame.nodes[table_idx].end)

	row_nodes := make([dynamic]int, context.temp_allocator)
	for row_idx := table_idx + 1; row_idx < table_end; row_idx = int(frame.nodes[row_idx].end) {
		if frame.nodes[row_idx].table == .Caption do continue
		append(&row_nodes, row_idx)
	}

	owner := make([]int, rows * cols, context.temp_allocator)
	for &o in owner do o = -1
	cells := make([dynamic]int, context.temp_allocator)
	for row_idx in row_nodes {
		row_end := int(frame.nodes[row_idx].end)
		for cell_idx := row_idx + 1;
		    cell_idx < row_end;
		    cell_idx = int(frame.nodes[cell_idx].end) {
			col, row, col_span := cell_span(grid_of(frame, &frame.nodes[cell_idx]))
			row_span := table_row_span(grid_of(frame, &frame.nodes[cell_idx]), rows, row)
			for r in row ..< row + row_span {
				for c in col ..< col + col_span do owner[r * cols + c] = cell_idx
			}
			append(&cells, cell_idx)
		}
	}

	grid := Edge_Grid {
		cols   = cols,
		rows   = rows,
		across = make([]Border, (rows + 1) * cols, context.temp_allocator),
		down   = make([]Border, rows * (cols + 1), context.temp_allocator),
	}
	table_sides: [4]Border
	for y in 0 ..= rows {
		for x in 0 ..< cols {
			above := -1 if y == 0 else owner[(y - 1) * cols + x]
			below := -1 if y == rows else owner[y * cols + x]
			if above >= 0 {
				_, above_row, _ := cell_span(grid_of(frame, &frame.nodes[above]))
				above_span := table_row_span(grid_of(frame, &frame.nodes[above]), rows, above_row)
				if above_row + above_span > y do continue
			}

			candidates: [6]Border
			n := 0
			if above >= 0 {
				candidates[n] = side_border(&frame.nodes[above], 2, RANK_CELL)
				n += 1
			}
			if below >= 0 {
				candidates[n] = side_border(&frame.nodes[below], 0, RANK_CELL)
				n += 1
			}
			if y > 0 {
				candidates[n] = side_border(&frame.nodes[row_nodes[y - 1]], 2, RANK_ROW)
				n += 1
			}
			if y < rows {
				candidates[n] = side_border(&frame.nodes[row_nodes[y]], 0, RANK_ROW)
				n += 1
			}
			if y == 0 || y == rows {
				side := 0 if y == 0 else 2
				candidates[n] = side_border(&frame.nodes[table_idx], side, RANK_TABLE)
				n += 1
			}

			winner := strongest(candidates[:n])
			winner.painter = max(above, below)
			winner.other = min(above, below)
			if winner.painter < 0 && winner.rank == RANK_TABLE {
				winner.painter = table_idx
				side := 0 if y == 0 else 2
				table_sides[side] = winner
			}
			grid.across[y * cols + x] = winner
		}
	}

	for y in 0 ..< rows {
		for x in 0 ..= cols {
			left := -1 if x == 0 else owner[y * cols + x - 1]
			right := -1 if x == cols else owner[y * cols + x]
			if left >= 0 {
				left_col, _, left_span := cell_span(grid_of(frame, &frame.nodes[left]))
				if left_col + left_span > x do continue
			}

			candidates: [4]Border
			n := 0
			if left >= 0 {
				candidates[n] = side_border(&frame.nodes[left], 1, RANK_CELL)
				n += 1
			}
			if right >= 0 {
				candidates[n] = side_border(&frame.nodes[right], 3, RANK_CELL)
				n += 1
			}
			if x == 0 || x == cols {
				side := 3 if x == 0 else 1
				candidates[n] = side_border(&frame.nodes[table_idx], side, RANK_TABLE)
				n += 1
			}

			winner := strongest(candidates[:n])
			winner.painter = max(left, right)
			winner.other = min(left, right)
			if winner.painter < 0 && winner.rank == RANK_TABLE {
				winner.painter = table_idx
				side := 3 if x == 0 else 1
				table_sides[side] = winner
			}
			grid.down[y * (cols + 1) + x] = winner
		}
	}

	for row_idx in row_nodes {
		collapse_node(frame, &frame.nodes[row_idx], {})
		row := &frame.nodes[row_idx]
		row.stroke_widths = {}
		row.stroke_width = 0
		row.stroke_sides = false
		row.stroke_multi = false
	}

	for cell_idx in cells {
		for side in 0 ..< 4 do edges_hand_over(cell_edges(frame, &grid, cell_idx, side), cell_idx)
	}

	for cell_idx in cells {
		info := grid_of(frame, &frame.nodes[cell_idx])
		col, row, col_span := cell_span(info)
		right := col + col_span
		bottom := row + table_row_span(info, rows, row)

		sides: [4]Border
		inset: [4]f32
		for side in 0 ..< 4 {
			edges := cell_edges(frame, &grid, cell_idx, side)
			sides[side] = edges.edges[edges.first]
			inset[side] = sides[side].width / 2
		}
		frame.nodes[cell_idx].joints = {
			{
				edge_joint(&grid, col, row, sides[0], true),
				edge_joint(&grid, right, row, sides[0], true),
			},
			{
				edge_joint(&grid, right, row, sides[1], false),
				edge_joint(&grid, right, bottom, sides[1], false),
			},
			{
				edge_joint(&grid, col, bottom, sides[2], true),
				edge_joint(&grid, right, bottom, sides[2], true),
			},
			{
				edge_joint(&grid, col, row, sides[3], false),
				edge_joint(&grid, col, bottom, sides[3], false),
			},
		}
		apply_winners(frame, cell_idx, sides, inset)
	}

	inset: [4]f32
	if rows > 0 && cols > 0 {
		for x in 0 ..< cols {
			inset[0] = max(inset[0], grid.across[x].width / 2)
			inset[2] = max(inset[2], grid.across[rows * cols + x].width / 2)
		}
		inset[1] = grid.down[cols].width / 2
		inset[3] = grid.down[0].width / 2
	}
	apply_winners(frame, table_idx, table_sides, inset)
}

// apply_winners gives a collapsed box its inset, and the sides it paints as its stroke.
@(private = "file")
apply_winners :: proc(frame: ^Frame, idx: int, sides: [4]Border, inset: [4]f32) {
	node := &frame.nodes[idx]
	widths: [4]f32
	colors: [4]Color
	styles: [4]Stroke_Style
	for side, i in sides {
		colors[i] = side.color
		styles[i] = side.style
		if side.painter == idx do widths[i] = side.width
	}

	collapse_node(frame, node, inset)
	node.stroke_widths = widths
	node.stroke_colors = colors
	node.stroke_styles = styles
	node.stroke_width = max(widths[0], widths[1], widths[2], widths[3])
	node.stroke_sides = true
	node.stroke_multi = true
	node.stroke_align = .Inside
}

// align_baselines moves the content of a row's baseline cells down so their first lines share a
// baseline: the one with the most above it stays at the top of the row.
@(private = "file")
align_baselines :: proc(frame: ^Frame, row_idx: int) {
	end := int(frame.nodes[row_idx].end)
	top: f32
	for cell_idx := row_idx + 1; cell_idx < end; cell_idx = int(frame.nodes[cell_idx].end) {
		if frame.nodes[cell_idx].valign != .Baseline do continue
		if ascent, ok := first_baseline(frame, cell_idx); ok do top = max(top, ascent)
	}

	for cell_idx := row_idx + 1; cell_idx < end; cell_idx = int(frame.nodes[cell_idx].end) {
		cell := &frame.nodes[cell_idx]
		if cell.valign != .Baseline do continue
		ascent, ok := first_baseline(frame, cell_idx)
		if !ok do continue
		for child := cell_idx + 1; child < int(cell.end); child = int(frame.nodes[child].end) {
			shift_subtree(frame, child, {0, top - ascent})
		}
	}
}

// baseline_heights gives each row the height its baseline cells need: a cell whose first line
// sits lower than the row's highest one moves down by the difference, so its content plus that
// difference. The cells are placed on a trial basis here, since their first lines are where
// their children are placed.
@(private = "file")
baseline_heights :: proc(frame: ^Frame, table_idx, rows: int) -> []f32 {
	need := make([]f32, rows, context.temp_allocator)
	end := int(frame.nodes[table_idx].end)
	for row_idx := table_idx + 1; row_idx < end; row_idx = int(frame.nodes[row_idx].end) {
		if frame.nodes[row_idx].table == .Caption do continue
		cells := make([dynamic]int, context.temp_allocator)
		ascents := make([dynamic]f32, context.temp_allocator)
		top: f32
		for cell_idx := row_idx + 1;
		    cell_idx < int(frame.nodes[row_idx].end);
		    cell_idx = int(frame.nodes[cell_idx].end) {
			cell := &frame.nodes[cell_idx]
			_, row, _ := cell_span(grid_of(frame, cell))
			if cell.valign != .Baseline || table_row_span(grid_of(frame, cell), rows, row) != 1 do continue

			cell.justify = valign_justify(cell.valign)
			place(frame, cell_idx, 0, 0, preferred_h(cell))
			ascent, ok := first_baseline(frame, cell_idx)
			if !ok do continue
			append(&cells, cell_idx)
			append(&ascents, ascent)
			top = max(top, ascent)
		}

		for cell_idx, i in cells {
			_, row, _ := cell_span(grid_of(frame, &frame.nodes[cell_idx]))
			height := top - ascents[i] + preferred_h(&frame.nodes[cell_idx])
			need[row] = max(need[row], height)
		}
	}

	return need
}
