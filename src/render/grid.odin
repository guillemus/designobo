package renderer

// CSS grid (Layout_Mode.Grid) inside layout.odin's passes:
//   measure_w: place the items for the grid's intrinsic column count and size the columns
//              under max-content and min-content constraints
//   resolve_w: expand auto-fill for the final width, place the items, size the columns and give
//              each item the width of its cells
//   measure_h: size the rows from the items' heights
//   place:     size the rows for the final height and put each item in its cells
// Tracks follow CSS's track sizing algorithm, simplified: fixed sizes first, intrinsic ones from
// their items (spanning items spread what they lack equally), free space to the non-flexible
// tracks up to their limit, fr tracks share what is left, and auto tracks stretch over the rest.
// frame.grid holds a grid's column sizes, row sizes, column offsets and row offsets.

@(private = "file")
Sizing :: struct {
	base, limit: f32, // limit < 0 until an item sets it ("infinite")
	min, max:    Track_Size,
	frozen:      bool,
}

@(private = "file", thread_local)
sizing: [dynamic]Sizing

@(private = "file", thread_local)
occupied: [dynamic]bool

@(private = "file", thread_local)
widths: [dynamic]f32

@(private = "file")
MAX_GRID_TRACKS :: 1000

// The column track `column` of a grid whose auto-repeat track repeats `repetitions` times; auto
// past the explicit grid.
grid_col_def :: proc(frame: ^Frame, grid_node: ^Node, column, repetitions: int) -> Track {
	grid_info := grid_of(frame, grid_node)
	remaining := column

	for column_track in frame.tracks[grid_info.columns.first:][:grid_info.columns.count] {
		span := 1
		if column_track.repeat != .None do span = repetitions

		if remaining < span do return column_track

		remaining -= span
	}

	return grid_info.auto_column
}

grid_row_def :: proc(frame: ^Frame, grid_node: ^Node, row: int) -> Track {
	grid_info := grid_of(frame, grid_node)
	if row < int(grid_info.rows.count) {
		return frame.tracks[int(grid_info.rows.first) + row]
	}

	return grid_info.auto_row
}

grid_explicit_cols :: proc(frame: ^Frame, grid_node: ^Node, repetitions: int) -> int {
	grid_info := grid_of(frame, grid_node)
	count := 0

	for column_track in frame.tracks[grid_info.columns.first:][:grid_info.columns.count] {
		if column_track.repeat == .None {
			count += 1
		} else {
			count += repetitions
		}
	}

	return count
}

// A size auto-fill can count with: the max if it is fixed, else the min.
@(private = "file")
fixed_track :: proc(column_track: Track, available: f32) -> f32 {
	to_px :: proc(size: Track_Size, available: f32) -> (f32, bool) {
		#partial switch size.unit {
		case .Px:
			return size.value, true
		case .Percent:
			return max(size.value * available + size.offset, 0), true
		}

		return 0, false
	}

	min_px := to_px(column_track.min, available) or_else 0

	if max_px, ok := to_px(column_track.max, available); ok {
		return max(max_px, min_px)
	}

	return min_px
}

// grid_known_h is the height of an item's cells when their rows have one before their content.
grid_known_h :: proc(frame: ^Frame, grid_idx: int, item: ^Node) -> (h: f32, known: bool) {
	grid_node := &frame.nodes[grid_idx]
	first_row, span := cell_range(grid_of(frame, item).cell, false)
	if span == 0 do return 0, false

	for row in first_row ..< first_row + span {
		row_track := grid_row_def(frame, grid_node, row)
		if row_track.min.unit != .Px || row_track.max.unit != .Px do return 0, false

		h += max(row_track.min.value, row_track.max.value)
	}

	return h + f32(span - 1) * grid_of(frame, grid_node).row_gap, true
}

// grid_ratio_widths gives the items with a ratio the widths their known heights make, once they
// have their cells.
@(private = "file")
grid_ratio_widths :: proc(frame: ^Frame, grid_idx: int) {
	end := int(frame.nodes[grid_idx].end)
	for child_idx := grid_idx + 1; child_idx < end; child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if !in_flow(&frame.nodes[grid_idx], child) || ratio_of(child) <= 0 do continue
		if _, known := known_h(frame, child_idx); !known do continue

		if child.natural.x == 0 {
			ratio_measure_w(frame, child_idx)
		} else if child.w_mode == .Hug && child.percent_w == 0 {
			child.content_w = natural_w(frame, child_idx)
			child.min_content = child.content_w
			if compressible(frame, child) do child.min_content = padding_main(child, true)
		}
	}
}

// How many times the auto-repeat track repeats in a content box `available` wide: as many as
// fit, at least one, and one when the width is not known yet.
grid_reps :: proc(frame: ^Frame, grid_node: ^Node, available: f32, definite: bool) -> int {
	grid_info := grid_of(frame, grid_node)
	repeat_idx := -1
	others_size: f32
	others_count := 0

	for column_track, column in frame.tracks[grid_info.columns.first:][:grid_info.columns.count] {
		if column_track.repeat != .None {
			repeat_idx = column
			continue
		}

		others_size += fixed_track(column_track, available)
		others_count += 1
	}

	if repeat_idx < 0 do return 0

	if !definite do return 1

	repeat_track := frame.tracks[int(grid_info.columns.first) + repeat_idx]
	repeat_size := max(fixed_track(repeat_track, available), 1)
	free_space := available - others_size - f32(others_count) * grid_node.gap
	if free_space < repeat_size do return 1

	fitting := 1 + int((free_space - repeat_size) / (repeat_size + grid_node.gap))

	return min(fitting, MAX_GRID_TRACKS)
}

// Start track and span of a CSS grid-column or grid-row (start line, end line, span) in a grid
// with `explicit` tracks; definite is false for auto placement.
@(private = "file")
line_range :: proc(placement: [3]i16, explicit: int) -> (start, span: int, definite: bool) {
	line :: proc(line_number, explicit: int) -> int {
		if line_number > 0 do return line_number - 1

		return max(explicit + 1 + line_number, 0)
	}

	start_line := int(placement[0])
	end_line := int(placement[1])
	span_count := max(int(placement[2]), 1)

	switch {
	case start_line != 0 && end_line != 0:
		start_track := line(start_line, explicit)
		end_track := line(end_line, explicit)
		if end_track < start_track {
			start_track, end_track = end_track, start_track
		}

		return start_track, max(end_track - start_track, 1), true

	case start_line != 0:
		return line(start_line, explicit), span_count, true

	case end_line != 0:
		return max(line(end_line, explicit) - span_count, 0), span_count, true
	}

	return 0, span_count, false
}

// Where an item's cell starts on an axis, in tracks, and how many tracks it spans.
@(private = "file")
cell_range :: proc(cell: [4]u16, horizontal: bool) -> (first_track, span: int) {
	if horizontal {
		return int(cell[0]), int(cell[2])
	}

	return int(cell[1]), int(cell[3])
}

// Puts the items of grid `grid_idx` in cells, as CSS auto placement does (rows first, sparse),
// and records the grid's size in tracks.
grid_place_items :: proc(frame: ^Frame, grid_idx: int, repetitions: int) {
	grid_node := &frame.nodes[grid_idx]
	grid_info := grid_of(frame, grid_node)
	end := int(grid_node.end)
	explicit_cols := grid_explicit_cols(frame, grid_node, repetitions)
	explicit_rows := int(grid_info.rows.count)

	// Filling columns is filling rows with the axes swapped.
	flow_column := grid_info.flow_column
	if flow_column do explicit_cols, explicit_rows = explicit_rows, explicit_cols

	column_count := max(explicit_cols, 1)
	for child_idx := grid_idx + 1; child_idx < end; child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if !in_flow(grid_node, child) do continue

		child_grid := grid_of(frame, child)
		across := child_grid.grid_row if flow_column else child_grid.grid_column
		start, span, definite := line_range(across, explicit_cols)
		needed := span
		if definite do needed = start + span

		column_count = max(column_count, needed)
	}

	column_count = min(column_count, MAX_GRID_TRACKS)
	row_count := 0
	clear(&occupied)

	cells_free :: proc(column_count, row_count, row, column, row_span, column_span: int) -> bool {
		for r in row ..< min(row + row_span, row_count) {
			for c in column ..< column + column_span {
				if occupied[r * column_count + c] {
					return false
				}
			}
		}

		return true
	}

	claim_cells :: proc(
		child_grid: ^Grid_Info,
		column_count: int,
		row_count: ^int,
		row, column, row_span, column_span: int,
	) {
		if row + row_span > row_count^ {
			row_count^ = row + row_span
			resize(&occupied, column_count * row_count^)
		}

		for r in row ..< row + row_span {
			for c in column ..< column + column_span {
				occupied[r * column_count + c] = true
			}
		}

		child_grid.cell = {u16(column), u16(row), u16(column_span), u16(row_span)}
	}

	// Items with a definite row first (CSS steps 1 and 2), then the rest behind one cursor.
	for pass in 0 ..< 3 {
		cursor_row := 0
		cursor_column := 0

		for child_idx := grid_idx + 1;
		    child_idx < end;
		    child_idx = int(frame.nodes[child_idx].end) {
			child := &frame.nodes[child_idx]
			if !in_flow(grid_node, child) do continue

			child_grid := grid_of(frame, child)
			across := child_grid.grid_column
			along := child_grid.grid_row
			if flow_column do across, along = along, across

			column, column_span, column_set := line_range(across, explicit_cols)
			row, row_span, row_set := line_range(along, explicit_rows)
			column_span = min(column_span, column_count)
			column = min(column, column_count - column_span)
			row_span = min(row_span, MAX_GRID_TRACKS)

			if grid_info.dense {
				cursor_row = 0
				cursor_column = 0
			}

			switch {
			case pass == 0 && row_set && column_set:
			case pass == 1 && row_set && !column_set:
				column = 0
				for column + column_span < column_count {
					if cells_free(column_count, row_count, row, column, row_span, column_span) {
						break
					}

					column += 1
				}

			case pass == 2 && !row_set && column_set:
				if column < cursor_column do cursor_row += 1

				cursor_column = column
				for {
					free := cells_free(
						column_count,
						row_count,
						cursor_row,
						column,
						row_span,
						column_span,
					)
					if free do break

					cursor_row += 1
				}

				row = cursor_row

			case pass == 2 && !row_set:
				for {
					for cursor_column + column_span <= column_count {
						free := cells_free(
							column_count,
							row_count,
							cursor_row,
							cursor_column,
							row_span,
							column_span,
						)
						if free do break

						cursor_column += 1
					}

					if cursor_column + column_span <= column_count {
						break
					}

					cursor_row += 1
					cursor_column = 0
				}

				row = cursor_row
				column = cursor_column

			case:
				continue
			}

			claim_cells(child_grid, column_count, &row_count, row, column, row_span, column_span)
		}
	}

	grid_info.grid_columns = u16(column_count)
	grid_info.grid_rows = u16(max(row_count, explicit_rows))
	if !flow_column do return

	grid_info.grid_columns, grid_info.grid_rows = grid_info.grid_rows, grid_info.grid_columns
	grid_info.grid_columns = max(grid_info.grid_columns, 1)
	for child_idx := grid_idx + 1; child_idx < end; child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if in_flow(grid_node, child) do grid_of(frame, child).cell = grid_of(frame, child).cell.yxwz
	}
}

// Places the items for a content width, with auto-fit dropping the repetitions no item is in.
// Returns the repetitions of the auto-repeat track.
grid_arrange :: proc(frame: ^Frame, grid_idx: int, available: f32, definite: bool) -> int {
	grid_node := &frame.nodes[grid_idx]
	grid_info := grid_of(frame, grid_node)
	repetitions := grid_reps(frame, grid_node, available, definite)
	grid_place_items(frame, grid_idx, repetitions)

	fit_idx := -1
	for column_track, column in frame.tracks[grid_info.columns.first:][:grid_info.columns.count] {
		if column_track.repeat == .Fit do fit_idx = column
	}

	if fit_idx < 0 || repetitions <= 1 {
		return repetitions
	}

	used := 0
	for child_idx := grid_idx + 1;
	    child_idx < int(grid_node.end);
	    child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if !in_flow(grid_node, child) do continue

		child_cell := grid_of(frame, child).cell
		child_end := int(child_cell[0]) + int(child_cell[2])
		used = max(used, min(child_end - fit_idx, repetitions))
	}

	if used < repetitions {
		repetitions = max(used, 1)
		grid_place_items(frame, grid_idx, repetitions)
	}

	return repetitions
}

// What an item asks of its tracks on an axis: its min-content and max-content contributions and
// its minimum contribution (CSS min-width: auto of a grid item), margins included.
@(private = "file")
contributions :: proc(
	item: ^Node,
	horizontal: bool,
) -> (
	min_content_size, max_content_size, minimum: f32,
) {
	if !horizontal {
		height := preferred_h(item)
		row_minimum := height
		switch {
		case item.h_mode == .Fixed:
			row_minimum = set_h(item)
		case item.min_h_set:
			row_minimum = item.min_h
		case item.scroller || (item.kind == .Text && item.max_lines > 0):
			row_minimum = 0
		}

		margins := margin_y(item)
		return height + margins, height + margins, clamp_h(item, row_minimum) + margins
	}

	margins := margin_x(item)
	minimum = item.min_content
	switch {
	case item.w_mode == .Fixed:
		minimum = item.w
	case item.min_w_set:
		minimum = item.min_w
	case item.scroller || (item.kind == .Text && item.max_lines > 0):
		minimum = 0
	}

	return min_contribution(item) + margins,
		preferred_w(item) + margins,
		clamp_w(item, minimum) + margins
}

// grow_bases shares `extra` between the base sizes of the spanned tracks sized by content, like
// CSS's "distribute extra space": equally, each up to its growth limit, then what is left to those
// whose max is sized by content too (or all of them when none is).
@(private = "file")
grow_bases :: proc(spanned: []Sizing, extra: f32) {
	intrinsic :: #force_inline proc(unit: Track_Unit) -> bool {
		return(
			unit == .Auto ||
			unit == .Min_Content ||
			unit == .Max_Content ||
			unit == .Fit_Content \
		)
	}
	room :: #force_inline proc(track: Sizing) -> f32 {
		if track.limit < 0 do return max(f32)
		return max(track.limit - track.base, 0)
	}

	extra := extra
	for _ in 0 ..< len(spanned) {
		open := 0
		step := max(f32)
		for track in spanned {
			if !intrinsic(track.min.unit) || room(track) <= 0 do continue
			open += 1
			step = min(step, room(track))
		}
		if open == 0 || extra <= 0.001 do break

		step = min(step, extra / f32(open))
		for &track in spanned {
			if intrinsic(track.min.unit) && room(track) > 0 {
				track.base += step
				extra -= step
			}
		}
	}
	if extra <= 0.001 do return

	targets := 0
	for track in spanned {
		if intrinsic(track.min.unit) && intrinsic(track.max.unit) do targets += 1
	}
	for &track in spanned {
		if !intrinsic(track.min.unit) do continue
		if targets == 0 {
			track.base += extra / f32(len(spanned))
		} else if intrinsic(track.max.unit) {
			track.base += extra / f32(targets)
		}
	}
}

// Sizes `count` tracks of grid `grid_idx` on one axis into out. `available` is the content box
// size when definite; otherwise the tracks size to their content, as under CSS's max-content
// constraint, or min-content when min_content is set.
grid_size_tracks :: proc(
	frame: ^Frame,
	grid_idx: int,
	horizontal: bool,
	repetitions: int,
	available: f32,
	definite, min_content: bool,
	out: []f32,
) {
	MIN_FREE_SPACE :: 0.001

	grid_node := &frame.nodes[grid_idx]
	count := len(out)
	gap := grid_node.gap
	if !horizontal {
		gap = grid_of(frame, grid_node).row_gap
	}
	resize(&sizing, count)

	for &track_sizing, track_idx in sizing {
		track_def: Track
		if horizontal {
			track_def = grid_col_def(frame, grid_node, track_idx, repetitions)
		} else {
			track_def = grid_row_def(frame, grid_node, track_idx)
		}

		min_size := track_def.min
		max_size := track_def.max

		// A lone fr is minmax(auto, fr); a percentage of an unknown size is auto.
		if min_size.unit == .Fr {
			min_size = {}
		}

		if min_size.unit == .Percent {
			if definite {
				min_size = {.Px, max(min_size.value * available + min_size.offset, 0), 0}
			} else {
				min_size = {}
			}
		}

		if max_size.unit == .Percent {
			if definite {
				max_size = {.Px, max(max_size.value * available + max_size.offset, 0), 0}
			} else {
				max_size = {}
			}
		}

		track_sizing = {
			min   = min_size,
			max   = max_size,
			limit = -1,
		}

		if min_size.unit == .Px {
			track_sizing.base = min_size.value
		}

		if max_size.unit == .Px {
			track_sizing.limit = max(max_size.value, track_sizing.base)
		}
	}

	intrinsic :: #force_inline proc(unit: Track_Unit) -> bool {
		return(
			unit == .Auto ||
			unit == .Min_Content ||
			unit == .Max_Content ||
			unit == .Fit_Content \
		)
	}

	// The item's size its auto minimums take: its minimum contribution with a known size,
	// else its content under the constraint.
	auto_min :: #force_inline proc(
		min_content_size, max_content_size, minimum: f32,
		definite, min_content: bool,
	) -> f32 {
		if definite do return minimum

		if min_content do return min_content_size

		return max_content_size
	}

	widest_span := 1
	end := int(grid_node.end)
	for child_idx := grid_idx + 1; child_idx < end; child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if !in_flow(grid_node, child) do continue

		first_track, span := cell_range(grid_of(frame, child).cell, horizontal)
		if span != 1 || first_track >= count {
			widest_span = max(widest_span, span)
			continue
		}

		min_content_size, max_content_size, minimum := contributions(child, horizontal)
		if min_content do max_content_size = min_content_size

		track_sizing := &sizing[first_track]
		#partial switch track_sizing.min.unit {
		case .Auto:
			item_minimum := auto_min(
				min_content_size,
				max_content_size,
				minimum,
				definite,
				min_content,
			)
			track_sizing.base = max(track_sizing.base, item_minimum)
		case .Min_Content:
			track_sizing.base = max(track_sizing.base, min_content_size)
		case .Max_Content:
			track_sizing.base = max(track_sizing.base, max_content_size)
		}

		#partial switch track_sizing.max.unit {
		case .Auto, .Max_Content, .Fit_Content:
			track_sizing.limit = max(track_sizing.limit, max_content_size)
		case .Min_Content:
			track_sizing.limit = max(track_sizing.limit, min_content_size)
		}
	}

	// Items spanning several tracks, fewest first: what their tracks lack is shared equally
	// between the ones sized by content, or by fr weight when they cross fr tracks.
	for span in 2 ..= widest_span {
		for child_idx := grid_idx + 1;
		    child_idx < end;
		    child_idx = int(frame.nodes[child_idx].end) {
			child := &frame.nodes[child_idx]
			first_track, child_span := cell_range(grid_of(frame, child).cell, horizontal)
			if !in_flow(grid_node, child) || child_span != span || first_track + span > count {
				continue
			}

			min_content_size, max_content_size, minimum := contributions(child, horizontal)
			if min_content do max_content_size = min_content_size

			wanted := auto_min(min_content_size, max_content_size, minimum, definite, min_content)
			gaps := f32(span - 1) * gap
			spanned := sizing[first_track:][:span]

			bases, limits, flex: f32
			intrinsic_mins := 0
			intrinsic_maxes := 0
			for track_sizing in spanned {
				bases += track_sizing.base
				if track_sizing.max.unit == .Fr {
					flex += track_sizing.max.value
				}

				if intrinsic(track_sizing.min.unit) {
					intrinsic_mins += 1
				}

				if intrinsic(track_sizing.max.unit) {
					intrinsic_maxes += 1
				}
			}

			base_missing := wanted - bases - gaps
			if flex > 0 {
				if base_missing > 0 {
					for &track_sizing in spanned {
						if track_sizing.max.unit == .Fr {
							track_sizing.base += base_missing * track_sizing.max.value / flex
						}
					}
				}

				continue
			}

			// Limits grow from where they were before the bases grew, at least the old base;
			// an unset one from the new base.
			old_limits := make([]f32, span, context.temp_allocator)
			for track_sizing, i in spanned {
				old_limits[i] = track_sizing.limit
				if old_limits[i] >= 0 do old_limits[i] = max(old_limits[i], track_sizing.base)
			}

			if base_missing > 0 && intrinsic_mins > 0 {
				grow_bases(spanned, base_missing)
			}

			// An unset limit counts as the base, which the item may have just grown.
			limits = 0
			for track_sizing, i in spanned {
				limits += old_limits[i] if old_limits[i] >= 0 else track_sizing.base
			}

			limit_missing := max_content_size - limits - gaps
			if limit_missing > 0 && intrinsic_maxes > 0 {
				for &track_sizing, i in spanned {
					if !intrinsic(track_sizing.max.unit) {
						continue
					}

					track_limit := old_limits[i]
					if track_limit < 0 do track_limit = track_sizing.base
					track_sizing.limit = track_limit + limit_missing / f32(intrinsic_maxes)
				}
			}
		}
	}

	flexible := false
	for &track_sizing in sizing {
		if track_sizing.max.unit == .Fit_Content {
			track_sizing.limit = min(track_sizing.limit, track_sizing.max.value)
		}
		track_sizing.limit = max(track_sizing.limit, track_sizing.base)
		flexible ||= track_sizing.max.unit == .Fr
	}

	total_gaps := f32(max(count - 1, 0)) * gap
	used_space :: proc(gaps: f32) -> f32 {
		total := gaps
		for track_sizing in sizing {
			total += track_sizing.base
		}

		return total
	}

	// Free space grows the tracks that are not fr up to their limit: all of it under a
	// max-content constraint, none under min-content.
	switch {
	case definite:
		free_space := available - used_space(total_gaps)
		for _ in 0 ..< count {
			open_count := 0
			for track_sizing in sizing {
				if track_sizing.max.unit != .Fr && track_sizing.limit > track_sizing.base {
					open_count += 1
				}
			}

			if free_space <= MIN_FREE_SPACE || open_count == 0 {
				break
			}

			share := free_space / f32(open_count)
			for &track_sizing in sizing {
				if track_sizing.max.unit != .Fr && track_sizing.limit > track_sizing.base {
					grow := min(share, track_sizing.limit - track_sizing.base)
					track_sizing.base += grow
					free_space -= grow
				}
			}
		}

	case !min_content:
		for &track_sizing in sizing {
			if track_sizing.max.unit != .Fr {
				track_sizing.base = track_sizing.limit
			}
		}
	}

	if flexible && definite {
		// CSS "find the size of an fr": tracks whose share would be below their base keep it.
		for &track_sizing in sizing {
			track_sizing.frozen = track_sizing.max.unit != .Fr
		}

		fr_size: f32
		for _ in 0 ..= count {
			space := available - total_gaps
			factors: f32
			for track_sizing in sizing {
				if track_sizing.frozen {
					space -= track_sizing.base
				} else {
					factors += track_sizing.max.value
				}
			}

			fr_size = space / max(factors, 1)
			froze_any := false

			for &track_sizing in sizing {
				if !track_sizing.frozen && fr_size * track_sizing.max.value < track_sizing.base {
					track_sizing.frozen = true
					froze_any = true
				}
			}

			if !froze_any do break
		}

		for &track_sizing in sizing {
			if !track_sizing.frozen {
				track_sizing.base = max(track_sizing.base, fr_size * track_sizing.max.value)
			}
		}
	} else if flexible && !min_content {
		// Under max-content an fr is as big as the largest share its tracks' items need.
		fr_size: f32
		for track_sizing in sizing {
			if track_sizing.max.unit != .Fr {
				continue
			}

			share := track_sizing.base
			if track_sizing.max.value > 1 {
				share = track_sizing.base / track_sizing.max.value
			}

			fr_size = max(fr_size, share)
		}

		for child_idx := grid_idx + 1;
		    child_idx < end;
		    child_idx = int(frame.nodes[child_idx].end) {
			child := &frame.nodes[child_idx]
			first_track, span := cell_range(grid_of(frame, child).cell, horizontal)
			if !in_flow(grid_node, child) || first_track + span > count {
				continue
			}

			_, max_content_size, _ := contributions(child, horizontal)

			space := max_content_size - f32(span - 1) * gap
			factors: f32
			for track_sizing in sizing[first_track:][:span] {
				if track_sizing.max.unit == .Fr {
					factors += track_sizing.max.value
				} else {
					space -= track_sizing.base
				}
			}

			if factors > 0 {
				fr_size = max(fr_size, space / max(factors, 1))
			}
		}

		for &track_sizing in sizing {
			if track_sizing.max.unit == .Fr {
				track_sizing.base = max(track_sizing.base, fr_size * track_sizing.max.value)
			}
		}
	}

	// justify-content and align-content normal stretch the auto tracks over what is left.
	stretch := !grid_node.align_content_set
	if horizontal {
		stretch = grid_node.justify == .Start
	}

	if definite && stretch {
		free_space := available - used_space(total_gaps)
		auto_count := 0
		for track_sizing in sizing {
			if track_sizing.max.unit == .Auto {
				auto_count += 1
			}
		}

		if free_space > 0 && auto_count > 0 {
			for &track_sizing in sizing {
				if track_sizing.max.unit == .Auto {
					track_sizing.base += layout_px(free_space / f32(auto_count))
				}
			}
		}
	}

	for track_sizing, i in sizing {
		out[i] = track_sizing.base
	}
}

grid_total :: proc(sizes: []f32, gap: f32) -> f32 {
	total := f32(max(len(sizes) - 1, 0)) * gap
	for size in sizes {
		total += size
	}

	return total
}

// measure_w of a grid: its max-content and min-content widths, padding excluded.
grid_measure_w :: proc(frame: ^Frame, grid_idx: int) -> (max_content, min_content: f32) {
	grid_node := &frame.nodes[grid_idx]
	padding_x := grid_node.padding[1] + grid_node.padding[3]
	width_known := grid_node.w_mode == .Fixed || grid_node.max_w < max(f32)

	width_limit := grid_node.max_w
	if grid_node.w_mode == .Fixed do width_limit = grid_node.w
	available := max(width_limit - padding_x, 0)

	repetitions := grid_arrange(frame, grid_idx, available, width_known)
	grid_ratio_widths(frame, grid_idx)
	grid_node = &frame.nodes[grid_idx]
	column_count := int(grid_of(frame, grid_node).grid_columns)
	resize(&widths, column_count)

	grid_size_tracks(frame, grid_idx, true, repetitions, 0, false, false, widths[:])
	max_content = grid_total(widths[:], grid_node.gap)
	grid_size_tracks(frame, grid_idx, true, repetitions, 0, false, true, widths[:])
	min_content = grid_total(widths[:], grid_node.gap)

	return max_content, min_content
}

// resolve_w of a grid `w` wide: sizes its columns, keeps room for its rows in frame.grid, and
// resolves each item to the width of its cells.
grid_resolve_w :: proc(frame: ^Frame, grid_idx: int, w: f32) {
	grid_node := &frame.nodes[grid_idx]
	grid_info := grid_of(frame, grid_node)
	inner_w := max(w - grid_node.padding[1] - grid_node.padding[3], 0)
	repetitions := grid_arrange(frame, grid_idx, inner_w, true)
	grid_ratio_widths(frame, grid_idx)

	grid_node = &frame.nodes[grid_idx]
	column_count := int(grid_info.grid_columns)
	row_count := int(grid_info.grid_rows)
	grid_info.grid_first = u32(len(frame.grid))
	resize(&frame.grid, len(frame.grid) + 2 * (column_count + row_count))

	column_sizes := frame.grid[grid_info.grid_first:][:column_count]
	grid_size_tracks(frame, grid_idx, true, repetitions, inner_w, true, false, column_sizes)
	grid_offsets(frame, grid_idx, true, inner_w)

	end := int(grid_node.end)
	for child_idx := grid_idx + 1; child_idx < end; child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if !in_flow(grid_node, child) {
			resolve_w(frame, child_idx, absolute_w(frame, grid_node, child, w))
			grid_node = &frame.nodes[grid_idx]
			continue
		}

		_, area_w := grid_area(frame, grid_node, true, child)
		percents_resolve_w(frame, child_idx, area_w)
		if child.percent_w > 0 {
			child.w = percent_size(frame, child, true, area_w)
			child.w_mode = .Fixed
		}
		if child.percent_max_w > 0 {
			child.max_w = max(child.percent_max_w * area_w + child.offset_max_w, 0)
		}
		if child.percent_min_w > 0 {
			child.min_w = max(child.percent_min_w * area_w + child.offset_min_w, 0)
			child.min_w_set = true
		}

		child_w: f32
		switch {
		case child.w_mode == .Fill:
			child_w = area_w
		case child.w_mode == .Fixed:
			child_w = child.w
		case grid_justify(grid_node, child) == .Stretch && auto_margins_x(child) == 0:
			child_w = max(area_w - margin_x(child), 0)
			child_w = ratio_stretched_w(frame, grid_node, child_idx, child_w)
		case grid_pending_ratio(frame, grid_node, child_idx):
			child_w = max(area_w - margin_x(child), 0)
		case child.natural.x > 0:
			child_w = child.content_w
		case:
			child_w = min(child.content_w, max(child.min_content, area_w - margin_x(child)))
		}

		resolve_w(frame, child_idx, child_w)
		grid_node = &frame.nodes[grid_idx]
	}
}

// grid_pending_ratio is whether an item takes its width from a percentage height that waits for its
// rows: until then it stretches as one without a height does.
@(private = "file")
grid_pending_ratio :: proc(frame: ^Frame, grid_node: ^Node, child_idx: int) -> bool {
	child := &frame.nodes[child_idx]
	stretched := grid_node.justify_items == .Stretch && child.justify_self == .Start
	if child.aspect <= 0 || child.natural.x > 0 || child.percent_h == 0 || !stretched {
		return false
	}

	_, known := known_h(frame, child_idx)
	return !known
}

// The content height of a grid, padding excluded, from its items' heights.
grid_content_h :: proc(frame: ^Frame, grid_idx: int) -> f32 {
	grid_node := &frame.nodes[grid_idx]
	grid_info := grid_of(frame, grid_node)
	row_count := int(grid_info.grid_rows)
	rows_start := int(grid_info.grid_first) + int(grid_info.grid_columns)
	row_sizes := frame.grid[rows_start:][:row_count]
	grid_size_tracks(frame, grid_idx, false, 0, 0, false, false, row_sizes)

	return grid_total(row_sizes, grid_info.row_gap)
}

// place of a grid's items, inside its content box at (content_x, content_y).
grid_place :: proc(frame: ^Frame, grid_idx: int, content_x, content_y, inner_w, inner_h: f32) {
	grid_node := &frame.nodes[grid_idx]
	grid_info := grid_of(frame, grid_node)
	row_count := int(grid_info.grid_rows)
	rows_start := int(grid_info.grid_first) + int(grid_info.grid_columns)
	row_sizes := frame.grid[rows_start:][:row_count]
	grid_size_tracks(frame, grid_idx, false, 0, inner_h, true, false, row_sizes)
	grid_offsets(frame, grid_idx, false, inner_h)

	end := int(grid_node.end)
	for child_idx := grid_idx + 1; child_idx < end; child_idx = int(frame.nodes[child_idx].end) {
		child := &frame.nodes[child_idx]
		if !in_flow(grid_node, child) do continue

		area_x, area_w := grid_area(frame, grid_node, true, child)
		area_y, area_h := grid_area(frame, grid_node, false, child)

		percents_resolve_h(frame, child_idx, area_h, true)
		if child.percent_h > 0 {
			child.h = percent_size(frame, child, false, area_h)
			child.h_mode = .Fixed
		}

		align := self_align(grid_node, child)
		child_h := cross_h(child, align, area_h)

		// A width that follows from the height by a ratio waited for the rows.
		is_image := child.natural.x > 0
		sizes_w := child.percent_h > 0 || (is_image && child.percents != 0)
		if sizes_w && child.w_mode == .Hug && ratio_of(child) > 0 {
			ratio_size := ratio_w(child, child_h)
			if !is_image && !child.min_w_set && !child.scroller {
				ratio_size = max(ratio_size, child.min_content)
			}
			child_w := clamp_w(child, ratio_size)
			if abs(child_w - child.box.w) > 0.01 {
				resolve_w(frame, child_idx, child_w)
				measure_h(frame, child_idx)
				grid_node = &frame.nodes[grid_idx]
				child = &frame.nodes[child_idx]
			}
		}
		justify := grid_justify(grid_node, child)
		child_x := content_x + area_x + align_in(child, true, justify, area_w, child.box.w)
		child_y := content_y + area_y + align_in(child, false, align, area_h, child_h)

		place(frame, child_idx, child_x, child_y, child_h)
		grid_node = &frame.nodes[grid_idx]
	}

	grid_align_baselines(frame, grid_idx, row_count)
}

// CSS baseline alignment in a grid: the baseline-aligned items of a row, placed at its start,
// move down so their first baselines line up with the one furthest below its top.
@(private = "file")
grid_align_baselines :: proc(frame: ^Frame, grid_idx, row_count: int) {
	grid_node := &frame.nodes[grid_idx]
	end := int(grid_node.end)
	aligned :: proc(frame: ^Frame, grid_node, child: ^Node, row: int) -> bool {
		first, span := cell_range(grid_of(frame, child).cell, false)
		return(
			in_flow(grid_node, child) &&
			self_align(grid_node, child) == .Baseline &&
			first == row &&
			span == 1 \
		)
	}

	for row in 0 ..< row_count {
		baseline: f32
		found := false
		for child_idx := grid_idx + 1;
		    child_idx < end;
		    child_idx = int(frame.nodes[child_idx].end) {
			child := &frame.nodes[child_idx]
			if aligned(frame, grid_node, child, row) {
				baseline = max(baseline, child.margin[0] + placed_ascent(frame, child_idx))
				found = true
			}
		}
		if !found do continue

		for child_idx := grid_idx + 1;
		    child_idx < end;
		    child_idx = int(frame.nodes[child_idx].end) {
			child := &frame.nodes[child_idx]
			if !aligned(frame, grid_node, child, row) do continue

			shift := baseline - child.margin[0] - placed_ascent(frame, child_idx)
			for i in child_idx ..< int(child.end) {
				frame.nodes[i].box.y += shift
			}
		}
	}
}

grid_justify :: #force_inline proc(parent, child: ^Node) -> Align {
	if child.justify_self == .Auto do return parent.justify_items

	return Align(u8(child.justify_self) - 1)
}

// Track offsets from the content box's start, after justify-content or align-content.
@(private = "file")
grid_offsets :: proc(frame: ^Frame, grid_idx: int, horizontal: bool, available: f32) {
	grid_node := &frame.nodes[grid_idx]
	grid_info := grid_of(frame, grid_node)
	column_count := int(grid_info.grid_columns)
	row_count := int(grid_info.grid_rows)
	base := int(grid_info.grid_first)

	sizes, offsets: []f32
	gap: f32
	if horizontal {
		sizes = frame.grid[base:][:column_count]
		offsets = frame.grid[base + column_count + row_count:][:column_count]
		gap = grid_node.gap
	} else {
		sizes = frame.grid[base + column_count:][:row_count]
		offsets = frame.grid[base + 2 * column_count + row_count:][:row_count]
		gap = grid_info.row_gap
	}

	content_align := grid_node.align_content
	safe := grid_node.safe_lines
	if horizontal {
		content_align = grid_node.justify
		safe = grid_node.safe_main
	}

	free_space := available - grid_total(sizes, gap)
	start, spacing := main_start(content_align, safe, free_space, len(sizes), gap)

	offset := start
	for size, i in sizes {
		offsets[i] = offset
		offset += size + spacing
	}
}

// Where an item's cells start on an axis, from the content box, and how long they are.
@(private = "file")
grid_area :: proc(
	frame: ^Frame,
	grid_node: ^Node,
	horizontal: bool,
	child: ^Node,
) -> (
	start, size: f32,
) {
	grid_info := grid_of(frame, grid_node)
	column_count := int(grid_info.grid_columns)
	row_count := int(grid_info.grid_rows)
	base := int(grid_info.grid_first)

	count: int
	sizes, offsets: []f32
	if horizontal {
		count = column_count
		sizes = frame.grid[base:][:column_count]
		offsets = frame.grid[base + column_count + row_count:][:column_count]
	} else {
		count = row_count
		sizes = frame.grid[base + column_count:][:row_count]
		offsets = frame.grid[base + 2 * column_count + row_count:][:row_count]
	}

	first_track, span := cell_range(grid_of(frame, child).cell, horizontal)
	last_track := min(first_track + span, count) - 1
	if first_track >= count || last_track < first_track {
		return 0, 0
	}

	return offsets[first_track], offsets[last_track] + sizes[last_track] - offsets[first_track]
}
