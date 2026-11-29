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
	"grid-column-start"     = true,
	"grid-column-end"       = true,
	"grid-row-start"        = true,
	"grid-row-end"          = true,
}

style_is_grid :: proc(style: ^Style) -> bool {
	return style.display == "grid" || style.display == "inline-grid"
}

// track_list reads grid-template-columns or grid-template-rows.
track_list :: proc(computer: ^Computer, decl: Decl, columns: bool) -> ([dynamic]Track, bool) {
	switch keyword(decl) {
	case "none":
		return nil, true
	case "subgrid", "masonry":
		warn(
			computer.scope,
			decl.prop,
			decl.value,
			strings.concatenate({keyword(decl), " is not supported"}),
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
			if !ok {
				return nil, false
			}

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
			if !ok {
				return nil, false
			}

			append(&repeated, track)
		}

		if len(repeated) == 0 {
			warn_unsupported(computer, decl, "write repeat(3, 1fr)")
			return nil, false
		}

		count = trim_lower(count)
		if count == "auto-fill" || count == "auto-fit" {
			repeat_once := false
			switch {
			case !columns:
				warn(
					computer.scope,
					decl.prop,
					decl.value,
					strings.concatenate(
						{"repeat(", count, ") only repeats columns; the rows were written once"},
					),
					"write the rows, or use grid-auto-rows",
				)

			case auto_repeat:
				warn(
					computer.scope,
					decl.prop,
					decl.value,
					strings.concatenate(
						{
							"only one repeat(",
							count,
							") is supported; the others were written once",
						},
					),
					"",
				)

			case:
				if len(repeated) > 1 {
					warn(
						computer.scope,
						decl.prop,
						decl.value,
						strings.concatenate(
							{"repeat(", count, ") repeats one track here; the first was used"},
						),
						strings.concatenate({"write repeat(", count, ", minmax(200px, 1fr))"}),
					)
					resize(&repeated, 1)
				}

				repeat_once = true
			}

			if repeat_once {
				track := repeated[0]
				if !definite_track(track) {
					warn_unsupported(
						computer,
						decl,
						"the repeated track needs a size in px, such as minmax(200px, 1fr)",
					)
					return nil, false
				}

				track.repeat = .Fill
				if count == "auto-fit" {
					track.repeat = .Fit
				}

				auto_repeat = true
				append(&tracks, track)
				continue
			}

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
		warn(
			computer.scope,
			decl.prop,
			decl.value,
			"fit-content() tracks are sized as auto",
			"use auto or a px size",
		)
		return {}, true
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

	if number, ok := cut_suffix(size_text, "fr"); ok {
		fraction, number_ok := css_number(number)
		fraction_ok := number_ok && fraction >= 0 && fraction <= MAX_FR
		return Track_Size{.Fr, round4(fraction)}, fraction_ok
	}

	if percent, ok := is_percent(size_text); ok {
		return Track_Size{.Percent, round4(percent)}, percent >= 0
	}

	value, ok := lengths_px(computer.font, size_text)
	return Track_Size{.Px, value}, ok && value >= 0
}

// track_limit is a min() or max() in a track size that still holds a percentage, as agents write
// minmax(min(240px, 100%), 1fr) so a column never overflows a narrow grid. The percentage only
// binds in a grid narrower than the px, so min() keeps the px; max() with one is not supported.
track_limit :: proc(computer: ^Computer, name, args: string) -> (Track_Size, bool) {
	values: [dynamic]f64
	percent := false

	for part in split_top(args, ',') {
		if _, ok := is_percent(strings.trim_space(part)); ok {
			percent = true
			continue
		}

		length, ok := lengths_px(computer.font, part)
		if !ok {
			return {}, false
		}

		append(&values, length)
	}

	if len(values) == 0 || name == "max" && percent {
		return {}, false
	}

	value: f64
	if name == "max" {
		value = max_of(values[:])
	} else {
		value = min_of(values[:])
	}

	return Track_Size{.Px, value}, value >= 0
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
	if span {
		words = words[1:]
	}
	if len(words) == 0 {
		return false
	}

	line_number, ok := css_int(words[0])
	out_of_range := line_number > MAX_TRACKS || line_number < -MAX_TRACKS
	invalid :=
		len(words) != 1 || !ok || line_number == 0 || span && line_number < 1 || out_of_range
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
			if strings.equal_fold(parts[0], "auto") {
				clear(&parts)
				append(&parts, "auto", "auto", "auto", "auto")
			} else {
				warn(
					scope,
					decl.prop,
					decl.value,
					"named grid areas are not supported",
					"place items with grid-column and grid-row, such as grid-column: 1 / 3",
				)
				return nil
			}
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
		if other != column {
			return nil
		}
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
	case column.max.unit == .Fr && (column.min.unit == .Fr || column.min.unit == .Px):
		column_width = (inner_width - box.gap * f64(column_count - 1)) / f64(column_count)
		if column.min.unit == .Px {
			column_width = max(column_width, column.min.value)
		}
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
		if line > 0 {
			return line - 1
		}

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
		justify_items = style.justify_items.? or_else Align.Stretch,
		align_content = style.align_content,
	}

	row_gap := style.row_gap.? or_else 0
	column_gap := style.column_gap.? or_else 0
	box.gap = column_gap
	if row_gap != column_gap {
		box.grid.row_gap = row_gap
	}
}

// grid_css is a grid box's declarations besides the flex ones it shares.
grid_css :: proc(box: ^Box) -> [dynamic]Decl {
	decls: [dynamic]Decl
	if len(box.grid.columns) > 0 {
		append(&decls, Decl{"grid-template-columns", tracks_css(box.grid.columns[:])})
	}
	if len(box.grid.rows) > 0 {
		append(&decls, Decl{"grid-template-rows", tracks_css(box.grid.rows[:])})
	}
	if box.grid.auto_rows != {} {
		append(&decls, Decl{"grid-auto-rows", track_css(box.grid.auto_rows)})
	}

	if row_gap, ok := box.grid.row_gap.?; ok {
		append(&decls, Decl{"gap", strings.concatenate({css_px(row_gap), " ", css_px(box.gap)})})
	} else if box.gap != 0 {
		append(&decls, Decl{"gap", css_px(box.gap)})
	}

	if box.grid.justify_items != .Stretch {
		append(&decls, Decl{"justify-items", grid_align_css(box.grid.justify_items)})
	}
	if align, ok := box.grid.align_content.?; ok {
		append(&decls, Decl{"align-content", grid_justify_css(align)})
	}

	return decls
}

// tracks_css writes a track list, with runs of one track as repeat().
tracks_css :: proc(tracks: []Track) -> string {
	parts: [dynamic]string

	for i := 0; i < len(tracks); {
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

track_css :: proc(track: Track) -> string {
	size := track_size_css(track.max)
	if track.min != track.max {
		size = strings.concatenate({"minmax(", track_size_css(track.min), ", ", size, ")"})
	}

	switch track.repeat {
	case .Fill:
		return strings.concatenate({"repeat(auto-fill, ", size, ")"})
	case .Fit:
		return strings.concatenate({"repeat(auto-fit, ", size, ")"})
	case .None:
	}

	return size
}

track_size_css :: proc(size: Track_Size) -> string {
	#partial switch size.unit {
	case .Px:
		return css_px(size.value)
	case .Percent, .Fr:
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
		if start == "auto" {
			return ""
		}

		return start
	}

	return strings.concatenate({start, " / ", end})
}
