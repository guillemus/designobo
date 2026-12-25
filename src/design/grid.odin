#+feature dynamic-literals
package design

import "core:fmt"
import "core:strings"

// CSS grid: a box with .Grid layout sizes its columns and rows from grid.columns and grid.rows
// and places its children in their cells, as browsers do (render/grid.odin). The CSS is kept as
// written: repeat(N, …) is expanded here, repeat(auto-fill, …) is kept for the renderer, which
// knows the width.

MAX_TRACKS :: 100
MAX_FR :: 1000

// GRID_PROPS are the grid properties compute_style reads; the other grid-* are not supported.
GRID_PROPS := map[string]bool {
	"grid-template-columns" = true,
	"grid-template-rows"    = true,
	"grid-auto-rows"        = true,
	"grid-auto-columns"     = true,
	"grid-auto-flow"        = true,
	"grid-template-areas"   = true,
	"grid-column-start"     = true,
	"grid-column-end"       = true,
	"grid-row-start"        = true,
	"grid-row-end"          = true,
}

style_is_grid :: proc(style: ^Style) -> bool {
	return style.display == "grid" || style.display == "inline-grid"
}

// track_list reads grid-template-columns or grid-template-rows.
track_list :: proc(computer: ^Computer, decl: Decl) -> ([dynamic]Track, bool) {
	switch keyword(decl) {
	case "none":
		return nil, true
	case "masonry":
		warn(
			computer.scope,
			decl.prop,
			decl.value,
			"masonry is not supported",
			"write the tracks, such as repeat(3, 1fr)",
		)
		return nil, false
	}

	tracks: [dynamic]Track
	named := false
	auto_repeat := false
	tokens := split_top(decl.value, ' ')

	for i := 0; i < len(tokens); i += 1 {
		token := tokens[i]
		if strings.has_prefix(token, "[") {
			named = true
			for !strings.has_suffix(tokens[i], "]") && i + 1 < len(tokens) {
				i += 1
			}
			continue
		}

		name, args, is_function := css_function(token)
		if !is_function || name != "repeat" {
			track, ok := computer_track(computer, decl, token)
			if !ok do return nil, false

			append(&tracks, track)
			continue
		}

		count, inner, _ := cut_top(args, ',')
		repeated: [dynamic]Track
		for part in split_top(inner, ' ') {
			if strings.has_prefix(part, "[") || strings.has_suffix(part, "]") {
				named = true
				continue
			}

			track, ok := computer_track(computer, decl, part)
			if !ok do return nil, false

			append(&repeated, track)
		}

		if len(repeated) == 0 {
			warn_unsupported(computer, decl, "write repeat(3, 1fr)")
			return nil, false
		}

		count = trim_lower(count)
		if count == "auto-fill" || count == "auto-fit" {
			if auto_repeat {
				warn_unsupported(computer, decl, "only one repeat() can be auto-fill or auto-fit")
				return nil, false
			}

			repeat := Auto_Repeat.Fill
			if count == "auto-fit" do repeat = .Fit
			for &track in repeated {
				if !definite_track(track) {
					warn_unsupported(
						computer,
						decl,
						"the repeated tracks need a size in px, such as minmax(200px, 1fr)",
					)
					return nil, false
				}

				track.repeat = repeat
			}

			auto_repeat = true
			append(&tracks, ..repeated[:])
			continue
		}

		repeat_count, ok := css_int(count)
		if !ok || repeat_count < 1 {
			warn_unsupported(computer, decl, "write repeat(3, 1fr)")
			return nil, false
		}

		if len(tracks) + repeat_count * len(repeated) > MAX_TRACKS {
			warn(
				computer.scope,
				decl.prop,
				decl.value,
				fmt.aprintf("grids go up to %d tracks, ignored", MAX_TRACKS),
				"",
			)
			return nil, false
		}

		for _ in 0 ..< repeat_count {
			append(&tracks, ..repeated[:])
		}
	}

	if named {
		warn(
			computer.scope,
			decl.prop,
			decl.value,
			"line names are ignored",
			"place items with line numbers, such as grid-column: 1 / 3",
		)
	}

	if len(tracks) > MAX_TRACKS {
		warn(
			computer.scope,
			decl.prop,
			decl.value,
			fmt.aprintf("grids go up to %d tracks, ignored", MAX_TRACKS),
			"",
		)
		return nil, false
	}

	return tracks, true
}

// definite_track is a track auto-fill can count: one with a size in px or %.
definite_track :: proc(track: Track) -> bool {
	is_fixed :: proc(size: Track_Size) -> bool {
		return size.unit == .Px || size.unit == .Percent
	}

	return is_fixed(track.min) || is_fixed(track.max)
}

computer_track :: proc(computer: ^Computer, decl: Decl, token: string) -> (Track, bool) {
	name, args, is_function := css_function(token)
	switch {
	case is_function && name == "minmax":
		min_text, max_text, has_comma := cut_top(args, ',')
		min_size, min_ok := track_size(computer, min_text)
		max_size, max_ok := track_size(computer, max_text)

		invalid := !has_comma || !min_ok || !max_ok || min_size.unit == .Fr
		if invalid {
			warn_unsupported(computer, decl, "write minmax(200px, 1fr)")
			return {}, false
		}

		return Track{min = min_size, max = max_size}, true

	case is_function && name == "fit-content":
		limit, ok := track_size(computer, args)
		if !ok || (limit.unit != .Px && limit.unit != .Percent) {
			warn_unsupported(computer, decl, "write fit-content(200px)")
			return {}, false
		}

		if limit.unit == .Percent {
			warn(
				computer.scope,
				decl.prop,
				decl.value,
				"fit-content() with a percentage is sized as auto",
				"use a px size",
			)
			return {}, true
		}

		return Track{max = {unit = .Fit_Content, value = limit.value}}, true
	}

	size, ok := track_size(computer, token)
	if !ok {
		warn_unsupported(computer, decl, "use px, %, fr, auto, minmax() or repeat()")
		return {}, false
	}

	return Track{min = size, max = size}, true
}

track_size :: proc(computer: ^Computer, token: string) -> (Track_Size, bool) {
	size_text := trim_lower(token)
	switch size_text {
	case "auto":
		return Track_Size{unit = .Auto}, true
	case "min-content":
		return Track_Size{unit = .Min_Content}, true
	case "max-content":
		return Track_Size{unit = .Max_Content}, true
	}

	function_name, function_args, is_function := css_function(size_text)
	if is_function && (function_name == "min" || function_name == "max") {
		return track_limit(computer, function_name, function_args)
	}

	if is_function && function_name == "calc" {
		result, ok := eval_math(size_text, computer.font.viewport)
		if !ok || (!result.px && result.value != 0) do return {}, false
		if result.percent == 0 do return Track_Size{.Px, round2(result.value), 0}, result.value >= 0

		return Track_Size{.Percent, round4(result.percent), round2(result.value)}, true
	}

	if number, ok := cut_suffix(size_text, "fr"); ok {
		fraction, number_ok := css_number(number)
		fraction_ok := number_ok && fraction >= 0 && fraction <= MAX_FR
		return Track_Size{unit = .Fr, value = round4(fraction)}, fraction_ok
	}

	if percent, ok := is_percent(size_text); ok {
		return Track_Size{unit = .Percent, value = round4(percent)}, percent >= 0
	}

	value, ok := lengths_px(computer.font, size_text)
	return Track_Size{unit = .Px, value = value}, ok && value >= 0
}

// track_limit is a min() or max() in a track size that still holds a percentage, as agents write
// minmax(min(240px, 100%), 1fr) so a column never overflows a narrow grid. The percentage only
// binds in a grid narrower than the px, so min() keeps the px; max() with one is not supported.
track_limit :: proc(computer: ^Computer, name, args: string) -> (Track_Size, bool) {
	values: [dynamic]f64
	percent := false

	for part in split_top(args, ',') {
		_, is_pct := is_percent(strings.trim_space(part))
		if is_pct {
			percent = true
			continue
		}

		length, ok := lengths_px(computer.font, part)
		if !ok do return {}, false

		append(&values, length)
	}

	if len(values) == 0 || (name == "max" && percent) {
		return {}, false
	}

	value: f64
	if name == "max" {
		value = max_of(values[:])
	} else {
		value = min_of(values[:])
	}

	return Track_Size{unit = .Px, value = value}, value >= 0
}

// grid_areas reads grid-template-areas, one quoted string of names per row, into the lines of
// each name. "." is an empty cell.
grid_areas :: proc(value: string) -> (map[string][4]int, bool) {
	areas := make(map[string][4]int)
	rest := strings.trim_space(value)
	row := 0
	columns := -1

	for rest != "" {
		quote := rest[0]
		if quote != '"' && quote != '\'' do return nil, false

		end := strings.index_byte(rest[1:], quote)
		if end < 0 do return nil, false

		names := strings.fields(rest[1:][:end])
		rest = strings.trim_space(rest[end + 2:])
		if columns >= 0 && len(names) != columns do return nil, false
		columns = len(names)

		for name, column in names {
			if strings.trim(name, ".") == "" do continue

			area, seen := areas[name]
			if !seen {
				areas[name] = {row + 1, column + 1, row + 2, column + 2}
				continue
			}

			area[2] = max(area[2], row + 2)
			area[3] = max(area[3], column + 2)
			areas[name] = area
		}

		row += 1
		if row > MAX_TRACKS do return nil, false
	}

	return areas, row > 0
}

// expand_grid turns grid-template, or grid, into its longhands: rows / columns, the rows of named
// areas, or auto-flow in place of one of them.
expand_grid :: proc(prop, value: string) -> ([dynamic]Decl, bool) {
	rows := "none"
	columns := "none"
	areas := "none"
	auto_rows := "auto"
	auto_columns := "auto"
	flow := "row"

	// auto_flow reads the auto-flow side: whether it is one, and the sizes after it.
	auto_flow :: proc(side: string) -> (is_flow, dense: bool, sizes: string) {
		rest: [dynamic]string
		for word in split_top(side, ' ') {
			switch lower(word) {
			case "auto-flow":
				is_flow = true
			case "dense":
				dense = true
			case:
				append(&rest, word)
			}
		}

		return is_flow, dense, strings.join(rest[:], " ")
	}

	before, after, has_columns := cut_top(value, '/')
	before = strings.trim_space(before)
	after = strings.trim_space(after)
	row_flow, row_dense, row_sizes := auto_flow(before)
	column_flow, column_dense, column_sizes := auto_flow(after)

	switch {
	case lower(value) == "none":
	case row_flow && prop == "grid":
		if !has_columns || column_flow do return nil, false

		if row_dense do flow = "row dense"
		if row_sizes != "" do auto_rows = row_sizes
		columns = after
	case column_flow && prop == "grid":
		flow = "column dense" if column_dense else "column"
		if column_sizes != "" do auto_columns = column_sizes
		rows = before
	case row_flow || column_flow:
		return nil, false
	case strings.contains_any(before, "\"'"):
		names, sizes: [dynamic]string
		for word in split_top(before, ' ') {
			switch {
			case word[0] == '"' || word[0] == '\'':
				append(&names, word)
				append(&sizes, "auto")
			case strings.has_prefix(word, "["):
			case len(sizes) > 0:
				sizes[len(sizes) - 1] = word
			case:
				return nil, false
			}
		}
		areas = strings.join(names[:], " ")
		rows = strings.join(sizes[:], " ")
		if has_columns do columns = after
	case has_columns:
		rows = before
		columns = after
	case:
		return nil, false
	}

	out: [dynamic]Decl
	append(&out, Decl{"grid-template-rows", rows}, Decl{"grid-template-columns", columns})
	append(&out, Decl{"grid-template-areas", areas})
	if prop == "grid" {
		append(&out, Decl{"grid-auto-rows", auto_rows}, Decl{"grid-auto-columns", auto_columns})
		append(&out, Decl{"grid-auto-flow", flow})
	}

	return out, true
}

// grid_line reads grid-column-start and its kin into place: a line number, or span N.
grid_line :: proc(computer: ^Computer, decl: Decl, place: ^Grid_Place) -> bool {
	line_text := keyword(decl)
	start := strings.has_suffix(decl.prop, "-start")

	if line_text == "auto" {
		if start {
			place.start = 0
		} else {
			place.end = 0
		}

		return true
	}

	words := strings.fields(line_text)[:]
	span := len(words) == 2 && words[0] == "span"
	if span do words = words[1:]
	if len(words) == 0 do return false

	if area, named := computer.parent.areas[words[0]]; named && !span && len(words) == 1 {
		column := strings.has_prefix(decl.prop, "grid-column")
		line_number := area[(1 if column else 0) + (0 if start else 2)]
		if start {
			place.start = line_number
		} else {
			place.end = line_number
		}

		return true
	}

	line_number, ok := css_int(words[0])
	out_of_range := line_number > MAX_TRACKS || line_number < -MAX_TRACKS
	bad_number := line_number == 0 || (span && line_number < 1) || out_of_range
	invalid := len(words) != 1 || !ok || bad_number
	if invalid {
		if !ok && len(words) == 1 {
			warn(
				computer.scope,
				decl.prop,
				decl.value,
				"named lines and areas are not supported",
				"use line numbers, such as 1 / 3, or span 2",
			)
			return false
		}

		warn_unsupported(computer, decl, "use a line number such as 2 or -1, or span 2")
		return false
	}

	switch {
	case span:
		place.span = line_number
	case start:
		place.start = line_number
	case:
		place.end = line_number
	}

	return true
}

// expand_grid_place splits grid-column or grid-row, "start / end", into its longhands.
expand_grid_place :: proc(prop, value: string) -> [dynamic]Decl {
	start, end, found := cut(value, "/")
	start = strings.trim_space(start)

	if !found {
		end = "auto"
		// A lone name stands for both lines; a number or a span only for the start.
		_, is_number := css_int(start)
		if !is_number && !strings.has_prefix(lower(start), "span") {
			end = start
		}
	}

	start_decl := Decl{strings.concatenate({prop, "-start"}), start}
	end_decl := Decl{strings.concatenate({prop, "-end"}), strings.trim_space(end)}

	decls: [dynamic]Decl
	append(&decls, start_decl, end_decl)

	return decls
}

// expand_grid_area splits grid-area, "row-start / column-start / row-end / column-end".
expand_grid_area :: proc(decl: Decl, scope: Scope) -> [dynamic]Decl {
	parts: [dynamic]string
	for part in strings.split(decl.value, "/") {
		append(&parts, strings.trim_space(part))
	}

	if len(parts) == 1 {
		_, is_number := css_int(parts[0])
		names_an_area := !is_number && !strings.has_prefix(lower(parts[0]), "span")
		if names_an_area {
			name := "auto" if strings.equal_fold(parts[0], "auto") else parts[0]
			clear(&parts)
			append(&parts, name, name, name, name)
		}
	}

	if len(parts) > 4 {
		warn(
			scope,
			decl.prop,
			decl.value,
			"invalid value, ignored",
			"write row-start / column-start / row-end / column-end",
		)
		return nil
	}

	for len(parts) < 4 {
		append(&parts, "auto")
	}

	decls: [dynamic]Decl
	append(
		&decls,
		Decl{"grid-row-start", parts[0]},
		Decl{"grid-column-start", parts[1]},
		Decl{"grid-row-end", parts[2]},
		Decl{"grid-column-end", parts[3]},
	)

	return decls
}

// Grid_Cells is what a grid's children know of their cells before layout: the column width when
// every column has the same size, which follows from the grid's width.
Grid_Cells :: struct {
	column_w, gap: f64,
	count:         int,
	justify:       Align,
}

cells_of :: proc(box: ^Box, inner_w: Maybe(f64)) -> Maybe(Grid_Cells) {
	inner_width, known := inner_w.?
	if !known || len(box.grid.columns) == 0 {
		return nil
	}

	column := box.grid.columns[0]
	for other in box.grid.columns[1:] {
		if other != column || column.repeat != .None do return nil
	}

	column_count := len(box.grid.columns)
	switch column.repeat {
	case .Fill:
		size := 1.0

		for bound in ([]Track_Size{column.min, column.max}) {
			#partial switch bound.unit {
			case .Px:
				size = max(size, bound.value)
			case .Percent:
				size = max(size, inner_width * bound.value / 100)
			}
		}

		column_count = 1
		if inner_width >= size {
			column_count += int((inner_width - size) / (size + box.gap))
		}

	case .Fit:
		// Its empty repetitions collapse, which depends on the children.
		return nil
	case .None:
	}

	column_width: f64
	switch {
	// A plain 1fr is at least as wide as its content, so only the layout knows it.
	case column.max.unit == .Fr && column.min.unit == .Px:
		column_width = (inner_width - box.gap * f64(column_count - 1)) / f64(column_count)
		column_width = max(column_width, column.min.value)
	case column.min == column.max && column.max.unit == .Px:
		column_width = column.max.value
	case column.min == column.max && column.max.unit == .Percent:
		column_width = inner_width * column.max.value / 100
	case:
		return nil
	}

	return Grid_Cells{max(column_width, 0), box.gap, column_count, box.grid.justify_items}
}

// cells_width is the width of an item's cells, as the renderer places it (grid.odin line_range).
cells_width :: proc(cells: Grid_Cells, grid_place: Grid_Place) -> f64 {
	line_index :: proc(cells: Grid_Cells, line: int) -> int {
		if line > 0 do return line - 1

		return max(cells.count + 1 + line, 0)
	}

	span := max(grid_place.span, 1)
	if grid_place.start != 0 && grid_place.end != 0 {
		start_index := line_index(cells, grid_place.start)
		end_index := line_index(cells, grid_place.end)
		span = max(end_index - start_index, start_index - end_index, 1)
	}

	span = min(span, cells.count)

	return round2(f64(span) * cells.column_w + f64(span - 1) * cells.gap)
}

// apply_grid fills what a grid box has besides its flex fields.
apply_grid :: proc(style: ^Style, box: ^Box) {
	box.grid = Grid {
		columns       = style.columns,
		rows          = style.rows,
		auto_rows     = style.auto_rows,
		auto_columns  = style.auto_columns,
		sub_columns   = style.sub_columns,
		sub_rows      = style.sub_rows,
		flow_column   = style.flow_column,
		dense         = style.flow_dense,
		justify_items = style.justify_items.? or_else Align.Stretch,
		safe_items    = style.safe_justify_items,
		align_content = style.align_content,
	}

	// Named areas past the columns written add automatic ones.
	area_columns := 0
	for _, area in style.areas do area_columns = max(area_columns, area[3] - 1)
	if len(box.grid.columns) < area_columns && !style.sub_columns {
		columns := make([dynamic]Track)
		append(&columns, ..style.columns[:])
		for i := 0; len(columns) < area_columns; i += 1 {
			track: Track
			if len(style.auto_columns) > 0 do track = style.auto_columns[i % len(style.auto_columns)]
			append(&columns, track)
		}
		box.grid.columns = columns
	}

	row_gap := style.row_gap.? or_else 0
	column_gap := style.column_gap.? or_else 0
	box.gap = column_gap
	if row_gap != column_gap do box.grid.row_gap = row_gap
}

// grid_css is a grid box's declarations besides the flex ones it shares.
grid_css :: proc(box: ^Box) -> [dynamic]Decl {
	decls: [dynamic]Decl
	if box.grid.sub_columns do append(&decls, Decl{"grid-template-columns", "subgrid"})
	if box.grid.sub_rows do append(&decls, Decl{"grid-template-rows", "subgrid"})
	if len(box.grid.columns) > 0 {
		append(&decls, Decl{"grid-template-columns", tracks_css(box.grid.columns[:])})
	}
	if len(box.grid.rows) > 0 {
		append(&decls, Decl{"grid-template-rows", tracks_css(box.grid.rows[:])})
	}
	if len(box.grid.auto_rows) > 0 {
		append(&decls, Decl{"grid-auto-rows", auto_tracks_css(box.grid.auto_rows[:])})
	}
	if len(box.grid.auto_columns) > 0 {
		append(&decls, Decl{"grid-auto-columns", auto_tracks_css(box.grid.auto_columns[:])})
	}
	switch {
	case box.grid.flow_column && box.grid.dense:
		append(&decls, Decl{"grid-auto-flow", "column dense"})
	case box.grid.flow_column:
		append(&decls, Decl{"grid-auto-flow", "column"})
	case box.grid.dense:
		append(&decls, Decl{"grid-auto-flow", "row dense"})
	}

	if box.grid.justify_items != .Stretch {
		value := safe_css(box.grid.safe_items, grid_align_css(box.grid.justify_items))
		append(&decls, Decl{"justify-items", value})
	}
	if align, ok := box.grid.align_content.?; ok {
		value := safe_css(box.safe_content, grid_justify_css(align))
		append(&decls, Decl{"align-content", value})
	}

	return decls
}

// tracks_css writes a track list, with runs of one track as repeat().
tracks_css :: proc(tracks: []Track) -> string {
	parts: [dynamic]string

	for i := 0; i < len(tracks); {
		if tracks[i].repeat != .None {
			repeated: [dynamic]string
			count := "auto-fill"
			if tracks[i].repeat == .Fit do count = "auto-fit"
			for ; i < len(tracks) && tracks[i].repeat != .None; i += 1 {
				append(&repeated, track_css(tracks[i]))
			}
			inner := strings.join(repeated[:], " ")
			append(&parts, strings.concatenate({"repeat(", count, ", ", inner, ")"}))
			continue
		}

		run_length := 1
		for i + run_length < len(tracks) && tracks[i + run_length] == tracks[i] {
			run_length += 1
		}

		if run_length > 1 {
			append(&parts, fmt.aprintf("repeat(%d, %s)", run_length, track_css(tracks[i])))
		} else {
			append(&parts, track_css(tracks[i]))
		}

		i += run_length
	}

	return strings.join(parts[:], " ")
}

// auto_tracks_css writes grid-auto-rows or grid-auto-columns, which take no repeat().
auto_tracks_css :: proc(tracks: []Track) -> string {
	parts: [dynamic]string
	for track in tracks do append(&parts, track_css(track))

	return strings.join(parts[:], " ")
}

track_css :: proc(track: Track) -> string {
	size := track_size_css(track.max)
	if track.max.unit == .Fit_Content {
		size = strings.concatenate({"fit-content(", css_px(track.max.value), ")"})
	} else if track.min != track.max {
		size = strings.concatenate({"minmax(", track_size_css(track.min), ", ", size, ")"})
	}

	return size
}

track_size_css :: proc(size: Track_Size) -> string {
	#partial switch size.unit {
	case .Px:
		return css_px(size.value)
	case .Percent, .Fr:
		if size.offset != 0 {
			return calc_css({value = size.offset, px = true, percent = size.value})
		}
		return strings.concatenate({css_format_number(size.value), TRACK_UNIT_NAMES[size.unit]})
	}

	return TRACK_UNIT_NAMES[size.unit]
}

grid_align_css :: proc(align: Align) -> string {
	#partial switch align {
	case .Start:
		return "start"
	case .End:
		return "end"
	}

	return align_css(align)
}

grid_justify_css :: proc(justify: Justify) -> string {
	#partial switch justify {
	case .Start:
		return "start"
	case .End:
		return "end"
	}

	return justify_css(justify)
}

// grid_place_css writes grid-column or grid-row; empty for auto.
grid_place_css :: proc(grid_place: Grid_Place) -> string {
	start := "auto"
	end := "auto"
	if grid_place.start != 0 {
		start = fmt.aprintf("%d", grid_place.start)
	}
	if grid_place.end != 0 {
		end = fmt.aprintf("%d", grid_place.end)
	}

	if grid_place.span > 1 {
		span := strings.concatenate({"span ", fmt.aprintf("%d", grid_place.span)})
		switch {
		case grid_place.start == 0 && grid_place.end == 0:
			return span
		case grid_place.start != 0 && grid_place.end == 0:
			end = span
		case grid_place.start == 0:
			start = span
		}
	}

	if end == "auto" {
		if start == "auto" do return ""

		return start
	}

	return strings.concatenate({start, " / ", end})
}
