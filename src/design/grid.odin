#+feature dynamic-literals
package design

import "core:fmt"
import "core:strings"

// CSS grid: a box with .Grid layout sizes its columns and rows from grid.columns and grid.rows
// and places its children in their cells, as browsers do (render/grid.odin). The CSS is kept as
// written: repeat(N, …) is expanded here, repeat(auto-fill, …) is kept for the renderer, which
// knows the width.

MAX_TRACKS :: 100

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

style_is_grid :: proc(st: ^Style) -> bool {return st.display == "grid" || st.display == "inline-grid"}

// track_list reads grid-template-columns or grid-template-rows.
track_list :: proc(c: ^Computer, d: Decl, columns: bool) -> ([dynamic]Track, bool) {
	switch keyword(d) {
	case "none":
		return nil, true
	case "subgrid", "masonry":
		warn(
			c.sc,
			d.prop,
			d.value,
			strings.concatenate({keyword(d), " is not supported"}),
			"write the tracks, such as repeat(3, 1fr)",
		)
		return nil, false
	}

	out: [dynamic]Track
	named, auto_repeat := false, false
	tokens := split_top(d.value, ' ')

	for i := 0; i < len(tokens); i += 1 {
		token := tokens[i]
		if strings.has_prefix(token, "[") {
			named = true
			for !strings.has_suffix(tokens[i], "]") && i + 1 < len(tokens) do i += 1
			continue
		}

		name, args, is_function := css_function(token)
		if !is_function || name != "repeat" {
			track, ok := computer_track(c, d, token)
			if !ok do return nil, false
			append(&out, track)
			continue
		}

		count, inner, _ := cut_top(args, ',')
		repeated: [dynamic]Track
		for part in split_top(inner, ' ') {
			if strings.has_prefix(part, "[") || strings.has_suffix(part, "]") {
				named = true
				continue
			}
			track, ok := computer_track(c, d, part)
			if !ok do return nil, false
			append(&repeated, track)
		}

		if len(repeated) == 0 {
			bad(c, d, "write repeat(3, 1fr)")
			return nil, false
		}

		count = lower(strings.trim_space(count))
		if count == "auto-fill" || count == "auto-fit" {
			repeat_once := false
			switch {
			case !columns:
				warn(
					c.sc,
					d.prop,
					d.value,
					strings.concatenate({"repeat(", count, ") only repeats columns; the rows were written once"}),
					"write the rows, or use grid-auto-rows",
				)

			case auto_repeat:
				warn(
					c.sc,
					d.prop,
					d.value,
					strings.concatenate({"only one repeat(", count, ") is supported; the others were written once"}),
					"",
				)

			case:
				if len(repeated) > 1 {
					warn(
						c.sc,
						d.prop,
						d.value,
						strings.concatenate({"repeat(", count, ") repeats one track here; the first was used"}),
						strings.concatenate({"write repeat(", count, ", minmax(200px, 1fr))"}),
					)
					resize(&repeated, 1)
				}

				repeat_once = true
			}

			if repeat_once {
				track := repeated[0]
				if !definite_track(track) {
					bad(c, d, "the repeated track needs a size in px, such as minmax(200px, 1fr)")
					return nil, false
				}

				track.repeat = count == "auto-fit" ? .Fit : .Fill
				auto_repeat = true
				append(&out, track)
				continue
			}
			append(&out, ..repeated[:])
			continue
		}

		n, ok := css_int(count)
		if !ok || n < 1 {
			bad(c, d, "write repeat(3, 1fr)")
			return nil, false
		}

		if len(out) + n * len(repeated) > MAX_TRACKS {
			warn(c.sc, d.prop, d.value, fmt.aprintf("grids go up to %d tracks, ignored", MAX_TRACKS), "")
			return nil, false
		}

		for _ in 0 ..< n do append(&out, ..repeated[:])
	}

	if named do warn(c.sc, d.prop, d.value, "line names are ignored", "place items with line numbers, such as grid-column: 1 / 3")
	if len(out) > MAX_TRACKS {
		warn(c.sc, d.prop, d.value, fmt.aprintf("grids go up to %d tracks, ignored", MAX_TRACKS), "")
		return nil, false
	}
	return out, true
}

// definite_track is a track auto-fill can count: one with a size in px or %.
definite_track :: proc(t: Track) -> bool {
	is_fixed :: proc(s: Track_Size) -> bool {return s.unit == .Px || s.unit == .Percent}
	return is_fixed(t.min) || is_fixed(t.max)
}

computer_track :: proc(c: ^Computer, d: Decl, token: string) -> (Track, bool) {
	name, args, is_function := css_function(token)
	switch {
	case is_function && name == "minmax":
		lo, hi, ok := cut_top(args, ',')
		min_size, ok_min := track_size(c, lo)
		max_size, ok_max := track_size(c, hi)
		if !ok || !ok_min || !ok_max || min_size.unit == .Fr {
			bad(c, d, "write minmax(200px, 1fr)")
			return {}, false
		}
		return Track{min = min_size, max = max_size}, true

	case is_function && name == "fit-content":
		warn(c.sc, d.prop, d.value, "fit-content() tracks are sized as auto", "use auto or a px size")
		return {}, true
	}

	size, ok := track_size(c, token)
	if !ok {
		bad(c, d, "use px, %, fr, auto, minmax() or repeat()")
		return {}, false
	}
	return Track{min = size, max = size}, true
}

track_size :: proc(c: ^Computer, token: string) -> (Track_Size, bool) {
	v := lower(strings.trim_space(token))
	switch v {
	case "auto":
		return Track_Size{unit = .Auto}, true
	case "min-content":
		return Track_Size{unit = .Min_Content}, true
	case "max-content":
		return Track_Size{unit = .Max_Content}, true
	}

	if name, args, ok := css_function(v); ok && (name == "min" || name == "max") {
		return track_limit(c, name, args)
	}

	if number, ok := cut_suffix(v, "fr"); ok {
		fr, fok := css_number(number)
		return Track_Size{.Fr, round4(fr)}, fok && fr >= 0 && fr <= 1000
	}
	if pct, ok := is_percent(v); ok do return Track_Size{.Percent, round4(pct)}, pct >= 0

	value, ok := lengths_px(c.font, v)
	return Track_Size{.Px, value}, ok && value >= 0
}

// track_limit is a min() or max() in a track size that still holds a percentage, as agents write
// minmax(min(240px, 100%), 1fr) so a column never overflows a narrow grid. The percentage only
// binds in a grid narrower than the px, so min() keeps the px; max() with one is not supported.
track_limit :: proc(c: ^Computer, name, args: string) -> (Track_Size, bool) {
	values: [dynamic]f64
	percent := false

	for part in split_top(args, ',') {
		if _, ok := is_percent(strings.trim_space(part)); ok {
			percent = true
			continue
		}
		v, ok := lengths_px(c.font, part)
		if !ok do return {}, false
		append(&values, v)
	}

	if len(values) == 0 || name == "max" && percent do return {}, false
	value := name == "max" ? max_of(values[:]) : min_of(values[:])
	return Track_Size{.Px, value}, value >= 0
}

// grid_line reads grid-column-start and its kin into place: a line number, or span N.
grid_line :: proc(c: ^Computer, d: Decl, place: ^Grid_Place) -> bool {
	v := keyword(d)
	start := strings.has_suffix(d.prop, "-start")

	if v == "auto" {
		if start do place.start = 0
		else do place.end = 0
		return true
	}

	words := strings.fields(v)[:]
	span := len(words) == 2 && words[0] == "span"
	if span do words = words[1:]
	if len(words) == 0 do return false

	n, ok := css_int(words[0])
	if len(words) != 1 || !ok || n == 0 || span && n < 1 || n > MAX_TRACKS || n < -MAX_TRACKS {
		if !ok && len(words) == 1 {
			warn(
				c.sc,
				d.prop,
				d.value,
				"named lines and areas are not supported",
				"use line numbers, such as 1 / 3, or span 2",
			)
			return false
		}
		bad(c, d, "use a line number such as 2 or -1, or span 2")
		return false
	}

	switch {
	case span:
		place.span = n
	case start:
		place.start = n
	case:
		place.end = n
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
		if _, ok := css_int(start); !ok && !strings.has_prefix(lower(start), "span") do end = start
	}

	out: [dynamic]Decl
	append(
		&out,
		Decl{strings.concatenate({prop, "-start"}), start},
		Decl{strings.concatenate({prop, "-end"}), strings.trim_space(end)},
	)
	return out
}

// expand_grid_area splits grid-area, "row-start / column-start / row-end / column-end".
expand_grid_area :: proc(d: Decl, sc: Scope) -> [dynamic]Decl {
	parts: [dynamic]string
	for part in strings.split(d.value, "/") do append(&parts, strings.trim_space(part))

	if len(parts) == 1 {
		if _, ok := css_int(parts[0]); !ok && !strings.has_prefix(lower(parts[0]), "span") {
			if strings.equal_fold(parts[0], "auto") {
				clear(&parts)
				append(&parts, "auto", "auto", "auto", "auto")
			} else {
				warn(
					sc,
					d.prop,
					d.value,
					"named grid areas are not supported",
					"place items with grid-column and grid-row, such as grid-column: 1 / 3",
				)
				return nil
			}
		}
	}

	if len(parts) > 4 {
		warn(sc, d.prop, d.value, "invalid value, ignored", "write row-start / column-start / row-end / column-end")
		return nil
	}

	for len(parts) < 4 do append(&parts, "auto")

	out: [dynamic]Decl
	append(
		&out,
		Decl{"grid-row-start", parts[0]},
		Decl{"grid-column-start", parts[1]},
		Decl{"grid-row-end", parts[2]},
		Decl{"grid-column-end", parts[3]},
	)

	return out
}

// Grid_Cells is what a grid's children know of their cells before layout: the column width when
// every column has the same size, which follows from the grid's width.
Grid_Cells :: struct {
	col, gap: f64,
	count:    int,
	justify:  Align,
}

cells_of :: proc(f: ^Box, inner_w: Maybe(f64)) -> Maybe(Grid_Cells) {
	w, known := inner_w.?
	if !known || len(f.grid.columns) == 0 do return nil
	t := f.grid.columns[0]
	for other in f.grid.columns[1:] do if other != t do return nil

	n := len(f.grid.columns)
	switch t.repeat {
	case .Fill:
		size := 1.0

		for s in ([]Track_Size{t.min, t.max}) {
			#partial switch s.unit {
			case .Px:
				size = max(size, s.value)
			case .Percent:
				size = max(size, w * s.value / 100)
			}
		}

		n = 1
		if w >= size do n += int((w - size) / (size + f.gap))

	case .Fit:
		// Its empty repetitions collapse, which depends on the children.
		return nil
	case .None:
	}

	col: f64
	switch {
	case t.max.unit == .Fr && (t.min.unit == .Fr || t.min.unit == .Px):
		col = (w - f.gap * f64(n - 1)) / f64(n)
		if t.min.unit == .Px do col = max(col, t.min.value)
	case t.min == t.max && t.max.unit == .Px:
		col = t.max.value
	case t.min == t.max && t.max.unit == .Percent:
		col = w * t.max.value / 100
	case:
		return nil
	}

	return Grid_Cells{max(col, 0), f.gap, n, f.grid.justify_items}
}

// cells_width is the width of an item's cells, as the renderer places it (grid.odin line_range).
cells_width :: proc(g: Grid_Cells, p: Grid_Place) -> f64 {
	line :: proc(g: Grid_Cells, l: int) -> int {
		if l > 0 do return l - 1
		return max(g.count + 1 + l, 0)
	}

	span := max(p.span, 1)
	if p.start != 0 && p.end != 0 {
		span = max(line(g, p.end) - line(g, p.start), line(g, p.start) - line(g, p.end), 1)
	}

	span = min(span, g.count)
	return round2(f64(span) * g.col + f64(span - 1) * g.gap)
}

// apply_grid fills what a grid box has besides its flex fields.
apply_grid :: proc(st: ^Style, f: ^Box) {
	f.grid = Grid {
		columns       = st.columns,
		rows          = st.rows,
		auto_rows     = st.auto_rows,
		justify_items = get2(st.justify_items, Align.Stretch),
		align_content = st.align_content,
	}

	row_gap, column_gap := get2(st.row_gap, 0), get2(st.column_gap, 0)
	f.gap = column_gap
	if row_gap != column_gap do f.grid.row_gap = row_gap
}

// grid_css is a grid box's declarations besides the flex ones it shares.
grid_css :: proc(f: ^Box) -> [dynamic]Decl {
	decls: [dynamic]Decl
	if len(f.grid.columns) > 0 do append(&decls, Decl{"grid-template-columns", tracks_css(f.grid.columns[:])})
	if len(f.grid.rows) > 0 do append(&decls, Decl{"grid-template-rows", tracks_css(f.grid.rows[:])})
	if f.grid.auto_rows != {} do append(&decls, Decl{"grid-auto-rows", track_css(f.grid.auto_rows)})

	if row_gap, ok := f.grid.row_gap.?; ok {
		append(&decls, Decl{"gap", strings.concatenate({css_px(row_gap), " ", css_px(f.gap)})})
	} else if f.gap != 0 {
		append(&decls, Decl{"gap", css_px(f.gap)})
	}
	if f.grid.justify_items != .Stretch do append(&decls, Decl{"justify-items", grid_align_css(f.grid.justify_items)})
	if align, ok := f.grid.align_content.?; ok do append(&decls, Decl{"align-content", grid_justify_css(align)})

	return decls
}

// tracks_css writes a track list, with runs of one track as repeat().
tracks_css :: proc(tracks: []Track) -> string {
	parts: [dynamic]string

	for i := 0; i < len(tracks); {
		n := 1
		for i + n < len(tracks) && tracks[i + n] == tracks[i] do n += 1

		if n > 1 {
			append(&parts, fmt.aprintf("repeat(%d, %s)", n, track_css(tracks[i])))
		} else {
			append(&parts, track_css(tracks[i]))
		}
		i += n
	}

	return strings.join(parts[:], " ")
}

track_css :: proc(t: Track) -> string {
	size := track_size_css(t.max)
	if t.min != t.max do size = strings.concatenate({"minmax(", track_size_css(t.min), ", ", size, ")"})

	switch t.repeat {
	case .Fill:
		return strings.concatenate({"repeat(auto-fill, ", size, ")"})
	case .Fit:
		return strings.concatenate({"repeat(auto-fit, ", size, ")"})
	case .None:
	}

	return size
}

track_size_css :: proc(s: Track_Size) -> string {
	#partial switch s.unit {
	case .Px:
		return css_px(s.value)
	case .Percent, .Fr:
		return strings.concatenate({css_format_number(s.value), TRACK_UNIT_NAMES[s.unit]})
	}

	return TRACK_UNIT_NAMES[s.unit]
}

grid_align_css :: proc(a: Align) -> string {
	#partial switch a {
	case .Start:
		return "start"
	case .End:
		return "end"
	}
	return align_css(a)
}

grid_justify_css :: proc(j: Justify) -> string {
	#partial switch j {
	case .Start:
		return "start"
	case .End:
		return "end"
	}
	return justify_css(j)
}

// grid_place_css writes grid-column or grid-row; empty for auto.
grid_place_css :: proc(p: Grid_Place) -> string {
	start, end := "auto", "auto"
	if p.start != 0 do start = fmt.aprintf("%d", p.start)
	if p.end != 0 do end = fmt.aprintf("%d", p.end)

	if p.span > 1 {
		span := strings.concatenate({"span ", fmt.aprintf("%d", p.span)})
		switch {
		case p.start == 0 && p.end == 0:
			return span
		case p.start != 0 && p.end == 0:
			end = span
		case p.start == 0:
			start = span
		}
	}

	if end == "auto" {
		if start == "auto" do return ""
		return start
	}

	return strings.concatenate({start, " / ", end})
}
