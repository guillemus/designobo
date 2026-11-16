package renderer

import "base:runtime"
import "core:c"
import "core:math"
import "core:strconv"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

// Editing a text node in place, like Figma: the text, caret, selection and IME composition are
// drawn here, while the host (internal/views/scripts/design_text.ts) feeds keys and input from a
// hidden textarea and saves what text_edit_state returns. Each change rewrites the node's text and
// spans, one per run, so the frame lays out again. The server merges runs written alike
// (design.EditText); the saved document draws the same because layout shapes and decorates by
// font and decoration, not by span.
//
// Offsets are bytes of the source text, the text as written. A text-transform draws another text
// (the display) with the same characters, mapped rune by rune.

Text_Case :: enum u8 {
	None,
	Upper,
	Lower,
	Capitalize,
}

// A run of the source text in one format, up to `end`.
Edit_Run :: struct {
	end:    int,
	format: int,
}

// How a run is drawn; family is the fontFamily the format writes, "" if it inherits.
Edit_Format :: struct {
	span:   Span,
	family: string,
}

// Caret geometry of the edited node from its last layout, in node box units and display offsets.
Edit_Stop :: struct {
	off:    int,
	x0, x1: f32,
	rtl:    bool,
}

Edit_Line :: struct {
	y, h, baseline: f32,
	x:              f32, // where an empty line's caret goes
	start, end:     int,
	first, count:   int,
	para_end:       bool, // the paragraph's last line: its end is before a '\n' or the text's end
}

Text_Edit :: struct {
	active:        bool,
	capturing:     bool, // layout_text is laying out the edited node
	id:            [dynamic]u8,
	spanned:       bool,
	tcase:         Text_Case,
	text:          [dynamic]u8,
	runs:          [dynamic]Edit_Run,
	formats:       [dynamic]Edit_Format,
	caret, anchor: int,
	upstream:      bool, // a caret at a soft wrap shows at the end of the line above
	goal_x:        f32,
	has_goal:      bool,
	compose_from:  int, // -1 when not composing
	compose_to:    int,
	caret_on:      bool,
	// Where the last pointer press started and at what granularity a drag extends.
	press_from:    int,
	press_to:      int,
	press_unit:    int,
	stops:         [dynamic]Edit_Stop,
	lines:         [dynamic]Edit_Line,
	display:       [dynamic]u8,
	brks:          [dynamic]u8,
}

CARET_PX :: 1.0

@(private = "file")
te_init :: proc() {
	te := &st.te
	if cap(te.text) > 0 {
		return
	}
	a := st.alloc
	te.id = make([dynamic]u8, 0, 32, a)
	te.text = make([dynamic]u8, 0, 256, a)
	te.runs = make([dynamic]Edit_Run, 0, 8, a)
	te.formats = make([dynamic]Edit_Format, 0, 8, a)
	te.stops = make([dynamic]Edit_Stop, 0, 256, a)
	te.lines = make([dynamic]Edit_Line, 0, 16, a)
	te.display = make([dynamic]u8, 0, 256, a)
	te.brks = make([dynamic]u8, 0, 256, a)
}

te_node :: proc() -> (^Frame, ^Node, bool) {
	if !st.te.active {
		return nil, nil, false
	}
	ref, ok := st.node_ids[string(st.te.id[:])]
	if !ok {
		return nil, nil, false
	}
	fr := &st.frames[ref.frame]
	n := &fr.nodes[ref.node]
	return fr, n, n.kind == .Text
}

// Whether layout_text is laying out the edited node, whose caret geometry it then records.
te_capture_begin :: proc(fr: ^Frame, n: ^Node) {
	te := &st.te
	te.capturing = te.active && str_get(fr, n.id) == string(te.id[:])
	if te.capturing {
		clear(&te.stops)
		clear(&te.lines)
	}
}

te_capture_end :: proc() {
	st.te.capturing = false
}

// One laid out line of the edited node: its items in visual order with their logical offsets,
// then the blanks it hangs past its end, which carets after typed spaces need.
te_capture_line :: proc(
	items: []Line_Item,
	order: []int,
	glyphs: []Shaped_Glyph,
	para_from, para_to: int,
	a, b, trimmed: int,
	rtl: bool,
	top, lh, baseline, dx: f32,
	size, ls: f32,
) {
	te := &st.te
	first := len(te.stops)
	x: f32
	for oi in order {
		it := items[oi]
		if it.cluster >= 0 {
			append(&te.stops, Edit_Stop{it.cluster, x + dx, x + it.adv + dx, it.level & 1 == 1})
		}
		x += it.adv
	}
	if rtl {
		lx: f32
		for c in trimmed ..< b {
			adv := glyph_adv(glyphs, c, size, ls)
			lx -= adv
			append(&te.stops, Edit_Stop{para_from + int(glyphs[c].cluster), lx + dx, lx + adv + dx, true})
		}
	} else {
		for c in trimmed ..< b {
			adv := glyph_adv(glyphs, c, size, ls)
			append(&te.stops, Edit_Stop{para_from + int(glyphs[c].cluster), x + dx, x + adv + dx, false})
			x += adv
		}
	}
	start := a < len(glyphs) ? para_from + int(glyphs[a].cluster) : para_to
	end := b < len(glyphs) ? para_from + int(glyphs[b].cluster) : para_to
	append(
		&te.lines,
		Edit_Line {
			y = top,
			h = lh,
			baseline = baseline,
			x = dx,
			start = start,
			end = end,
			first = first,
			count = len(te.stops) - first,
			para_end = b >= len(glyphs),
		},
	)
}

// Display offset of a source offset: the same number of runes in.
@(private = "file")
to_display :: proc(off: int) -> int {
	te := &st.te
	if te.tcase == .None {
		return off
	}
	runes := utf8.rune_count(string(te.text[:off]))
	disp := string(te.display[:])
	k := 0
	for i in 0 ..< len(disp) {
		if utf8.rune_start(disp[i]) {
			if k == runes {
				return i
			}
			k += 1
		}
	}
	return len(disp)
}

@(private = "file")
to_source :: proc(doff: int) -> int {
	te := &st.te
	if te.tcase == .None {
		return doff
	}
	runes := utf8.rune_count(string(te.display[:min(doff, len(te.display))]))
	src := string(te.text[:])
	k := 0
	for i in 0 ..< len(src) {
		if utf8.rune_start(src[i]) {
			if k == runes {
				return i
			}
			k += 1
		}
	}
	return len(src)
}

// CSS text-transform as the server applies it (design.applyTransform), to one span's text.
@(private = "file")
case_map :: proc(dst: ^[dynamic]u8, s: string, tcase: Text_Case) {
	if tcase == .None {
		append(dst, s)
		return
	}
	prev: rune = -1
	for r in s {
		m := r
		switch tcase {
		case .Upper:
			m = unicode.to_upper(r)
		case .Lower:
			m = unicode.to_lower(r)
		case .Capitalize:
			if prev < 0 || (!unicode.is_letter(prev) && !is_decimal_digit(prev) && prev != '\'') {
				m = unicode.to_title(r)
			}
		case .None:
		}
		buf, n := utf8.encode_rune(m)
		append(dst, ..buf[:n])
		prev = r
	}
}

@(private = "file")
is_decimal_digit :: proc(r: rune) -> bool {
	if r < 0x80 {
		return '0' <= r && r <= '9'
	}
	return unicode.is_decimal(r)
}

@(private = "file")
run_start :: proc(k: int) -> int {
	return k == 0 ? 0 : st.te.runs[k - 1].end
}

// Writes the edited text into the node, as design.EditText would store it.
@(private = "file")
commit :: proc() {
	te := &st.te
	fr, n, ok := te_node()
	if !ok {
		return
	}

	clear(&te.display)
	from := 0
	for r in te.runs {
		case_map(&te.display, string(te.text[from:r.end]), te.tcase)
		from = r.end
	}
	fr.garbage += int(n.text.len + n.source.len)
	n.text = str_put(fr, string(te.display[:]))
	n.source = {}
	if te.tcase != .None && string(te.display[:]) != string(te.text[:]) {
		n.source = str_put(fr, string(te.text[:]))
	}

	if len(te.runs) == 1 {
		if te.spanned {
			f := te.formats[te.runs[0].format]
			n.font, n.fill, n.fill_kind, n.decoration = f.span.font, f.span.color, .Solid, f.span.decoration
			n.features = f.span.features
			if f.family != "" {
				fr.garbage += int(n.family.len)
				n.family = str_put(fr, f.family)
			}
		}
		fr.garbage += int(n.span_count) * size_of(Span)
		n.span_count = 0
	} else {
		if int(n.span_count) < len(te.runs) {
			fr.garbage += int(n.span_count) * size_of(Span)
			n.span_first = u32(len(fr.spans))
			resize(&fr.spans, len(fr.spans) + len(te.runs))
		}
		n.span_count = u32(len(te.runs))
		dstart := 0
		for r, k in te.runs {
			dend := to_display(r.end)
			sp := te.formats[r.format].span
			sp.start, sp.end = u32(dstart), u32(dend)
			fr.spans[int(n.span_first) + k] = sp
			dstart = dend
		}
	}

	if fr.garbage > 64 * 1024 && fr.garbage > len(fr.strings) / 2 {
		compact_frame(fr)
	}
	fr.dirty = true
	st.dirty = true
}

@(private = "file")
sel_range :: proc() -> (int, int) {
	te := &st.te
	return min(te.caret, te.anchor), max(te.caret, te.anchor)
}

// The format typed text takes: the first selected character's, else the one before the caret.
@(private = "file")
format_at :: proc(from, to: int) -> int {
	te := &st.te
	at := from < to ? from : from - 1
	at = max(at, 0)
	for r, k in te.runs {
		if at < r.end || k == len(te.runs) - 1 {
			return r.format
		}
	}
	return 0
}

// Replaces text[from:to] with s in `format`.
@(private = "file")
replace :: proc(from, to: int, s: string, format: int) {
	te := &st.te
	pieces := make([dynamic]Edit_Run, 0, len(te.runs) + 2, context.temp_allocator)
	start := 0
	inserted := false
	for r, k in te.runs {
		a, b := start, r.end
		start = r.end
		keep_before := min(b, from) - a
		if keep_before > 0 {
			append(&pieces, Edit_Run{keep_before, r.format})
		}
		if !inserted && (from < b || k == len(te.runs) - 1) {
			append(&pieces, Edit_Run{len(s), format})
			inserted = true
		}
		keep_after := b - max(a, to)
		if keep_after > 0 {
			append(&pieces, Edit_Run{keep_after, r.format})
		}
	}
	if !inserted {
		append(&pieces, Edit_Run{len(s), format})
	}

	remove_range(&te.text, from, to)
	inject_at(&te.text, from, ..transmute([]u8)s)

	// Typed text joins the run it took its format from, so typing never splits a run.
	clear(&te.runs)
	end := 0
	for p in pieces {
		if p.end == 0 && len(pieces) > 1 {
			continue
		}
		end += p.end
		if k := len(te.runs) - 1; k >= 0 && te.runs[k].format == p.format {
			te.runs[k].end = end
		} else {
			append(&te.runs, Edit_Run{end, p.format})
		}
	}
	if len(te.runs) == 0 {
		append(&te.runs, Edit_Run{0, format})
	}
	te.caret = from + len(s)
	te.anchor = te.caret
	te.has_goal = false
	te.upstream = false
	commit()
}

@(private = "file")
remove_range :: proc(text: ^[dynamic]u8, from, to: int) {
	if to <= from {
		return
	}
	copy(text[from:], text[to:])
	resize(text, len(text) - (to - from))
}

// UAX #29 grapheme or word boundaries of the source text: brks[i] is the break after byte i.
@(private = "file")
breaks :: proc(words: bool) -> []u8 {
	te := &st.te
	resize(&te.brks, len(te.text))
	if len(te.text) > 0 {
		if words {
			set_wordbreaks_utf8(raw_data(te.text), c.size_t(len(te.text)), nil, raw_data(te.brks))
		} else {
			set_graphemebreaks_utf8(raw_data(te.text), c.size_t(len(te.text)), nil, raw_data(te.brks))
		}
	}
	return te.brks[:]
}

@(private = "file")
is_boundary :: proc(brks: []u8, off: int) -> bool {
	return off <= 0 || off >= len(brks) || brks[off - 1] == 0
}

@(private = "file")
next_grapheme :: proc(off: int) -> int {
	brks := breaks(false)
	for i := off + 1; i <= len(brks); i += 1 {
		if is_boundary(brks, i) {
			return i
		}
	}
	return len(brks)
}

@(private = "file")
prev_grapheme :: proc(off: int) -> int {
	brks := breaks(false)
	for i := off - 1; i > 0; i -= 1 {
		if is_boundary(brks, i) {
			return i
		}
	}
	return 0
}

// The word segment [from, to) holding byte `at`, and whether it is a word (letters or digits).
@(private = "file")
segment_at :: proc(at: int) -> (from, to: int, word: bool) {
	te := &st.te
	brks := breaks(true)
	at := clamp(at, 0, max(len(brks) - 1, 0))
	from = at
	for from > 0 && !is_boundary(brks, from) {
		from -= 1
	}
	to = at + 1
	for to < len(brks) && !is_boundary(brks, to) {
		to += 1
	}
	to = min(to, len(brks))
	if from < len(te.text) {
		r, _ := utf8.decode_rune(te.text[from:])
		word = unicode.is_letter(r) || is_decimal_digit(r) || r == '_'
	}
	return
}

@(private = "file")
word_left :: proc(off: int) -> int {
	at := off
	for at > 0 {
		from, _, word := segment_at(at - 1)
		if word {
			return from
		}
		at = from
	}
	return 0
}

@(private = "file")
word_right :: proc(off: int) -> int {
	te := &st.te
	at := off
	for at < len(te.text) {
		_, to, word := segment_at(at)
		if word {
			return to
		}
		at = to
	}
	return len(te.text)
}

@(private = "file")
para_bounds :: proc(off: int) -> (int, int) {
	te := &st.te
	s := string(te.text[:])
	from := strings.last_index_byte(s[:off], '\n') + 1
	to := strings.index_byte(s[off:], '\n')
	return from, to < 0 ? len(s) : off + to
}

// The line a source offset's caret is on.
@(private = "file")
line_of :: proc(off: int) -> int {
	te := &st.te
	if len(te.lines) == 0 {
		return -1
	}
	d := to_display(off)
	found := 0
	for l, i in te.lines {
		if l.start <= d {
			found = i
		}
	}
	if te.upstream && found > 0 {
		prev := te.lines[found - 1]
		if !prev.para_end && prev.end == d {
			return found - 1
		}
	}
	return found
}

// Caret x of display offset d on line l.
@(private = "file")
caret_x :: proc(l: Edit_Line, d: int) -> f32 {
	te := &st.te
	stops := te.stops[l.first:][:l.count]
	if len(stops) == 0 {
		return l.x
	}
	best := -1
	for s, i in stops {
		if s.off == d {
			return s.rtl ? s.x1 : s.x0
		}
		if s.off < d && (best < 0 || s.off > stops[best].off) {
			best = i
		}
	}
	if best < 0 {
		s := stops[0]
		for t in stops {
			if t.off < s.off {
				s = t
			}
		}
		return s.rtl ? s.x1 : s.x0
	}
	s := stops[best]
	next := l.end
	for t in stops {
		if t.off > s.off && t.off < next {
			next = t.off
		}
	}
	if d >= next || next <= s.off {
		return s.rtl ? s.x0 : s.x1
	}
	f := f32(d - s.off) / f32(next - s.off)
	if s.rtl {
		return s.x1 - (s.x1 - s.x0) * f
	}
	return s.x0 + (s.x1 - s.x0) * f
}

// The source offset nearest x on line l.
@(private = "file")
offset_on_line :: proc(l: Edit_Line, x: f32) -> (off: int, upstream: bool) {
	te := &st.te
	stops := te.stops[l.first:][:l.count]
	if len(stops) == 0 {
		return to_source(l.start), false
	}
	next_of :: proc(stops: []Edit_Stop, s: Edit_Stop, end: int) -> int {
		next := end
		for t in stops {
			if t.off > s.off && t.off < next {
				next = t.off
			}
		}
		return next
	}
	left, right := stops[0], stops[0]
	for s in stops {
		if x >= s.x0 && x < s.x1 {
			after := x >= (s.x0 + s.x1) * 0.5
			d := s.off
			if after != s.rtl {
				d = next_of(stops, s, l.end)
			}
			return to_source(d), d == l.end && !l.para_end
		}
		if s.x0 < left.x0 {
			left = s
		}
		if s.x1 > right.x1 {
			right = s
		}
	}
	if x < left.x0 {
		d := left.rtl ? next_of(stops, left, l.end) : left.off
		return to_source(d), d == l.end && !l.para_end
	}
	d := right.rtl ? right.off : next_of(stops, right, l.end)
	return to_source(d), d == l.end && !l.para_end
}

// Node-local point (box units) to source offset.
@(private = "file")
offset_at :: proc(x, y: f32) -> (int, bool) {
	te := &st.te
	if len(te.lines) == 0 {
		return 0, false
	}
	li := len(te.lines) - 1
	for l, i in te.lines {
		if y < l.y + l.h {
			li = i
			break
		}
	}
	return offset_on_line(te.lines[li], x)
}

@(private = "file")
local_point :: proc(sx, sy: f64) -> (f32, f32, bool) {
	fr, n, ok := te_node()
	if !ok {
		return 0, 0, false
	}
	wx := st.cam.x + sx / st.cam.zoom
	wy := st.cam.y + sy / st.cam.zoom
	inv, invertible := xform_inverse(n.xf)
	if !invertible {
		return 0, 0, false
	}
	p := xform_point(inv, f32(wx - fr.x), f32(wy - fr.y))
	return p.x - n.box.x, p.y - n.box.y, true
}

@(private = "file")
prepare_geometry :: proc() -> bool {
	layout_dirty_frames()
	_, _, ok := te_node()
	return ok && len(st.te.lines) > 0
}

Te_Move :: enum i32 {
	Left,
	Right,
	Up,
	Down,
	Word_Left,
	Word_Right,
	Line_Start,
	Line_End,
	Text_Start,
	Text_End,
	Para_Start,
	Para_End,
}

@(private = "file")
move_target :: proc(op: Te_Move, from: int) -> (to: int, upstream: bool) {
	te := &st.te
	switch op {
	case .Left:
		return prev_grapheme(from), false
	case .Right:
		return next_grapheme(from), false
	case .Word_Left:
		return word_left(from), false
	case .Word_Right:
		return word_right(from), false
	case .Text_Start:
		return 0, false
	case .Text_End:
		return len(te.text), false
	case .Para_Start:
		a, _ := para_bounds(from)
		if a == from && from > 0 {
			a, _ = para_bounds(from - 1)
		}
		return a, false
	case .Para_End:
		_, b := para_bounds(from)
		if b == from && from < len(te.text) {
			_, b = para_bounds(from + 1)
		}
		return b, false
	case .Line_Start, .Line_End, .Up, .Down:
		if !prepare_geometry() {
			return from, false
		}
		li := line_of(from)
		l := te.lines[li]
		#partial switch op {
		case .Line_Start:
			return to_source(l.start), false
		case .Line_End:
			return to_source(l.end), !l.para_end
		}
		if !te.has_goal {
			te.goal_x = caret_x(l, to_display(from))
			te.has_goal = true
		}
		target := li - 1 if op == .Up else li + 1
		if target < 0 {
			return 0, false
		}
		if target >= len(te.lines) {
			return len(te.text), false
		}
		return offset_on_line(te.lines[target], te.goal_x)
	}
	return from, false
}

@(private = "file")
end_compose :: proc() {
	st.te.compose_from, st.te.compose_to = -1, -1
}

// Result bits for the host: the text changed (save it), and something to draw changed.
TE_TEXT :: 1
TE_VIEW :: 2

@(private = "file")
moved :: proc() -> i32 {
	st.te.caret_on = true
	st.dirty = true
	return TE_VIEW
}

@(private = "file")
changed :: proc() -> i32 {
	st.te.caret_on = true
	return TE_TEXT | TE_VIEW
}

// Starts editing text node `id`. desc: the text-transform ("", uppercase, lowercase,
// capitalize), then one line per span with the fontFamily it writes (design_text.ts begin).
text_edit_begin :: proc "c" (id: [^]u8, id_len: i32, desc: [^]u8, desc_len: i32) -> b32 {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	te_init()
	te := &st.te
	text_edit_stop()

	clear(&te.id)
	append(&te.id, string(id[:id_len]))
	te.active = true
	fr, n, ok := te_node()
	if !ok {
		te.active = false
		return false
	}

	lines := strings.split(string(desc[:desc_len]), "\n", context.temp_allocator)
	te.tcase = .None
	if len(lines) > 0 {
		switch lines[0] {
		case "uppercase":
			te.tcase = .Upper
		case "lowercase":
			te.tcase = .Lower
		case "capitalize":
			te.tcase = .Capitalize
		}
	}

	display := str_get(fr, n.text)
	source := n.source.len > 0 ? str_get(fr, n.source) : display
	clear(&te.text)
	append(&te.text, source)
	clear(&te.runs)
	clear(&te.formats)
	te.spanned = n.span_count > 0
	if !te.spanned {
		append(
			&te.formats,
			Edit_Format{span = Span{font = n.font, decoration = n.decoration, color = n.fill, features = n.features}},
		)
		append(&te.runs, Edit_Run{len(source), 0})
	} else {
		// Span ends are display offsets; the source has as many runes before each.
		src_at := 0
		disp_at := 0
		for sp, k in fr.spans[n.span_first:][:n.span_count] {
			f := Edit_Format {
				span = sp,
			}
			if k + 1 < len(lines) {
				f.family = strings.clone(lines[k + 1], st.alloc)
			}
			append(&te.formats, f)
			runes := utf8.rune_count(display[disp_at:int(sp.end)])
			disp_at = int(sp.end)
			for runes > 0 && src_at < len(source) {
				_, size := utf8.decode_rune(source[src_at:])
				src_at += size
				runes -= 1
			}
			append(&te.runs, Edit_Run{src_at, k})
		}
		te.runs[len(te.runs) - 1].end = len(source)
	}

	te.caret, te.anchor = len(te.text), len(te.text)
	te.has_goal, te.upstream = false, false
	te.caret_on = true
	end_compose()
	clear(&te.display)
	case_map(&te.display, display, .None)
	// Lays the node out again so its caret geometry is captured.
	fr.dirty = true
	st.dirty = true
	return true
}

// The edited node's frame was put again from a newer document: the node takes the edited text
// back. False when the node is gone.
text_edit_refresh :: proc "c" () -> b32 {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	if _, _, ok := te_node(); !ok {
		return false
	}
	commit()
	return true
}

// Ends editing; the node keeps what was typed.
text_edit_end :: proc "c" () {
	context = runtime.default_context()
	text_edit_stop()
}

text_edit_stop :: proc() {
	te := &st.te
	if !te.active {
		return
	}
	te.active = false
	for f in te.formats {
		delete(f.family, st.alloc)
	}
	clear(&te.formats)
	clear(&te.stops)
	clear(&te.lines)
	st.dirty = true
}

// Writes the source text and its runs at editor_out(): a header line "end\tformat,..." and the
// text after it. Returns the byte length.
text_edit_state :: proc "c" () -> i32 {
	context = runtime.default_context()
	te := &st.te
	out := &st.ed.out
	clear(out)
	buf: [32]u8
	for r, k in te.runs {
		if k > 0 {
			append(out, ',')
		}
		append(out, strconv.write_int(buf[:], i64(r.end), 10))
		append(out, '\t')
		append(out, strconv.write_int(buf[:], i64(r.format), 10))
	}
	append(out, '\n')
	append(out, ..te.text[:])
	return i32(len(out))
}

// The selected source text at editor_out(); returns its length.
text_edit_selection :: proc "c" () -> i32 {
	context = runtime.default_context()
	a, b := sel_range()
	clear(&st.ed.out)
	append(&st.ed.out, ..st.te.text[a:b])
	return i32(len(st.ed.out))
}

// Inserts text at the caret, replacing the selection (typing, paste, Enter).
text_edit_insert :: proc "c" (s: [^]u8, n: i32) -> i32 {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	te := &st.te
	if !te.active {
		return 0
	}
	text := string(s[:n])
	from, to := sel_range()
	if text == "" && from == to {
		return 0
	}
	end_compose()
	replace(from, to, text, format_at(from, to))
	return changed()
}

Te_Delete :: enum i32 {
	Back,
	Forward,
	Word_Back,
	Word_Forward,
	Line_Back,
	Line_Forward,
}

text_edit_delete :: proc "c" (op: Te_Delete) -> i32 {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	te := &st.te
	if !te.active {
		return 0
	}
	from, to := sel_range()
	if from == to {
		switch op {
		case .Back:
			from = prev_grapheme(to)
		case .Forward:
			to = next_grapheme(from)
		case .Word_Back:
			from = word_left(to)
		case .Word_Forward:
			to = word_right(from)
		case .Line_Back:
			from, _ = move_target(.Line_Start, to)
			if from == to {
				from = prev_grapheme(to)
			}
		case .Line_Forward:
			to, _ = move_target(.Line_End, from)
			if from == to {
				to = next_grapheme(from)
			}
		}
	}
	if from == to {
		return 0
	}
	end_compose()
	replace(from, to, "", format_at(from, to))
	return changed()
}

text_edit_move :: proc "c" (op: Te_Move, extend: b32) -> i32 {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	te := &st.te
	if !te.active {
		return 0
	}
	from, to := sel_range()
	vertical := op == .Up || op == .Down
	if !vertical {
		te.has_goal = false
	}
	if !extend && from != to && (op == .Left || op == .Right) {
		te.caret = op == .Left ? from : to
		te.anchor = te.caret
		te.upstream = false
		return moved()
	}
	target, upstream := move_target(op, te.caret)
	te.caret = target
	te.upstream = upstream
	if !extend {
		te.anchor = target
	}
	return moved()
}

text_edit_select_all :: proc "c" () -> i32 {
	context = runtime.default_context()
	te := &st.te
	if !te.active {
		return 0
	}
	te.anchor, te.caret = 0, len(te.text)
	te.has_goal, te.upstream = false, false
	return moved()
}

// A press (clicks 1 to 3: caret, word, paragraph) or, with clicks 0, a drag from the last press,
// at (sx, sy) CSS px. extend: Shift held.
text_edit_pointer :: proc "c" (sx, sy: f32, clicks: i32, extend: b32) -> i32 {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	te := &st.te
	if !prepare_geometry() {
		return 0
	}
	x, y, _ := local_point(f64(sx), f64(sy))
	off, upstream := offset_at(x, y)
	te.has_goal = false
	end_compose()

	clicks := int(clicks)
	unit := clicks if clicks > 0 else te.press_unit
	from, to := off, off
	switch unit {
	case 2:
		at := off
		if at >= len(te.text) && at > 0 {
			at -= 1
		}
		from, to, _ = segment_at(at)
	case 3:
		from, to = para_bounds(off)
	}

	if clicks > 0 && !extend {
		te.press_from, te.press_to, te.press_unit = from, to, clicks
		te.anchor, te.caret = from, to
		te.upstream = upstream && from == to
		return moved()
	}
	if clicks > 0 {
		te.press_from, te.press_to, te.press_unit = te.anchor, te.anchor, clicks
	}
	// Dragging extends from the pressed unit to the unit under the pointer.
	if from < te.press_from {
		te.anchor, te.caret = te.press_to, from
	} else {
		te.anchor, te.caret = te.press_from, to
	}
	te.upstream = upstream && from == to
	return moved()
}

// IME composition: the composing text replaces the previous composition (or the selection when
// it starts) and is drawn underlined until text_edit_compose_end.
text_edit_compose :: proc "c" (s: [^]u8, n: i32) -> i32 {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	te := &st.te
	if !te.active {
		return 0
	}
	text := string(s[:n])
	from, to := sel_range()
	if te.compose_from >= 0 {
		from, to = te.compose_from, te.compose_to
	}
	format := format_at(from, to)
	replace(from, to, text, format)
	te.compose_from, te.compose_to = from, from + len(text)
	if len(text) == 0 {
		end_compose()
	}
	return changed()
}

text_edit_compose_end :: proc "c" (s: [^]u8, n: i32) -> i32 {
	context = runtime.default_context()
	defer free_all(context.temp_allocator)
	te := &st.te
	if !te.active {
		return 0
	}
	text := string(s[:n])
	if te.compose_from < 0 {
		if text == "" {
			return 0
		}
		from, to := sel_range()
		replace(from, to, text, format_at(from, to))
		return changed()
	}
	from, to := te.compose_from, te.compose_to
	end_compose()
	replace(from, to, text, format_at(from, to))
	return changed()
}

text_edit_blink :: proc "c" (on: b32) {
	st.te.caret_on = bool(on)
	st.dirty = true
}

// The caret in CSS px relative to the canvas: out = {x, y, height, composing}. False when not
// editing.
text_edit_caret :: proc "c" (out: ^[4]f32) -> b32 {
	context = runtime.default_context()
	te := &st.te
	if !prepare_geometry() {
		return false
	}
	fr, n, _ := te_node()
	l := te.lines[line_of(te.caret)]
	x := caret_x(l, to_display(te.caret))
	z := st.cam.zoom
	top := xform_point(n.xf, n.box.x + x, n.box.y + l.y)
	bottom := xform_point(n.xf, n.box.x + x, n.box.y + l.y + l.h)
	out^ = {
		f32((fr.x + f64(top.x) - st.cam.x) * z),
		f32((fr.y + f64(top.y) - st.cam.y) * z),
		f32(f64(math.sqrt((bottom.x - top.x) * (bottom.x - top.x) + (bottom.y - top.y) * (bottom.y - top.y))) * z),
		te.compose_from >= 0 ? 1 : 0,
	}
	return true
}

// Selection, composition underline and caret over the edited node.
draw_text_edit :: proc() {
	te := &st.te
	fr, n, ok := te_node()
	if !ok || len(te.lines) == 0 {
		return
	}
	box, sc := node_overlay(fr, n)
	defer st.batch.space = DEVICE_SPACE
	d := st.dpr

	from, to := sel_range()
	if from != to {
		a, b := to_display(from), to_display(to)
		for l in te.lines {
			for s in te.stops[l.first:][:l.count] {
				if s.off >= a && s.off < b {
					fill_rect(
						{box.x + s.x0 * sc, box.y + l.y * sc, (s.x1 - s.x0) * sc, l.h * sc},
						with_alpha(SELECT_COLOR, 0.3),
					)
				}
			}
			// A selected line break shows as a sliver past the line's end, like Figma.
			if l.para_end && b > l.end && a <= l.end && l.end < len(te.display) {
				x := l.x
				for s in te.stops[l.first:][:l.count] {
					x = max(x, s.x1)
				}
				w := n.font_size * 0.3
				fill_rect({box.x + x * sc, box.y + l.y * sc, w * sc, l.h * sc}, with_alpha(SELECT_COLOR, 0.3))
			}
		}
	}

	if te.compose_from >= 0 && te.compose_to > te.compose_from {
		a, b := to_display(te.compose_from), to_display(te.compose_to)
		for l in te.lines {
			for s in te.stops[l.first:][:l.count] {
				if s.off >= a && s.off < b {
					y := box.y + (l.baseline + n.font_size * 0.15) * sc
					fill_rect({box.x + s.x0 * sc, y, (s.x1 - s.x0) * sc, max(d, sc)}, n.fill)
				}
			}
		}
	}

	if from == to && te.caret_on {
		l := te.lines[line_of(te.caret)]
		x := caret_x(l, to_display(te.caret))
		w := max(d * CARET_PX, 1)
		color := te.formats[format_at(te.caret, te.caret)].span.color
		color.a = 255
		// Kept clear of the selection outline on the box's left edge.
		cx := max(box.x + x * sc - w * 0.5, box.x + d)
		fill_rect({cx, box.y + l.y * sc, w, l.h * sc}, color)
	}
}

// Whether (sx, sy) CSS px falls on the edited text's box, a few px around it included.
text_edit_contains :: proc(sx, sy: f64) -> bool {
	_, n, ok := te_node()
	if !ok || !st.te.active {
		return false
	}
	x, y, inv := local_point(sx, sy)
	slop := f32(4 / st.cam.zoom)
	return inv && x >= -slop && y >= -slop && x <= n.box.w + slop && y <= n.box.h + slop
}
