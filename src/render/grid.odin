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
// fr.grid holds a grid's column sizes, row sizes, column offsets and row offsets.

@(private = "file")
Sizing :: struct {
	base, limit: f32, // limit < 0 until an item sets it ("infinite")
	lo, hi:      Track_Size,
	frozen:      bool,
}

@(private = "file")
sizing: [dynamic]Sizing

@(private = "file")
occupied: [dynamic]bool

@(private = "file")
widths: [dynamic]f32

// The column track k of a grid whose auto-repeat track repeats `reps` times; auto past the
// explicit grid.
grid_col_def :: proc(fr: ^Frame, n: ^Node, k, reps: int) -> Track {
	gi := grid_of(fr, n)
	at := k
	for t in fr.tracks[gi.cols.first:][:gi.cols.count] {
		span := t.repeat == .None ? 1 : reps
		if at < span {
			return t
		}
		at -= span
	}

	return {}
}

grid_row_def :: proc(fr: ^Frame, n: ^Node, k: int) -> Track {
	gi := grid_of(fr, n)
	if k < int(gi.rows.count) {
		return fr.tracks[int(gi.rows.first) + k]
	}
	return gi.auto_row
}

grid_explicit_cols :: proc(fr: ^Frame, n: ^Node, reps: int) -> int {
	gi := grid_of(fr, n)
	count := 0
	for t in fr.tracks[gi.cols.first:][:gi.cols.count] {
		count += t.repeat == .None ? 1 : reps
	}
	return count
}

// A size auto-fill can count with: the max if it is fixed, else the min.
@(private = "file")
fixed_track :: proc(t: Track, avail: f32) -> f32 {
	px :: proc(s: Track_Size, avail: f32) -> (f32, bool) {
		#partial switch s.unit {
		case .Px:
			return s.v, true
		case .Percent:
			return s.v * avail, true
		}
		return 0, false
	}

	if v, ok := px(t.max, avail); ok {
		return max(v, px(t.min, avail) or_else 0)
	}
	return px(t.min, avail) or_else 0
}

// How many times the auto-repeat track repeats in a content box `avail` wide: as many as fit,
// at least one, and one when the width is not known yet.
grid_reps :: proc(fr: ^Frame, n: ^Node, avail: f32, definite: bool) -> int {
	gi := grid_of(fr, n)
	repeat := -1
	others: f32
	count := 0

	for t, k in fr.tracks[gi.cols.first:][:gi.cols.count] {
		if t.repeat != .None {
			repeat = k
			continue
		}
		others += fixed_track(t, avail)
		count += 1
	}

	if repeat < 0 {
		return 0
	}
	if !definite {
		return 1
	}

	size := max(fixed_track(fr.tracks[int(gi.cols.first) + repeat], avail), 1)
	free := avail - others - f32(count) * n.gap
	if free < size {
		return 1
	}

	return min(1 + int((free - size) / (size + n.gap)), 1000)
}

// Start track and span of a CSS grid-column or grid-row (start line, end line, span) in a grid
// with `explicit` tracks; definite is false for auto placement.
@(private = "file")
line_range :: proc(p: [3]i16, explicit: int) -> (start, span: int, definite: bool) {
	line :: proc(l, explicit: int) -> int {
		return l > 0 ? l - 1 : max(explicit + 1 + l, 0)
	}

	s, e, sp := int(p[0]), int(p[1]), max(int(p[2]), 1)

	switch {
	case s != 0 && e != 0:
		a, b := line(s, explicit), line(e, explicit)
		if b < a {
			a, b = b, a
		}
		return a, max(b - a, 1), true

	case s != 0:
		return line(s, explicit), sp, true
	case e != 0:
		return max(line(e, explicit) - sp, 0), sp, true
	}
	return 0, sp, false
}

// Puts the items of grid i in cells, as CSS auto placement does (rows first, sparse), and
// records the grid's size in tracks.
grid_place_items :: proc(fr: ^Frame, i: int, reps: int) {
	n := &fr.nodes[i]
	gi := grid_of(fr, n)
	end := int(n.end)
	explicit_cols := grid_explicit_cols(fr, n, reps)
	explicit_rows := int(gi.rows.count)

	cols := max(explicit_cols, 1)
	for c := i + 1; c < end; c = int(fr.nodes[c].end) {
		child := &fr.nodes[c]
		if in_flow(n, child) {
			start, span, definite := line_range(grid_of(fr, child).grid_col, explicit_cols)
			cols = max(cols, definite ? start + span : span)
		}
	}

	cols = min(cols, 1000)
	rows := 0
	clear(&occupied)

	fits :: proc(cols, rows, r, c, rs, cs: int) -> bool {
		for rr in r ..< min(r + rs, rows) {
			for cc in c ..< c + cs {
				if occupied[rr * cols + cc] {
					return false
				}
			}
		}
		return true
	}

	take :: proc(g: ^Grid_Info, cols: int, rows: ^int, r, c, rs, cs: int) {
		if r + rs > rows^ {
			rows^ = r + rs
			resize(&occupied, cols * rows^)
		}
		for rr in r ..< r + rs {
			for cc in c ..< c + cs {
				occupied[rr * cols + cc] = true
			}
		}
		g.cell = {u16(c), u16(r), u16(cs), u16(rs)}
	}

	// Items with a definite row first (CSS steps 1 and 2), then the rest behind one cursor.
	for pass in 0 ..< 3 {
		cursor_r, cursor_c := 0, 0
		for c := i + 1; c < end; c = int(fr.nodes[c].end) {
			child := &fr.nodes[c]
			if !in_flow(n, child) {
				continue
			}

			col, cs, col_set := line_range(grid_of(fr, child).grid_col, explicit_cols)
			row, rs, row_set := line_range(grid_of(fr, child).grid_row, explicit_rows)
			cs = min(cs, cols)
			col = min(col, cols - cs)
			rs = min(rs, 1000)

			switch {
			case pass == 0 && row_set && col_set:
			case pass == 1 && row_set && !col_set:
				col = 0
				for col + cs < cols && !fits(cols, rows, row, col, rs, cs) {
					col += 1
				}

			case pass == 2 && !row_set && col_set:
				if col < cursor_c {
					cursor_r += 1
				}

				cursor_c = col
				for !fits(cols, rows, cursor_r, col, rs, cs) {
					cursor_r += 1
				}

				row = cursor_r

			case pass == 2 && !row_set:
				for {
					for cursor_c + cs <= cols && !fits(cols, rows, cursor_r, cursor_c, rs, cs) {
						cursor_c += 1
					}

					if cursor_c + cs <= cols {
						break
					}

					cursor_r, cursor_c = cursor_r + 1, 0
				}
				row, col = cursor_r, cursor_c

			case:
				continue
			}

			take(grid_of(fr, child), cols, &rows, row, col, rs, cs)
		}
	}

	gi.grid_cols, gi.grid_rows = u16(cols), u16(max(rows, explicit_rows))
}

// Places the items for a content width, with auto-fit dropping the repetitions no item is in.
// Returns the repetitions of the auto-repeat track.
grid_arrange :: proc(fr: ^Frame, i: int, avail: f32, definite: bool) -> int {
	n := &fr.nodes[i]
	gi := grid_of(fr, n)
	reps := grid_reps(fr, n, avail, definite)
	grid_place_items(fr, i, reps)

	at := -1
	for t, k in fr.tracks[gi.cols.first:][:gi.cols.count] {
		if t.repeat == .Fit {
			at = k
		}
	}

	if at < 0 || reps <= 1 {
		return reps
	}

	used := 0
	for c := i + 1; c < int(n.end); c = int(fr.nodes[c].end) {
		child := &fr.nodes[c]
		if in_flow(n, child) {
			used = max(used, min(int(grid_of(fr, child).cell[0]) + int(grid_of(fr, child).cell[2]) - at, reps))
		}
	}

	if used < reps {
		reps = max(used, 1)
		grid_place_items(fr, i, reps)
	}

	return reps
}

// What an item asks of its tracks on an axis: its min-content and max-content contributions and
// its minimum contribution (CSS min-width: auto of a grid item), margins included.
@(private = "file")
contributions :: proc(n: ^Node, horizontal: bool) -> (min_c, max_c, minimum: f32) {
	if !horizontal {
		h := pref_h(n) + margin_y(n)
		return h, h, h
	}

	m := margin_x(n)
	minimum = n.min_content
	switch {
	case n.w_mode == .Fixed:
		minimum = n.w
	case n.min_w_set:
		minimum = n.min_w
	case n.clip || (n.kind == .Text && n.max_lines > 0):
		minimum = 0
	}

	return min_contribution(n) + m, pref_w(n) + m, clamp_w(n, minimum) + m
}

// Sizes `count` tracks of grid i on one axis into out. avail is the content box size when
// definite; otherwise the tracks size to their content, as under CSS's max-content constraint,
// or min-content when min_content is set.
grid_size_tracks :: proc(
	fr: ^Frame,
	i: int,
	horizontal: bool,
	reps: int,
	avail: f32,
	definite, min_content: bool,
	out: []f32,
) {
	n := &fr.nodes[i]
	count := len(out)
	gap := horizontal ? n.gap : grid_of(fr, n).row_gap
	resize(&sizing, count)

	for &s, k in sizing {
		t := horizontal ? grid_col_def(fr, n, k, reps) : grid_row_def(fr, n, k)
		lo, hi := t.min, t.max

		// A lone fr is minmax(auto, fr); a percentage of an unknown size is auto.
		if lo.unit == .Fr {
			lo = {}
		}

		if lo.unit == .Percent {
			lo = definite ? {.Px, lo.v * avail} : {}
		}

		if hi.unit == .Percent {
			hi = definite ? {.Px, hi.v * avail} : {}
		}

		s = {
			lo    = lo,
			hi    = hi,
			limit = -1,
		}

		if lo.unit == .Px {
			s.base = lo.v
		}

		if hi.unit == .Px {
			s.limit = max(hi.v, s.base)
		}
	}

	intrinsic :: #force_inline proc(u: Track_Unit) -> bool {
		return u == .Auto || u == .Min_Content || u == .Max_Content
	}

	// The item's size its auto minimums take: its minimum contribution with a known size,
	// else its content under the constraint.
	auto_min :: #force_inline proc(min_c, max_c, minimum: f32, definite, min_content: bool) -> f32 {
		return definite ? minimum : (min_content ? min_c : max_c)
	}

	widest := 1
	end := int(n.end)
	for c := i + 1; c < end; c = int(fr.nodes[c].end) {
		child := &fr.nodes[c]
		if !in_flow(n, child) {
			continue
		}

		k, span := int(grid_of(fr, child).cell[horizontal ? 0 : 1]), int(grid_of(fr, child).cell[horizontal ? 2 : 3])
		if span != 1 || k >= count {
			widest = max(widest, span)
			continue
		}

		min_c, max_c, minimum := contributions(child, horizontal)
		if min_content {
			max_c = min_c
		}

		s := &sizing[k]
		#partial switch s.lo.unit {
		case .Auto:
			s.base = max(s.base, auto_min(min_c, max_c, minimum, definite, min_content))
		case .Min_Content:
			s.base = max(s.base, min_c)
		case .Max_Content:
			s.base = max(s.base, max_c)
		}

		#partial switch s.hi.unit {
		case .Auto, .Max_Content:
			s.limit = max(s.limit, max_c)
		case .Min_Content:
			s.limit = max(s.limit, min_c)
		}
	}

	// Items spanning several tracks, fewest first: what their tracks lack is shared equally
	// between the ones sized by content, or by fr weight when they cross fr tracks.
	for span in 2 ..= widest {
		for c := i + 1; c < end; c = int(fr.nodes[c].end) {
			child := &fr.nodes[c]
			k0 := int(grid_of(fr, child).cell[horizontal ? 0 : 1])
			if !in_flow(n, child) || int(grid_of(fr, child).cell[horizontal ? 2 : 3]) != span || k0 + span > count {
				continue
			}

			min_c, max_c, minimum := contributions(child, horizontal)
			if min_content {
				max_c = min_c
			}

			want := auto_min(min_c, max_c, minimum, definite, min_content)
			gaps := f32(span - 1) * gap
			bases, limits, flex: f32
			lo_open, hi_open := 0, 0

			for &s in sizing[k0:][:span] {
				bases += s.base
				limits += s.limit < 0 ? s.base : s.limit
				if s.hi.unit == .Fr {
					flex += s.hi.v
				}
				lo_open += intrinsic(s.lo.unit) ? 1 : 0
				hi_open += intrinsic(s.hi.unit) ? 1 : 0
			}

			if flex > 0 {
				if extra := want - bases - gaps; extra > 0 {
					for &s in sizing[k0:][:span] {
						if s.hi.unit == .Fr {
							s.base += extra * s.hi.v / flex
						}
					}
				}
				continue
			}

			if extra := want - bases - gaps; extra > 0 && lo_open > 0 {
				for &s in sizing[k0:][:span] {
					if intrinsic(s.lo.unit) {
						s.base += extra / f32(lo_open)
					}
				}
			}

			if extra := max_c - limits - gaps; extra > 0 && hi_open > 0 {
				for &s in sizing[k0:][:span] {
					if intrinsic(s.hi.unit) {
						s.limit = (s.limit < 0 ? s.base : s.limit) + extra / f32(hi_open)
					}
				}
			}
		}
	}

	flexible := false
	for &s in sizing {
		s.limit = max(s.limit, s.base)
		flexible ||= s.hi.unit == .Fr
	}

	gaps := f32(max(count - 1, 0)) * gap
	used :: proc(gaps: f32) -> f32 {
		total := gaps
		for s in sizing {
			total += s.base
		}
		return total
	}

	// Free space grows the tracks that are not fr up to their limit: all of it under a
	// max-content constraint, none under min-content.
	switch {
	case definite:
		free := avail - used(gaps)
		for _ in 0 ..< count {
			open := 0
			for s in sizing {
				if s.hi.unit != .Fr && s.limit > s.base {
					open += 1
				}
			}

			if free <= 0.001 || open == 0 {
				break
			}

			share := free / f32(open)
			for &s in sizing {
				if s.hi.unit != .Fr && s.limit > s.base {
					grow := min(share, s.limit - s.base)
					s.base += grow
					free -= grow
				}
			}
		}

	case !min_content:
		for &s in sizing {
			if s.hi.unit != .Fr {
				s.base = s.limit
			}
		}
	}

	if flexible && definite {
		// CSS "find the size of an fr": tracks whose share would be below their base keep it.
		for &s in sizing {
			s.frozen = s.hi.unit != .Fr
		}

		fr_size: f32
		for _ in 0 ..= count {
			space := avail - gaps
			factors: f32
			for s in sizing {
				if s.frozen {
					space -= s.base
				} else {
					factors += s.hi.v
				}
			}

			fr_size = space / max(factors, 1)
			changed := false

			for &s in sizing {
				if !s.frozen && fr_size * s.hi.v < s.base {
					s.frozen, changed = true, true
				}
			}

			if !changed {
				break
			}
		}

		for &s in sizing {
			if !s.frozen {
				s.base = max(s.base, fr_size * s.hi.v)
			}
		}
	} else if flexible && !min_content {
		// Under max-content an fr is as big as the largest share its tracks' items need.
		fr_size: f32
		for s in sizing {
			if s.hi.unit == .Fr {
				fr_size = max(fr_size, s.hi.v > 1 ? s.base / s.hi.v : s.base)
			}
		}

		for c := i + 1; c < end; c = int(fr.nodes[c].end) {
			child := &fr.nodes[c]
			k0, span :=
				int(grid_of(fr, child).cell[horizontal ? 0 : 1]), int(grid_of(fr, child).cell[horizontal ? 2 : 3])
			if !in_flow(n, child) || k0 + span > count {
				continue
			}

			_, max_c, _ := contributions(child, horizontal)

			space := max_c - f32(span - 1) * gap
			factors: f32
			for s in sizing[k0:][:span] {
				if s.hi.unit == .Fr {
					factors += s.hi.v
				} else {
					space -= s.base
				}
			}

			if factors > 0 {
				fr_size = max(fr_size, space / max(factors, 1))
			}
		}

		for &s in sizing {
			if s.hi.unit == .Fr {
				s.base = max(s.base, fr_size * s.hi.v)
			}
		}
	}

	// justify-content and align-content normal stretch the auto tracks over what is left.
	stretch := horizontal ? n.justify == .Start : !n.align_content_set
	if definite && stretch {
		free := avail - used(gaps)
		autos := 0
		for s in sizing {
			if s.hi.unit == .Auto {
				autos += 1
			}
		}

		if free > 0 && autos > 0 {
			for &s in sizing {
				if s.hi.unit == .Auto {
					s.base += free / f32(autos)
				}
			}
		}
	}

	for s, k in sizing {
		out[k] = s.base
	}
}

grid_total :: proc(sizes: []f32, gap: f32) -> f32 {
	total := f32(max(len(sizes) - 1, 0)) * gap
	for v in sizes {
		total += v
	}
	return total
}

// measure_w of a grid: its max-content and min-content widths, padding excluded.
grid_measure_w :: proc(fr: ^Frame, i: int) -> (max_content, min_content: f32) {
	n := &fr.nodes[i]
	pad_x := n.padding[1] + n.padding[3]
	known := n.w_mode == .Fixed || n.max_w < max(f32)
	avail := max((n.w_mode == .Fixed ? n.w : n.max_w) - pad_x, 0)

	reps := grid_arrange(fr, i, avail, known)
	n = &fr.nodes[i]
	resize(&widths, int(grid_of(fr, n).grid_cols))
	grid_size_tracks(fr, i, true, reps, 0, false, false, widths[:])
	max_content = grid_total(widths[:], n.gap)
	grid_size_tracks(fr, i, true, reps, 0, false, true, widths[:])
	min_content = grid_total(widths[:], n.gap)

	return
}

// resolve_w of a grid `w` wide: sizes its columns, keeps room for its rows in fr.grid, and
// resolves each item to the width of its cells.
grid_resolve_w :: proc(fr: ^Frame, i: int, w: f32) {
	n := &fr.nodes[i]
	gi := grid_of(fr, n)
	inner := max(w - n.padding[1] - n.padding[3], 0)
	reps := grid_arrange(fr, i, inner, true)

	n = &fr.nodes[i]
	cols, rows := int(gi.grid_cols), int(gi.grid_rows)
	gi.grid_first = u32(len(fr.grid))
	resize(&fr.grid, len(fr.grid) + 2 * (cols + rows))
	grid_size_tracks(fr, i, true, reps, inner, true, false, fr.grid[gi.grid_first:][:cols])
	grid_offsets(fr, i, true, inner)

	end := int(n.end)
	for c := i + 1; c < end; c = int(fr.nodes[c].end) {
		child := &fr.nodes[c]
		if !in_flow(n, child) {
			resolve_w(fr, c, absolute_w(child, w))
			n = &fr.nodes[i]
			continue
		}

		_, area := grid_area(fr, n, true, child)
		if child.pct_w > 0 {
			child.w, child.w_mode = child.pct_w * area, .Fixed
		}

		cw: f32
		switch {
		case child.w_mode == .Fill:
			cw = area
		case child.w_mode == .Fixed:
			cw = child.w
		case grid_justify(n, child) == .Stretch && autos_x(child) == 0:
			cw = max(area - margin_x(child), 0)
		case:
			cw = min(child.content_w, max(child.min_content, area - margin_x(child)))
		}

		resolve_w(fr, c, cw)
		n = &fr.nodes[i]
	}
}

// The content height of a grid, padding excluded, from its items' heights.
grid_content_h :: proc(fr: ^Frame, i: int) -> f32 {
	n := &fr.nodes[i]
	gi := grid_of(fr, n)
	rows := int(gi.grid_rows)
	sizes := fr.grid[int(gi.grid_first) + int(gi.grid_cols):][:rows]
	grid_size_tracks(fr, i, false, 0, 0, false, false, sizes)
	return grid_total(sizes, gi.row_gap)
}

// place of a grid's items, inside its content box at (px, py).
grid_place :: proc(fr: ^Frame, i: int, px, py, inner_w, inner_h: f32) {
	n := &fr.nodes[i]
	gi := grid_of(fr, n)
	rows := int(gi.grid_rows)
	sizes := fr.grid[int(gi.grid_first) + int(gi.grid_cols):][:rows]
	grid_size_tracks(fr, i, false, 0, inner_h, true, false, sizes)
	grid_offsets(fr, i, false, inner_h)

	end := int(n.end)
	for c := i + 1; c < end; c = int(fr.nodes[c].end) {
		child := &fr.nodes[c]
		if !in_flow(n, child) {
			continue
		}

		ax, aw := grid_area(fr, n, true, child)
		ay, ah := grid_area(fr, n, false, child)

		if child.pct_h > 0 {
			child.h, child.h_mode = child.pct_h * ah, .Fixed
		}

		a := self_align(n, child)
		ch := cross_h(child, a, ah)
		cx := px + ax + align_in(child, true, grid_justify(n, child), aw, child.box.w)
		cy := py + ay + align_in(child, false, a, ah, ch)

		place(fr, c, cx, cy, ch)
		n = &fr.nodes[i]
	}
}

grid_justify :: #force_inline proc(parent, child: ^Node) -> Align {
	return child.justify_self == .Auto ? parent.justify_items : Align(u8(child.justify_self) - 1)
}

// Track offsets from the content box's start, after justify-content or align-content.
@(private = "file")
grid_offsets :: proc(fr: ^Frame, i: int, horizontal: bool, avail: f32) {
	n := &fr.nodes[i]
	gi := grid_of(fr, n)
	cols, rows := int(gi.grid_cols), int(gi.grid_rows)
	base := int(gi.grid_first)
	sizes := horizontal ? fr.grid[base:][:cols] : fr.grid[base + cols:][:rows]
	offs := horizontal ? fr.grid[base + cols + rows:][:cols] : fr.grid[base + 2 * cols + rows:][:rows]
	gap := horizontal ? n.gap : gi.row_gap

	at, spacing := main_start(
		horizontal ? n.justify : n.align_content,
		avail - grid_total(sizes, gap),
		len(sizes),
		gap,
	)

	for v, k in sizes {
		offs[k] = at
		at += v + spacing
	}
}

// Where an item's cells start on an axis, from the content box, and how long they are.
@(private = "file")
grid_area :: proc(fr: ^Frame, n: ^Node, horizontal: bool, child: ^Node) -> (start, size: f32) {
	gi := grid_of(fr, n)
	cols, rows := int(gi.grid_cols), int(gi.grid_rows)
	base := int(gi.grid_first)
	count := horizontal ? cols : rows
	sizes := horizontal ? fr.grid[base:][:cols] : fr.grid[base + cols:][:rows]
	offs := horizontal ? fr.grid[base + cols + rows:][:cols] : fr.grid[base + 2 * cols + rows:][:rows]
	k := int(grid_of(fr, child).cell[horizontal ? 0 : 1])
	last := min(k + int(grid_of(fr, child).cell[horizontal ? 2 : 3]), count) - 1

	if k >= count || last < k {
		return 0, 0
	}

	return offs[k], offs[last] + sizes[last] - offs[k]
}
