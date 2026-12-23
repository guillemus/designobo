package dui

import "core:strings"

// A text area's layout, kept between builds so an edit costs the paragraphs it touches rather than
// the whole text. It has its own copy of the text: the app may change its builder at any time, so
// each build compares the two and lays out only what differs.
//
// The lines are a gap buffer with the gap at the last edit. Lines after the gap are stored as they
// were before the edits since, and tail_shift says how far their text has moved.
@(private)
Field_Layout :: struct {
	ui:          ^UI,
	text:        [dynamic]u8,
	lines:       []Field_Line,
	gap_start:   int,
	gap_end:     int,
	tail_shift:  int,
	font:        Font,
	size:        f32,
	line_h:      f32,
	dir:         Text_Dir,
	wrap_w:      f32,
	ascent:      f32,
	descent:     f32,
	align:       Align,
	align_w:     f32,
	shape_epoch: u64,
	valid:       bool,
	// The last build that measured text whose font wasn't ready, to lay it all out again after it.
	pending:     u64,
	bidi_lines:  int,
	// The build a field took this layout in; a second field with the same id does without.
	taken:       u64,
	// The last line read, as shaping its paragraph again means hashing it.
	near:        Line,
	near_idx:    int,
	near_frame:  u64,
}

@(private)
Field_Line :: struct {
	start:      i32,
	end:        i32,
	para_start: i32,
	para_end:   i32,
	x0:         f32,
	width:      f32,
	soft:       bool,
	bidi:       bool,
}

@(private)
FIELD_LAYOUT_TEXT_MAX :: 1 << 30

// Checking a kept layout means laying the text out again, which debug builds do up to this size.
@(private)
FIELD_LAYOUT_CHECK_MAX :: 1 << 16

@(private)
field_layout_destroy :: proc(kept: ^Field_Layout) {
	delete(kept.text)
	if kept.ui != nil do delete(kept.lines, kept.ui.allocator)
}

// The bytes that differ: old[lo:old_hi] became new[lo:new_hi].
@(private)
Text_Change :: struct {
	lo:     int,
	old_hi: int,
	new_hi: int,
}

// Brings the kept layout to text, which differs from what it holds by change.
@(private)
field_layout_sync :: proc(
	ui: ^UI,
	kept: ^Field_Layout,
	text: string,
	change: Text_Change,
	style: Text_Style,
	wrap_w: f32,
) {
	font := resolve_font(ui, style)
	line_h := line_height_of(style)
	if kept.ui == nil {
		kept.ui = ui
		kept.text = make([dynamic]u8, 0, len(text), ui.allocator)
	}

	same_font := kept.font == font && kept.size == style.size && kept.dir == style.dir
	measured := kept.shape_epoch == ui.shape_epoch && (kept.pending == 0 || kept.pending == ui.frame)
	if kept.valid && same_font && kept.wrap_w == wrap_w && measured {
		kept.line_h = line_h
		if text_changed(change) {
			field_layout_replace(kept, change.lo, change.old_hi, text[change.lo:change.new_hi])
		}
		return
	}

	kept.font = font
	kept.size = style.size
	kept.line_h = line_h
	kept.dir = style.dir
	kept.wrap_w = wrap_w
	kept.shape_epoch = ui.shape_epoch
	kept.valid = true
	kept.pending = 0
	kept.gap_start = 0
	kept.gap_end = len(kept.lines)
	kept.tail_shift = 0
	kept.bidi_lines = 0
	kept.near_frame = 0

	resize(&kept.text, len(text))
	copy(kept.text[:], text)
	field_layout_paras(kept, 0, len(text))
	field_layout_trim(kept)
}

@(private)
text_changed :: proc(change: Text_Change) -> bool {
	return change.lo < change.old_hi || change.lo < change.new_hi
}

// The kept layout as a Text_Layout, good until its next change.
@(private)
field_layout_view :: proc(kept: ^Field_Layout) -> ^Text_Layout {
	text_layout := new(Text_Layout, kept.ui.temp)
	text_layout.text = string(kept.text[:])
	text_layout.font = kept.font
	text_layout.size = kept.size
	text_layout.line_h = kept.line_h
	text_layout.ascent = kept.ascent
	text_layout.descent = kept.descent
	// The widest line isn't kept: a text area wraps, so nothing scrolls by it.
	text_layout.width = kept.wrap_w
	text_layout.height = f32(field_layout_count(kept)) * kept.line_h
	text_layout.kept = kept
	return text_layout
}

@(private)
text_difference :: proc(old, new: string) -> Text_Change {
	BLOCK :: 1024

	lo := 0
	shorter := min(len(old), len(new))
	for lo + BLOCK <= shorter && old[lo:][:BLOCK] == new[lo:][:BLOCK] {
		lo += BLOCK
	}
	for lo < shorter && old[lo] == new[lo] {
		lo += 1
	}

	old_hi := len(old)
	new_hi := len(new)
	for min(old_hi, new_hi) - lo >= BLOCK && old[old_hi - BLOCK:old_hi] == new[new_hi - BLOCK:new_hi] {
		old_hi -= BLOCK
		new_hi -= BLOCK
	}
	for old_hi > lo && new_hi > lo && old[old_hi - 1] == new[new_hi - 1] {
		old_hi -= 1
		new_hi -= 1
	}
	return {lo, old_hi, new_hi}
}

// Replaces lo..<hi with insert and lays out the paragraphs it touches.
@(private)
field_layout_replace :: proc(kept: ^Field_Layout, lo, hi: int, insert: string) {
	invariant(kept.valid, "dui: edited a text area layout that was never made")
	first_touched := field_layout_line(kept, field_layout_row(kept, lo))
	last_touched := field_layout_line(kept, field_layout_row(kept, hi))
	para_start := int(first_touched.para_start)
	para_end := int(last_touched.para_end)
	first_row := field_layout_row(kept, para_start)
	next_row := field_layout_row(kept, para_end) + 1

	field_layout_move_gap(kept, first_row)
	for line in kept.lines[kept.gap_end:][:next_row - first_row] {
		if line.bidi do kept.bidi_lines -= 1
	}
	kept.gap_end += next_row - first_row

	delta := len(insert) - (hi - lo)
	kept.tail_shift += delta
	kept.near_frame = 0
	buf_replace(&kept.text, lo, hi, insert)
	field_layout_paras(kept, para_start, para_end + delta)
	field_layout_trim(kept)
}

// Lays out the paragraphs of text[from:to] into the gap.
@(private)
field_layout_paras :: proc(kept: ^Field_Layout, from, to: int) {
	ui := kept.ui
	text := string(kept.text[:])
	invariant(from >= 0 && from <= to && to <= len(text), "dui: laid out paragraphs outside the text")

	text_layout := Text_Layout {
		text = text,
		font = kept.font,
		size = kept.size,
	}
	lines := make([dynamic]Line, 0, 16, ui.temp)
	para_start := from
	for {
		para_end := to
		newline := strings.index_byte(text[para_start:to], '\n')
		if newline >= 0 do para_end = para_start + newline

		para := text[para_start:para_end]
		shaped := shape(ui, kept.font, kept.size, para)
		if para_start == 0 {
			kept.ascent = shaped.ascent
			kept.descent = shaped.descent
			if kept.ascent == 0 {
				empty_shape := shape(ui, kept.font, kept.size, "")
				kept.ascent = empty_shape.ascent
				kept.descent = empty_shape.descent
			}
		}

		if shaped.pending do kept.pending = ui.frame

		bidi := kept.dir == .RTL || shaped.bidi
		if bidi do shaped = shape_bidi(ui, kept.font, kept.size, para, kept.dir)

		clear(&lines)
		wrap_para(ui, &text_layout, &lines, para, para_start, shaped, kept.wrap_w)
		field_layout_reserve(kept, len(lines))
		for &line in lines {
			if bidi {
				bidi_line(ui, &text_layout, &line, para, shaped, ui.temp)
				kept.bidi_lines += 1
			}
			kept.lines[kept.gap_start] = {
				start      = i32(line.start),
				end        = i32(line.end),
				para_start = i32(para_start),
				para_end   = i32(para_end),
				x0         = line.x0,
				width      = line.width,
				soft       = line.soft,
				bidi       = bidi,
			}
			kept.gap_start += 1
		}

		if newline < 0 do break

		para_start = para_end + 1
	}
}

@(private)
field_layout_count :: proc(kept: ^Field_Layout) -> int {
	return len(kept.lines) - (kept.gap_end - kept.gap_start)
}

@(private)
field_layout_line :: proc(kept: ^Field_Layout, row: int) -> Field_Line {
	if row < kept.gap_start do return kept.lines[row]

	return field_line_shift(kept.lines[row + kept.gap_end - kept.gap_start], kept.tail_shift)
}

@(private)
field_line_shift :: #force_inline proc(line: Field_Line, by: int) -> Field_Line {
	line := line
	line.start += i32(by)
	line.end += i32(by)
	line.para_start += i32(by)
	line.para_end += i32(by)
	return line
}

// The last line that starts at or before offset.
@(private)
field_layout_row :: proc(kept: ^Field_Layout, offset: int) -> int {
	lo := 0
	hi := field_layout_count(kept)
	for lo < hi {
		mid := (lo + hi) / 2
		if int(field_layout_line(kept, mid).start) <= offset {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return max(0, lo - 1)
}

@(private)
field_layout_move_gap :: proc(kept: ^Field_Layout, row: int) {
	invariant(row >= 0 && row <= field_layout_count(kept), "dui: text area line gap is out of range")
	for kept.gap_start > row {
		kept.gap_start -= 1
		kept.gap_end -= 1
		kept.lines[kept.gap_end] = field_line_shift(kept.lines[kept.gap_start], -kept.tail_shift)
	}
	for kept.gap_start < row {
		kept.lines[kept.gap_start] = field_line_shift(kept.lines[kept.gap_end], kept.tail_shift)
		kept.gap_start += 1
		kept.gap_end += 1
	}
}

@(private)
field_layout_reserve :: proc(kept: ^Field_Layout, added: int) {
	if kept.gap_end - kept.gap_start >= added do return

	needed := field_layout_count(kept) + added
	field_layout_resize(kept, needed + max(16, needed / 2))
}

// Gives memory back once a much bigger text is gone.
@(private)
field_layout_trim :: proc(kept: ^Field_Layout) {
	count := field_layout_count(kept)
	if len(kept.lines) > 4 * count + 1024 {
		field_layout_resize(kept, count + max(16, count / 2))
	}
	if cap(kept.text) > 4 * len(kept.text) + 64 * 1024 {
		shrink(&kept.text)
	}
}

@(private)
field_layout_resize :: proc(kept: ^Field_Layout, capacity: int) {
	tail := kept.lines[kept.gap_end:]
	invariant(capacity >= kept.gap_start + len(tail), "dui: text area lines don't fit their new room")

	lines := make([]Field_Line, capacity, kept.ui.allocator)
	copy(lines, kept.lines[:kept.gap_start])
	copy(lines[capacity - len(tail):], tail)
	kept.gap_end = capacity - len(tail)
	delete(kept.lines, kept.ui.allocator)
	kept.lines = lines
}

// The full line at row, with the shape and runs that aren't kept.
@(private)
field_layout_full_line :: proc(kept: ^Field_Layout, row: int) -> Line {
	ui := kept.ui
	near_good := kept.near_frame == ui.frame && kept.shape_epoch == ui.shape_epoch
	if !near_good || kept.near_idx != row {
		stored := field_layout_line(kept, row)
		line := Line {
			start      = int(stored.start),
			end        = int(stored.end),
			para_start = int(stored.para_start),
			x0         = stored.x0,
			width      = stored.width,
			y          = f32(row) * kept.line_h,
			soft       = stored.soft,
		}

		text := string(kept.text[:])
		para := text[stored.para_start:stored.para_end]
		if near_good && kept.near.para_start == line.para_start {
			line.shape = kept.near.shape
		} else if stored.bidi {
			line.shape = shape_bidi(ui, kept.font, kept.size, para, kept.dir)
		} else {
			line.shape = shape(ui, kept.font, kept.size, para)
		}

		if stored.bidi {
			text_layout := Text_Layout {
				text = text,
				font = kept.font,
				size = kept.size,
			}
			bidi_line(ui, &text_layout, &line, para, line.shape, ui.temp)
		}

		kept.near = line
		kept.near_idx = row
		kept.near_frame = ui.frame
	}

	line := kept.near
	line.y = f32(row) * kept.line_h
	align_line(&line, kept.align_w, kept.align)
	return line
}

// Compares the kept layout with one made from scratch.
@(private)
field_layout_check :: proc(kept: ^Field_Layout, style: Text_Style) {
	if len(kept.text) > FIELD_LAYOUT_CHECK_MAX || !kept.valid do return

	fresh := layout_text(kept.ui, string(kept.text[:]), style, kept.wrap_w, kept.ui.temp)
	invariant(len(fresh.lines) == field_layout_count(kept), "dui: a kept text area layout has the wrong number of lines")
	invariant(fresh.ascent == kept.ascent && fresh.descent == kept.descent, "dui: a kept text area layout has the wrong ascent")

	bidi_lines := 0
	for want, row in fresh.lines {
		got := field_layout_line(kept, row)
		same_text :=
			int(got.start) == want.start &&
			int(got.end) == want.end &&
			int(got.para_start) == want.para_start &&
			got.soft == want.soft
		invariant(same_text, "dui: a kept text area line holds the wrong text")
		invariant(got.x0 == want.x0 && got.width == want.width, "dui: a kept text area line has the wrong width")
		if got.bidi do bidi_lines += 1

		full := field_layout_full_line(kept, row)
		same_place := full.y == want.y && full.rtl == want.rtl && full.width == want.width
		invariant(same_place, "dui: a kept text area line is in the wrong place")
		invariant(full.shape.width == want.shape.width, "dui: a kept text area line has the wrong shape")
		invariant(len(full.runs) == len(want.runs), "dui: a kept text area line has the wrong runs")
		for run, run_idx in want.runs {
			invariant(full.runs[run_idx] == run, "dui: a kept text area line has a wrong run")
		}
	}
	invariant(bidi_lines == kept.bidi_lines, "dui: a kept text area layout miscounts its bidi lines")
}
