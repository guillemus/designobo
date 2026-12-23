package renderer

import "app:arena"
import "base:runtime"
import "core:c"
import "core:mem/virtual"
import "core:strconv"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"
import "libs:dui"
import "libs:dui/libs/unibreak"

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
	offset: int,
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
	text_case:     Text_Case,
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
	breaks:        [dynamic]u8,
	families:      virtual.Arena,
}

CARET_PX :: 1.0

@(private = "file")
COMPACT_MIN_GARBAGE :: 64 * 1024

@(private = "file")
EDIT_HIT_SLOP_PX :: 4

@(private = "file")
text_edit_init :: proc() {
	edit := &state.text_edit
	if cap(edit.text) > 0 do return

	allocator := state.allocator
	edit.id = make([dynamic]u8, 0, 32, allocator)
	edit.text = make([dynamic]u8, 0, 256, allocator)
	edit.runs = make([dynamic]Edit_Run, 0, 8, allocator)
	edit.formats = make([dynamic]Edit_Format, 0, 8, allocator)
	edit.stops = make([dynamic]Edit_Stop, 0, 256, allocator)
	edit.lines = make([dynamic]Edit_Line, 0, 16, allocator)
	edit.display = make([dynamic]u8, 0, 256, allocator)
	edit.breaks = make([dynamic]u8, 0, 256, allocator)
}

text_edit_node :: proc() -> (^Frame, ^Node, bool) {
	if !state.text_edit.active do return nil, nil, false

	ref, ok := node_ref(string(state.text_edit.id[:]))
	if !ok do return nil, nil, false

	frame := &state.frames[ref.frame]
	node := &frame.nodes[ref.node]
	return frame, node, node.kind == .Text
}

// Whether layout_text is laying out the edited node, whose caret geometry it then records.
text_edit_capture_begin :: proc() {
	edit := &state.text_edit
	edit.capturing = true
	clear(&edit.stops)
	clear(&edit.lines)
}

// text_edit_has reports the node being typed in. A frame maker lays out none (put_made).
text_edit_has :: proc(frame: ^Frame, node: ^Node) -> bool {
	if frame_maker != nil || !state.text_edit.active do return false

	return str_get(frame, node.id) == string(state.text_edit.id[:])
}

// One laid out line of the edited node: its items in visual order with their logical offsets,
// then the blanks it hangs past its end, which carets after typed spaces need.
text_edit_capture_line :: proc(
	items: []Line_Item,
	order: []int,
	glyphs: []Shaped_Glyph,
	para_from, para_to: int,
	line_from, line_to, trimmed_to: int,
	rtl: bool,
	top, line_h, baseline, shift_x: f32,
	size, letter_spacing, word_spacing: f32,
) {
	edit := &state.text_edit
	first_stop := len(edit.stops)

	x: f32
	for item_idx in order {
		item := items[item_idx]
		if item.cluster >= 0 {
			item_rtl := item.level & 1 == 1
			stop := Edit_Stop{item.cluster, x + shift_x, x + item.advance + shift_x, item_rtl}
			append(&edit.stops, stop)
		}

		x += item.advance
	}

	if rtl {
		hang_x: f32
		for i in trimmed_to ..< line_to {
			advance := glyph_adv(glyphs, i, size, letter_spacing, word_spacing)
			hang_x -= advance
			offset := para_from + int(glyphs[i].cluster)
			stop := Edit_Stop{offset, hang_x + shift_x, hang_x + advance + shift_x, true}
			append(&edit.stops, stop)
		}
	} else {
		for i in trimmed_to ..< line_to {
			advance := glyph_adv(glyphs, i, size, letter_spacing, word_spacing)
			offset := para_from + int(glyphs[i].cluster)
			stop := Edit_Stop{offset, x + shift_x, x + advance + shift_x, false}
			append(&edit.stops, stop)
			x += advance
		}
	}

	start := para_to
	if line_from < len(glyphs) {
		start = para_from + int(glyphs[line_from].cluster)
	}

	end := para_to
	if line_to < len(glyphs) {
		end = para_from + int(glyphs[line_to].cluster)
	}

	line := Edit_Line {
		y        = top,
		h        = line_h,
		baseline = baseline,
		x        = shift_x,
		start    = start,
		end      = end,
		first    = first_stop,
		count    = len(edit.stops) - first_stop,
		para_end = line_to >= len(glyphs),
	}
	append(&edit.lines, line)
}

// Display offset of a source offset: the same number of runes in.
@(private = "file")
to_display :: proc(source_offset: int) -> int {
	edit := &state.text_edit
	if edit.text_case == .None do return source_offset

	runes_before := utf8.rune_count(string(edit.text[:source_offset]))
	display := string(edit.display[:])

	runes_seen := 0
	for i in 0 ..< len(display) {
		if utf8.rune_start(display[i]) {
			if runes_seen == runes_before do return i

			runes_seen += 1
		}
	}

	return len(display)
}

@(private = "file")
to_source :: proc(display_offset: int) -> int {
	edit := &state.text_edit
	if edit.text_case == .None do return display_offset

	display_before := edit.display[:min(display_offset, len(edit.display))]
	runes_before := utf8.rune_count(string(display_before))
	source := string(edit.text[:])

	runes_seen := 0
	for i in 0 ..< len(source) {
		if utf8.rune_start(source[i]) {
			if runes_seen == runes_before do return i

			runes_seen += 1
		}
	}

	return len(source)
}

// CSS text-transform as the server applies it (design.applyTransform), to one span's text.
@(private = "file")
case_map :: proc(dst: ^[dynamic]u8, text: string, text_case: Text_Case) {
	if text_case == .None {
		append(dst, text)
		return
	}

	previous: rune = -1
	for char in text {
		mapped := char
		switch text_case {
		case .Upper:
			mapped = unicode.to_upper(char)
		case .Lower:
			mapped = unicode.to_lower(char)
		case .Capitalize:
			follows_word :=
				previous >= 0 &&
				(unicode.is_letter(previous) || is_decimal_digit(previous) || previous == '\'')
			if !follows_word do mapped = unicode.to_title(char)
		case .None:
		}

		encoded, encoded_len := utf8.encode_rune(mapped)
		append(dst, ..encoded[:encoded_len])
		previous = char
	}
}

@(private = "file")
is_decimal_digit :: proc(char: rune) -> bool {
	if char < 0x80 {
		return '0' <= char && char <= '9'
	}

	return unicode.is_decimal(char)
}

// Writes the edited text into the node, as design.EditText would store it.
@(private = "file")
commit :: proc() {
	edit := &state.text_edit
	frame, node, ok := text_edit_node()
	if !ok do return

	text_info := text_of(frame, node)

	clear(&edit.display)
	from := 0
	for run in edit.runs {
		case_map(&edit.display, string(edit.text[from:run.end]), edit.text_case)
		from = run.end
	}

	frame.garbage += int(text_info.text.len + text_info.source.len)
	text_info.text = str_put(frame, string(edit.display[:]))
	text_info.source = {}

	display_text := string(edit.display[:])
	source_text := string(edit.text[:])
	if edit.text_case != .None && display_text != source_text {
		text_info.source = str_put(frame, source_text)
	}

	if len(edit.runs) == 1 {
		if edit.spanned {
			format := edit.formats[edit.runs[0].format]
			text_info.font = format.span.font
			node.fill = format.span.color
			node.fill_kind = .Solid
			text_info.decoration = format.span.decoration
			text_info.features = format.span.features
			if format.family != "" {
				frame.garbage += int(text_info.family.len)
				text_info.family = str_put(frame, format.family)
			}
		}

		frame.garbage += int(text_info.span_count) * size_of(Span)
		text_info.span_count = 0
	} else {
		if int(text_info.span_count) < len(edit.runs) {
			frame.garbage += int(text_info.span_count) * size_of(Span)
			text_info.span_first = u32(len(frame.spans))
			resize(&frame.spans, len(frame.spans) + len(edit.runs))
		}

		text_info.span_count = u32(len(edit.runs))

		display_start := 0
		for run, i in edit.runs {
			display_end := to_display(run.end)
			span := edit.formats[run.format].span
			span.start = u32(display_start)
			span.end = u32(display_end)
			frame.spans[int(text_info.span_first) + i] = span
			display_start = display_end
		}
	}

	if frame.garbage > COMPACT_MIN_GARBAGE && frame.garbage > len(frame.strings) / 2 {
		compact_frame(frame)
	}

	frame.dirty = true
	scene_moved()
}

@(private = "file")
selection_range :: proc() -> (int, int) {
	edit := &state.text_edit
	return min(edit.caret, edit.anchor), max(edit.caret, edit.anchor)
}

// The format typed text takes: the first selected character's, else the one before the caret.
@(private = "file")
format_at :: proc(from, to: int) -> int {
	edit := &state.text_edit
	at := from - 1
	if from < to do at = from

	at = max(at, 0)

	last_run := len(edit.runs) - 1
	for run, i in edit.runs {
		if at < run.end || i == last_run {
			return run.format
		}
	}

	return 0
}

// Replaces text[from:to] with text in `format`.
@(private = "file")
replace :: proc(from, to: int, text: string, format: int) {
	edit := &state.text_edit
	replace_runs(from, to, len(text), format)
	dui.buf_replace(&edit.text, from, to, text)

	edit.caret = from + len(text)
	edit.anchor = edit.caret
	edit.has_goal = false
	edit.upstream = false
	commit()
}

// The runs after text[from:to] is replaced by `inserted` bytes in `format`.
@(private = "file")
replace_runs :: proc(from, to, inserted: int, format: int) {
	edit := &state.text_edit
	pieces := make([dynamic]Edit_Run, 0, len(edit.runs) + 2, context.temp_allocator)

	start := 0
	placed := false
	last_run := len(edit.runs) - 1

	for run, i in edit.runs {
		run_start := start
		run_end := run.end
		start = run.end
		keep_before := min(run_end, from) - run_start

		if keep_before > 0 {
			append(&pieces, Edit_Run{keep_before, run.format})
		}

		if !placed && (from < run_end || i == last_run) {
			append(&pieces, Edit_Run{inserted, format})
			placed = true
		}

		keep_after := run_end - max(run_start, to)
		if keep_after > 0 {
			append(&pieces, Edit_Run{keep_after, run.format})
		}
	}

	if !placed {
		append(&pieces, Edit_Run{inserted, format})
	}

	// Typed text joins the run it took its format from, so typing never splits a run.
	clear(&edit.runs)
	end := 0
	for piece in pieces {
		if piece.end == 0 && len(pieces) > 1 {
			continue
		}

		end += piece.end
		previous_run := len(edit.runs) - 1
		if previous_run >= 0 && edit.runs[previous_run].format == piece.format {
			edit.runs[previous_run].end = end
		} else {
			append(&edit.runs, Edit_Run{end, piece.format})
		}
	}

	if len(edit.runs) == 0 {
		append(&edit.runs, Edit_Run{0, format})
	}
}

// UAX #29 grapheme or word boundaries of the source text: break_flags[i] is the break after byte i.
@(private = "file")
breaks :: proc(words: bool) -> []u8 {
	edit := &state.text_edit
	resize(&edit.breaks, len(edit.text))

	text_len := c.size_t(len(edit.text))
	if text_len > 0 {
		if words {
			unibreak.set_wordbreaks_utf8(raw_data(edit.text), text_len, nil, raw_data(edit.breaks))
		} else {
			unibreak.set_graphemebreaks_utf8(
				raw_data(edit.text),
				text_len,
				nil,
				raw_data(edit.breaks),
			)
		}
	}

	return edit.breaks[:]
}

@(private = "file")
is_boundary :: proc(break_flags: []u8, offset: int) -> bool {
	return offset <= 0 || offset >= len(break_flags) || break_flags[offset - 1] == 0
}

@(private = "file")
next_grapheme :: proc(offset: int) -> int {
	break_flags := breaks(false)

	for i := offset + 1; i <= len(break_flags); i += 1 {
		if is_boundary(break_flags, i) do return i
	}

	return len(break_flags)
}

@(private = "file")
prev_grapheme :: proc(offset: int) -> int {
	break_flags := breaks(false)

	for i := offset - 1; i > 0; i -= 1 {
		if is_boundary(break_flags, i) do return i
	}

	return 0
}

// The word segment [from, to) holding byte `at`, and whether it is a word (letters or digits).
@(private = "file")
segment_at :: proc(at: int) -> (from, to: int, word: bool) {
	edit := &state.text_edit
	break_flags := breaks(true)
	at := clamp(at, 0, max(len(break_flags) - 1, 0))

	from = at
	for from > 0 && !is_boundary(break_flags, from) {
		from -= 1
	}

	to = at + 1
	for to < len(break_flags) && !is_boundary(break_flags, to) {
		to += 1
	}

	to = min(to, len(break_flags))

	if from < len(edit.text) {
		first_char, _ := utf8.decode_rune(edit.text[from:])
		word = unicode.is_letter(first_char) || is_decimal_digit(first_char) || first_char == '_'
	}

	return from, to, word
}

@(private = "file")
word_left :: proc(offset: int) -> int {
	at := offset

	for at > 0 {
		from, _, word := segment_at(at - 1)
		if word do return from

		at = from
	}

	return 0
}

@(private = "file")
word_right :: proc(offset: int) -> int {
	edit := &state.text_edit
	at := offset

	for at < len(edit.text) {
		_, to, word := segment_at(at)
		if word do return to

		at = to
	}

	return len(edit.text)
}

@(private = "file")
para_bounds :: proc(offset: int) -> (int, int) {
	text := string(state.text_edit.text[:])
	return dui.para_start(text, offset), dui.para_end(text, offset)
}

// The line a source offset's caret is on.
@(private = "file")
line_of :: proc(offset: int) -> int {
	edit := &state.text_edit
	if len(edit.lines) == 0 do return -1

	display_offset := to_display(offset)
	found := 0

	for line, i in edit.lines {
		if line.start <= display_offset do found = i
	}

	if edit.upstream && found > 0 {
		previous_line := edit.lines[found - 1]
		if !previous_line.para_end && previous_line.end == display_offset {
			return found - 1
		}
	}

	return found
}

// Where a caret before the stop's character goes: its left edge, or its right one when RTL.
@(private = "file")
stop_leading_x :: proc(stop: Edit_Stop) -> f32 {
	if stop.rtl do return stop.x1

	return stop.x0
}

@(private = "file")
stop_trailing_x :: proc(stop: Edit_Stop) -> f32 {
	if stop.rtl do return stop.x0

	return stop.x1
}

// Caret x of display_offset on the line.
@(private = "file")
caret_x :: proc(line: Edit_Line, display_offset: int) -> f32 {
	edit := &state.text_edit
	stops := edit.stops[line.first:][:line.count]

	if len(stops) == 0 do return line.x

	best_idx := -1
	for stop, i in stops {
		if stop.offset == display_offset do return stop_leading_x(stop)

		if stop.offset < display_offset && (best_idx < 0 || stop.offset > stops[best_idx].offset) {
			best_idx = i
		}
	}

	if best_idx < 0 {
		first_stop := stops[0]
		for other in stops {
			if other.offset < first_stop.offset {
				first_stop = other
			}
		}

		return stop_leading_x(first_stop)
	}

	best := stops[best_idx]
	next := line.end

	for other in stops {
		if other.offset > best.offset && other.offset < next {
			next = other.offset
		}
	}

	if display_offset >= next || next <= best.offset {
		return stop_trailing_x(best)
	}

	fraction := f32(display_offset - best.offset) / f32(next - best.offset)
	if best.rtl {
		return best.x1 - (best.x1 - best.x0) * fraction
	}

	return best.x0 + (best.x1 - best.x0) * fraction
}

// The source offset nearest x on the line.
@(private = "file")
offset_on_line :: proc(line: Edit_Line, x: f32) -> (offset: int, upstream: bool) {
	edit := &state.text_edit
	stops := edit.stops[line.first:][:line.count]
	if len(stops) == 0 do return to_source(line.start), false

	next_offset :: proc(stops: []Edit_Stop, stop: Edit_Stop, end: int) -> int {
		next := end
		for other in stops {
			if other.offset > stop.offset && other.offset < next {
				next = other.offset
			}
		}

		return next
	}

	leftmost := stops[0]
	rightmost := stops[0]
	for stop in stops {
		if x >= stop.x0 && x < stop.x1 {
			after_middle := x >= (stop.x0 + stop.x1) * 0.5
			display_offset := stop.offset
			if after_middle != stop.rtl {
				display_offset = next_offset(stops, stop, line.end)
			}

			at_soft_wrap := display_offset == line.end && !line.para_end
			return to_source(display_offset), at_soft_wrap
		}

		if stop.x0 < leftmost.x0 {
			leftmost = stop
		}

		if stop.x1 > rightmost.x1 {
			rightmost = stop
		}
	}

	if x < leftmost.x0 {
		display_offset := leftmost.offset
		if leftmost.rtl {
			display_offset = next_offset(stops, leftmost, line.end)
		}

		at_soft_wrap := display_offset == line.end && !line.para_end
		return to_source(display_offset), at_soft_wrap
	}

	display_offset := rightmost.offset
	if !rightmost.rtl {
		display_offset = next_offset(stops, rightmost, line.end)
	}

	at_soft_wrap := display_offset == line.end && !line.para_end
	return to_source(display_offset), at_soft_wrap
}

// Node-local point (box units) to source offset.
@(private = "file")
offset_at :: proc(x, y: f32) -> (int, bool) {
	edit := &state.text_edit
	if len(edit.lines) == 0 do return 0, false

	line_idx := len(edit.lines) - 1
	for line, i in edit.lines {
		if y < line.y + line.h {
			line_idx = i
			break
		}
	}

	return offset_on_line(edit.lines[line_idx], x)
}

@(private = "file")
local_point :: proc(css_x, css_y: f64) -> (f32, f32, bool) {
	frame, node, ok := text_edit_node()
	if !ok do return 0, 0, false

	world_x := state.camera.x + css_x / state.camera.zoom
	world_y := state.camera.y + css_y / state.camera.zoom
	inverse, invertible := xform_inverse(node.xform)
	if !invertible do return 0, 0, false

	frame_point := xform_point(inverse, f32(world_x - frame.x), f32(world_y - frame.y))
	return frame_point.x - node.box.x, frame_point.y - node.box.y, true
}

@(private = "file")
prepare_geometry :: proc() -> bool {
	layout_dirty_frames()
	_, _, ok := text_edit_node()
	return ok && len(state.text_edit.lines) > 0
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
	edit := &state.text_edit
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
		return len(edit.text), false

	case .Para_Start:
		para_start, _ := para_bounds(from)
		if para_start == from && from > 0 {
			para_start, _ = para_bounds(from - 1)
		}

		return para_start, false

	case .Para_End:
		_, para_end := para_bounds(from)
		if para_end == from && from < len(edit.text) {
			_, para_end = para_bounds(from + 1)
		}

		return para_end, false

	case .Line_Start, .Line_End, .Up, .Down:
		if !prepare_geometry() do return from, false

		line_idx := line_of(from)
		line := edit.lines[line_idx]

		#partial switch op {
		case .Line_Start:
			return to_source(line.start), false
		case .Line_End:
			return to_source(line.end), !line.para_end
		}

		if !edit.has_goal {
			edit.goal_x = caret_x(line, to_display(from))
			edit.has_goal = true
		}

		target := line_idx + 1
		if op == .Up do target = line_idx - 1

		if target < 0 do return 0, false

		if target >= len(edit.lines) {
			return len(edit.text), false
		}

		return offset_on_line(edit.lines[target], edit.goal_x)
	}

	return from, false
}

@(private = "file")
end_compose :: proc() {
	state.text_edit.compose_from = -1
	state.text_edit.compose_to = -1
}

// Result bits for the host: the text changed (save it), and something to draw changed.
TE_TEXT :: 1
TE_VIEW :: 2

@(private = "file")
moved :: proc() -> i32 {
	state.text_edit.caret_on = true
	scene_moved()
	return TE_VIEW
}

@(private = "file")
changed :: proc() -> i32 {
	state.text_edit.caret_on = true
	return TE_TEXT | TE_VIEW
}

// Starts editing text node `id`. desc: the text-transform ("", uppercase, lowercase,
// capitalize), then one line per span with the fontFamily it writes (design_text.ts begin).
text_edit_begin :: proc "c" (id: [^]u8, id_len: i32, desc: [^]u8, desc_len: i32) -> b32 {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	text_edit_init()
	edit := &state.text_edit
	text_edit_stop()

	clear(&edit.id)
	append(&edit.id, string(id[:id_len]))
	edit.active = true
	frame, node, ok := text_edit_node()
	if !ok {
		edit.active = false
		return false
	}

	text_info := text_of(frame, node)

	lines := strings.split(string(desc[:desc_len]), "\n", context.temp_allocator)
	edit.text_case = .None
	if len(lines) > 0 {
		switch lines[0] {
		case "uppercase":
			edit.text_case = .Upper
		case "lowercase":
			edit.text_case = .Lower
		case "capitalize":
			edit.text_case = .Capitalize
		}
	}

	display := str_get(frame, text_info.text)
	source := display
	if text_info.source.len > 0 {
		source = str_get(frame, text_info.source)
	}

	clear(&edit.text)
	append(&edit.text, source)
	clear(&edit.runs)
	clear(&edit.formats)
	edit.spanned = text_info.span_count > 0

	if !edit.spanned {
		span := Span {
			font       = text_info.font,
			decoration = text_info.decoration,
			color      = node.fill,
			features   = text_info.features,
		}
		append(&edit.formats, Edit_Format{span = span})
		append(&edit.runs, Edit_Run{len(source), 0})
	} else {
		// Span ends are display offsets; the source has as many runes before each.
		source_at := 0
		display_at := 0

		spans := frame.spans[text_info.span_first:][:text_info.span_count]
		for span, i in spans {
			format := Edit_Format {
				span = span,
			}

			if i + 1 < len(lines) {
				families_allocator := virtual.arena_allocator(&edit.families)
				format.family = strings.clone(lines[i + 1], families_allocator)
			}

			append(&edit.formats, format)
			runes_left := utf8.rune_count(display[display_at:int(span.end)])
			display_at = int(span.end)

			for runes_left > 0 && source_at < len(source) {
				_, rune_size := utf8.decode_rune(source[source_at:])
				source_at += rune_size
				runes_left -= 1
			}

			append(&edit.runs, Edit_Run{source_at, i})
		}

		edit.runs[len(edit.runs) - 1].end = len(source)
	}

	edit.caret = len(edit.text)
	edit.anchor = len(edit.text)
	edit.has_goal = false
	edit.upstream = false
	edit.caret_on = true
	end_compose()
	clear(&edit.display)
	case_map(&edit.display, display, .None)

	// Lays the node out again so its caret geometry is captured.
	frame.dirty = true
	scene_moved()
	return true
}

text_edit_stop :: proc() {
	edit := &state.text_edit
	if !edit.active do return

	edit.active = false
	arena.reset(&edit.families)
	clear(&edit.formats)
	clear(&edit.stops)
	clear(&edit.lines)
	scene_moved()
}

// Writes the source text and its runs at editor_out(): a header line "end\tformat,..." and the
// text after it. Returns the byte length.
text_edit_state :: proc "c" () -> i32 {
	context = runtime.default_context()
	edit := &state.text_edit
	out := &state.editor.out
	clear(out)
	number_buffer: [32]u8

	for run, i in edit.runs {
		if i > 0 do append(out, ',')

		append(out, strconv.write_int(number_buffer[:], i64(run.end), 10))
		append(out, '\t')
		append(out, strconv.write_int(number_buffer[:], i64(run.format), 10))
	}

	append(out, '\n')
	append(out, ..edit.text[:])
	return i32(len(out))
}

// The selected source text at editor_out(); returns its length.
text_edit_selection :: proc "c" () -> i32 {
	context = runtime.default_context()
	from, to := selection_range()
	clear(&state.editor.out)
	append(&state.editor.out, ..state.text_edit.text[from:to])
	return i32(len(state.editor.out))
}

// Inserts text at the caret, replacing the selection (typing, paste, Enter).
text_edit_insert :: proc "c" (text_ptr: [^]u8, text_len: i32) -> i32 {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	edit := &state.text_edit
	if !edit.active do return 0

	text := string(text_ptr[:text_len])
	from, to := selection_range()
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
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	edit := &state.text_edit
	if !edit.active do return 0

	from, to := selection_range()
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
			if from == to do from = prev_grapheme(to)

		case .Line_Forward:
			to, _ = move_target(.Line_End, from)
			if from == to do to = next_grapheme(from)
		}
	}

	if from == to do return 0

	end_compose()
	replace(from, to, "", format_at(from, to))
	return changed()
}

text_edit_move :: proc "c" (op: Te_Move, extend: b32) -> i32 {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	edit := &state.text_edit
	if !edit.active do return 0

	from, to := selection_range()
	vertical := op == .Up || op == .Down
	if !vertical do edit.has_goal = false

	horizontal := op == .Left || op == .Right
	if !extend && from != to && horizontal {
		edit.caret = to
		if op == .Left do edit.caret = from

		edit.anchor = edit.caret
		edit.upstream = false
		return moved()
	}

	target, upstream := move_target(op, edit.caret)
	edit.caret = target
	edit.upstream = upstream
	if !extend do edit.anchor = target

	return moved()
}

text_edit_select_all :: proc "c" () -> i32 {
	context = runtime.default_context()
	edit := &state.text_edit
	if !edit.active do return 0

	edit.anchor = 0
	edit.caret = len(edit.text)
	edit.has_goal = false
	edit.upstream = false
	return moved()
}

// A press (clicks 1 to 3: caret, word, paragraph) or, with clicks 0, a drag from the last press,
// at (css_x, css_y) CSS px. extend: Shift held.
text_edit_pointer :: proc "c" (css_x, css_y: f32, clicks: i32, extend: b32) -> i32 {
	context = runtime.default_context()
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()

	edit := &state.text_edit
	if !prepare_geometry() do return 0

	x, y, _ := local_point(f64(css_x), f64(css_y))
	offset, upstream := offset_at(x, y)
	edit.has_goal = false
	end_compose()

	click_count := int(clicks)
	unit := edit.press_unit
	if click_count > 0 do unit = click_count

	from := offset
	to := offset

	switch unit {
	case 2:
		at := offset
		if at >= len(edit.text) && at > 0 {
			at -= 1
		}

		from, to, _ = segment_at(at)
	case 3:
		from, to = para_bounds(offset)
	}

	if click_count > 0 && !extend {
		edit.press_from = from
		edit.press_to = to
		edit.press_unit = click_count
		edit.anchor = from
		edit.caret = to
		edit.upstream = upstream && from == to
		return moved()
	}

	if click_count > 0 {
		edit.press_from = edit.anchor
		edit.press_to = edit.anchor
		edit.press_unit = click_count
	}

	// Dragging extends from the pressed unit to the unit under the pointer.
	if from < edit.press_from {
		edit.anchor = edit.press_to
		edit.caret = from
	} else {
		edit.anchor = edit.press_from
		edit.caret = to
	}

	edit.upstream = upstream && from == to
	return moved()
}

// What the IME needs of the edited text: the source text, the selection (anchor, caret) and the
// composed range in its bytes, and the caret's rect in CSS px.
text_edit_ime :: proc() -> (text: string, selection, marked: [2]int, caret: Rect) {
	edit := &state.text_edit
	text = string(edit.text[:])
	selection = {edit.anchor, edit.caret}
	if edit.compose_from >= 0 && edit.compose_to > edit.compose_from {
		marked = {edit.compose_from, edit.compose_to}
	}

	frame, node, ok := text_edit_node()
	if !ok || len(edit.lines) == 0 {
		return text, selection, marked, caret
	}

	box, scale := node_overlay(frame, node)
	state.batch.space = DEVICE_SPACE
	line := edit.lines[line_of(edit.caret)]
	x := caret_x(line, to_display(edit.caret))
	ratio := state.pixel_ratio
	caret = {
		(box.x + x * scale) / ratio,
		(box.y + line.y * scale) / ratio,
		1,
		line.h * scale / ratio,
	}

	return text, selection, marked, caret
}

// Selects text[from:to] of the source text, the caret at to.
text_edit_select :: proc(from, to: int) {
	edit := &state.text_edit
	edit.anchor = clamp(from, 0, len(edit.text))
	edit.caret = clamp(to, 0, len(edit.text))
	edit.has_goal = false
	edit.upstream = false
}

// Applies the IME's composing edit: its text in place of its range, marked, with its selected
// part selected. Empty text removes what was marked.
text_edit_mark :: proc(ime_edit: dui.Text_Edit) -> i32 {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	edit := &state.text_edit
	if !edit.active do return 0

	from := clamp(min(ime_edit.range[0], ime_edit.range[1]), 0, len(edit.text))
	to := clamp(max(ime_edit.range[0], ime_edit.range[1]), from, len(edit.text))
	replace_runs(from, to, len(ime_edit.text), format_at(from, to))

	input := dui.Text_Input{}
	dui.text_edit_apply(&edit.text, &input, ime_edit)
	edit.anchor = input.selection[0]
	edit.caret = input.selection[1]
	edit.compose_from = -1
	edit.compose_to = -1
	if input.marked[1] > input.marked[0] {
		edit.compose_from = input.marked[0]
		edit.compose_to = input.marked[1]
	}
	edit.has_goal = false
	edit.upstream = false
	commit()
	return changed()
}

// Keeps the composed text as typed.
text_edit_unmark :: proc() {
	end_compose()
	scene_moved()
}

text_edit_blink :: proc "c" (on: b32) {
	state.text_edit.caret_on = bool(on)
	scene_moved()
}

// Selection, composition underline and caret over the edited node.
draw_text_edit :: proc() {
	edit := &state.text_edit
	frame, node, ok := text_edit_node()
	if !ok || len(edit.lines) == 0 {
		return
	}

	box, scale := node_overlay(frame, node)
	defer state.batch.space = DEVICE_SPACE
	pixel_ratio := state.pixel_ratio
	font_size := text_of(frame, node).font_size
	selection_color := with_alpha(SELECT_COLOR, 0.3)

	from, to := selection_range()
	if from != to {
		display_from := to_display(from)
		display_to := to_display(to)
		for line in edit.lines {
			line_stops := edit.stops[line.first:][:line.count]
			for stop in line_stops {
				if stop.offset >= display_from && stop.offset < display_to {
					highlight := Rect {
						box.x + stop.x0 * scale,
						box.y + line.y * scale,
						(stop.x1 - stop.x0) * scale,
						line.h * scale,
					}
					fill_rect(highlight, selection_color)
				}
			}

			// A selected line break shows as a sliver past the line's end, like Figma.
			selects_break := display_to > line.end && display_from <= line.end
			if line.para_end && selects_break && line.end < len(edit.display) {
				line_end_x := line.x
				for stop in line_stops {
					line_end_x = max(line_end_x, stop.x1)
				}

				sliver_w := font_size * 0.3
				sliver := Rect {
					box.x + line_end_x * scale,
					box.y + line.y * scale,
					sliver_w * scale,
					line.h * scale,
				}
				fill_rect(sliver, selection_color)
			}
		}
	}

	if edit.compose_from >= 0 && edit.compose_to > edit.compose_from {
		display_from := to_display(edit.compose_from)
		display_to := to_display(edit.compose_to)
		for line in edit.lines {
			for stop in edit.stops[line.first:][:line.count] {
				if stop.offset >= display_from && stop.offset < display_to {
					underline_y := box.y + (line.baseline + font_size * 0.15) * scale
					underline := Rect {
						box.x + stop.x0 * scale,
						underline_y,
						(stop.x1 - stop.x0) * scale,
						max(pixel_ratio, scale),
					}
					fill_rect(underline, node.fill)
				}
			}
		}
	}

	if from == to && edit.caret_on {
		line := edit.lines[line_of(edit.caret)]
		x := caret_x(line, to_display(edit.caret))
		caret_w := max(pixel_ratio * CARET_PX, 1)
		format := format_at(edit.caret, edit.caret)
		color := edit.formats[format].span.color
		color.a = 255

		// Kept clear of the selection outline on the box's left edge.
		caret_left := max(box.x + x * scale - caret_w * 0.5, box.x + pixel_ratio)
		fill_rect({caret_left, box.y + line.y * scale, caret_w, line.h * scale}, color)
	}
}

// Whether (css_x, css_y) CSS px falls on the edited text's box inside its frame, a few px around it
// included.
text_edit_contains :: proc(css_x, css_y: f64) -> bool {
	frame, node, ok := text_edit_node()
	if !ok || !state.text_edit.active {
		return false
	}

	frame_x := f32(state.camera.x + css_x / state.camera.zoom - frame.x)
	frame_y := f32(state.camera.y + css_y / state.camera.zoom - frame.y)
	if !rect_contains(frame.nodes[0].box, {frame_x, frame_y}) {
		return false
	}

	x, y, has_point := local_point(css_x, css_y)
	slop := f32(EDIT_HIT_SLOP_PX / state.camera.zoom)
	inside_x := x >= -slop && x <= node.box.w + slop
	inside_y := y >= -slop && y <= node.box.h + slop
	return has_point && inside_x && inside_y
}
