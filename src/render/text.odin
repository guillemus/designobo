package renderer

import design "app:design"
import "base:runtime"
import "core:math"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

// Text layout over shaped paragraphs (shape.odin): measuring, greedy line breaking at the
// opportunities Unicode gives (UAX #14), bidi reordering per line, alignment, ellipsis and
// decorations. All widths are em advances from the font times the font size, plus letter spacing.

ELLIPSIS :: "…"

// Decoration geometry in em, close to what Chrome draws for Inter and most Google Fonts.
UNDERLINE_OFFSET :: 0.12
STRIKE_OFFSET :: 0.29
DECO_THICKNESS :: 0.09
// Chrome's proportions for patterned decorations, in thicknesses.
DOUBLE_GAP :: 0.5
WAVE_AMPLITUDE :: 0.9
WAVE_LENGTH :: 5.5

WIDTH_TOLERANCE :: 0.01

// A glyph ready to be placed on a line.
Line_Item :: struct {
	id:                 u32,
	cluster:            int, // byte offset in the node's text, -1 for the ellipsis
	font:               u16,
	span:               u16,
	level:              u8,
	hidden:             bool,
	decorated:          bool, // false for the ellipsis, which is not underlined
	advance:            f32, // px, letter spacing included
	offset_x, offset_y: f32, // em
	size:               f32, // font size, px
	shift:              f32, // baseline raised, px
}

Text_Scratch :: struct {
	runs:     [dynamic]Shape_Run,
	advances: [dynamic]f32,
	glyph_x:  [dynamic]f32, // glyph_x[k] = x of glyph k from the paragraph start
	sizes:    [dynamic]f32, // each glyph's font size when spans set their own (glyph_sizes)
	items:    [dynamic]Line_Item,
	order:    [dynamic]int,
	levels:   [dynamic]u8,
}

text_scratch_init :: proc(scratch: ^Text_Scratch) {
	scratch.runs = make([dynamic]Shape_Run, 0, 8, state.allocator)
	scratch.advances = make([dynamic]f32, 0, 256, state.allocator)
	scratch.glyph_x = make([dynamic]f32, 0, 256, state.allocator)
	scratch.sizes = make([dynamic]f32, 0, 256, state.allocator)
	scratch.items = make([dynamic]Line_Item, 0, 256, state.allocator)
	scratch.order = make([dynamic]int, 0, 256, state.allocator)
	scratch.levels = make([dynamic]u8, 0, 256, state.allocator)
}

// Paragraphs are separated by '\n'; the text after a final '\n' is an empty paragraph.
next_para :: proc(text: string, pos: ^int) -> (from, to: int, ok: bool) {
	if pos^ > len(text) do return 0, 0, false

	from = pos^
	newline := strings.index_byte(text[from:], '\n')
	to = len(text)
	if newline >= 0 do to = from + newline

	pos^ = to + 1
	return from, to, true
}

// Shapes text[from:to] of a node with the font of each span (or the node's font).
shape_node_para :: proc(frame: ^Frame, node: ^Node, from, to: int) -> Shaped {
	text_info := text_of(frame, node)
	if from == to do return {}

	node_text := str_get(frame, text_info.text)
	text := node_text[from:to]
	runs := &state.text.runs
	clear(runs)

	if text_info.span_count == 0 {
		whole_run := Shape_Run{0, len(text), int(text_info.font), text_info.features}
		append(runs, whole_run)
	} else {
		node_spans := frame.spans[text_info.span_first:][:text_info.span_count]
		for span in node_spans {
			run_from := max(int(span.start), from) - from
			run_to := min(int(span.end), to) - from
			if run_to <= run_from do continue

			last_run := len(runs) - 1
			same_style :=
				last_run >= 0 &&
				runs[last_run].font == int(span.font) &&
				runs[last_run].features == span.features
			if same_style {
				runs[last_run].to = run_to
			} else {
				append(runs, Shape_Run{run_from, run_to, int(span.font), span.features})
			}
		}

		if len(runs) == 0 {
			whole_run := Shape_Run{0, len(text), int(text_info.font), text_info.features}
			append(runs, whole_run)
		}

		runs[0].from = 0
		runs[len(runs) - 1].to = len(text)
	}

	has_letter_spacing := text_info.letter_spacing != 0
	shaped := shape_paragraph(text, runs[:], has_letter_spacing, node.direction)
	frame.text_pending ||= shaped.pending
	return shaped
}

// span_at is the span holding byte offset of the node's text; cursor walks them in order.
span_at :: proc(spans: []Span, cursor: ^int, offset: int) -> int {
	if len(spans) == 0 do return 0

	must_restart := cursor^ >= len(spans) || u32(offset) < spans[cursor^].start
	if must_restart do cursor^ = 0

	for cursor^ + 1 < len(spans) && u32(offset) >= spans[cursor^].end {
		cursor^ += 1
	}

	return cursor^
}

// glyph_sizes is each glyph's font size when spans set sizes of their own, or empty when every
// glyph has the node's.
glyph_sizes :: proc(frame: ^Frame, node: ^Node, glyphs: []Shaped_Glyph, para_from: int) -> []f32 {
	text_info := text_of(frame, node)
	spans := frame.spans[text_info.span_first:][:text_info.span_count]
	varied := false
	for span in spans {
		varied ||= span.size != text_info.font_size
	}
	if !varied do return nil

	sizes := &state.text.sizes
	resize(sizes, len(glyphs))
	cursor := 0
	for glyph, i in glyphs {
		sizes[i] = spans[span_at(spans, &cursor, para_from + int(glyph.cluster))].size
	}
	return sizes[:]
}

size_at :: #force_inline proc(sizes: []f32, i: int, size: f32) -> f32 {
	return sizes[i] if len(sizes) > 0 else size
}

// Advance of glyph glyph_idx in px: letter spacing goes after the last glyph of each character.
glyph_adv :: #force_inline proc(
	glyphs: []Shaped_Glyph,
	glyph_idx: int,
	size, letter_spacing: f32,
) -> f32 {
	advance := glyphs[glyph_idx].advance * size
	if letter_spacing != 0 {
		is_last_glyph := glyph_idx + 1 == len(glyphs)
		if is_last_glyph || .Grapheme_Start in glyphs[glyph_idx + 1].flags {
			advance += letter_spacing
		}
	}

	return advance
}

// Widest hard line (only '\n' breaks), i.e. the max-content width.
text_max_content :: proc(frame: ^Frame, node: ^Node) -> f32 {
	text_info := text_of(frame, node)
	text := str_get(frame, text_info.text)
	widest: f32
	pos := 0

	for from, to in next_para(text, &pos) {
		shaped := shape_node_para(frame, node, from, to)
		glyphs := shaped_glyphs(shaped)
		sizes := glyph_sizes(frame, node, glyphs, from)
		pen_x, ink: f32

		for glyph, glyph_idx in glyphs {
			size := size_at(sizes, glyph_idx, text_info.font_size)
			pen_x += glyph_adv(glyphs, glyph_idx, size, text_info.letter_spacing)
			if .Space not_in glyph.flags do ink = pen_x
		}

		widest = max(widest, ink)
	}

	return widest
}

// Widest piece that never breaks, i.e. the min-content width. Text that never wraps is as wide
// as its max-content.
text_min_content :: proc(frame: ^Frame, node: ^Node) -> f32 {
	text_info := text_of(frame, node)
	if node.max_lines == 1 || node.nowrap {
		return node.content_w
	}

	text := str_get(frame, text_info.text)
	wrap := text_info.wrap
	widest: f32
	pos := 0

	for from, to in next_para(text, &pos) {
		shaped := shape_node_para(frame, node, from, to)
		glyphs := shaped_glyphs(shaped)
		sizes := glyph_sizes(frame, node, glyphs, from)
		para := text[from:to]
		pen_x, ink: f32

		for glyph, glyph_idx in glyphs {
			breaks := glyph_idx > 0 && can_break_before(glyphs, para, glyph_idx, wrap.word_break)
			if wrap.overflow_wrap == .Anywhere && glyph_idx > 0 {
				breaks ||= .Grapheme_Start in glyph.flags && .Space not_in glyph.flags
			}
			if breaks {
				widest = max(widest, ink)
				pen_x = 0
				ink = 0
			}

			size := size_at(sizes, glyph_idx, text_info.font_size)
			pen_x += glyph_adv(glyphs, glyph_idx, size, text_info.letter_spacing)

			if .Space not_in glyph.flags do ink = pen_x
		}

		widest = max(widest, ink)
	}

	return widest
}

// A font's part of a line box above and below the baseline. CSS half-leading centers the
// ascent+descent box (each rounded to whole px, like Blink) in the line height; line_height 0 is
// line-height: normal, the font's ascent + descent + line gap.
line_extent :: proc(ascent, descent, gap, size, line_height: f32) -> (above, below: f32) {
	ascent_px := math.round(ascent * size)
	descent_px := math.round(descent * size)

	height := ascent_px + descent_px + math.round(gap * size)
	if line_height > 0 do height = line_height

	above = math.floor((height - (ascent_px + descent_px)) * 0.5) + ascent_px
	below = height - above
	return above, below
}

// The line box of items: with line-height normal it fits the font of the text and of each span
// on the line, as Chrome's inline boxes do. Fallback faces stand in for OS fonts whose metrics
// differ (Noto Sans Symbols is twice Inter's height), so they do not count.
line_box :: proc(
	text_info: ^Text_Info,
	spans: []Span,
	items: []Line_Item,
	line_height: f32,
) -> (
	above, below: f32,
) {
	ascent, descent, gap := font_metrics(int(text_info.font))
	above, below = line_extent(ascent, descent, gap, text_info.font_size, line_height)

	if len(spans) == 0 do return above, below

	// Each span's inline box: its font at its size, a set line height scaled to that size, raised
	// by its baseline shift.
	last_span := -1
	for item in items {
		if int(item.span) == last_span do continue

		last_span = int(item.span)
		span := spans[item.span]
		plain := span.size == text_info.font_size && span.shift == 0
		if line_height > 0 && plain do continue

		ascent, descent, gap = font_metrics(int(span.font))
		span_line_height := line_height * span.size / max(text_info.font_size, 1e-3)
		font_above, font_below := line_extent(ascent, descent, gap, span.size, span_line_height)
		above = max(above, font_above + span.shift)
		below = max(below, font_below - span.shift)
	}

	return above, below
}

// Greedy line breaking (wrap_lines), with word-break, overflow-wrap and text-wrap-style.
// maxLines 1 is `white-space: nowrap; text-overflow: ellipsis`; maxLines n > 1 is
// `-webkit-line-clamp: n`. Emits glyphs, lines and decorations into the frame and returns the
// height.
layout_text :: proc(frame: ^Frame, node: ^Node, box_w: f32, wrap: bool) -> f32 {
	text_info := text_of(frame, node)
	text := str_get(frame, text_info.text)
	line_height := text_info.line_height * text_info.font_size // 0: normal

	max_lines := max(int)
	if node.max_lines > 0 do max_lines = int(node.max_lines)

	wrap := wrap && node.max_lines != 1 && !node.nowrap

	text_info.glyph_first = u32(len(frame.glyphs))
	text_info.line_first = u32(len(frame.lines))
	text_info.decoration_first = u32(len(frame.decorations))

	// Like an empty element in CSS, an empty text has no line box, unless it is being typed in.
	if len(text) == 0 {
		typed_in :=
			state.text_edit.active && str_get(frame, node.id) == string(state.text_edit.id[:])
		if !typed_in {
			text_info.glyph_count = 0
			text_info.line_count = 0
			text_info.decoration_count = 0
			return 0
		}
	}

	// Ellipsis glyphs are shaped up front: shaping later could move the pool under the slices.
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ellipses := make([dynamic]Ellipsis, context.temp_allocator)

	if node.max_lines > 0 do ellipsis_shape(frame, node, &ellipses)

	text_edit_capture_begin(frame, node)
	defer state.text_edit.capturing = false

	pos := 0
	for from, to in next_para(text, &pos) {
		hard_end := to < len(text)
		more_text := to + 1 < len(text)
		shaped := shape_node_para(frame, node, from, to)
		limit_reached := layout_para(
			frame,
			node,
			shaped,
			from,
			to,
			box_w,
			line_height,
			max_lines,
			wrap,
			hard_end,
			more_text,
			ellipses[:],
		)
		if limit_reached do break
	}

	text_info.glyph_count = u32(len(frame.glyphs)) - text_info.glyph_first
	text_info.line_count = u32(len(frame.lines)) - text_info.line_first
	text_info.decoration_count = u32(len(frame.decorations)) - text_info.decoration_first

	if text_info.line_count == 0 do return 0

	last_line := frame.lines[len(frame.lines) - 1]
	return last_line.y + last_line.h
}

Ellipsis :: struct {
	font:  int,
	shape: Shaped,
}

ellipsis_shape :: proc(frame: ^Frame, node: ^Node, out: ^[dynamic]Ellipsis) {
	text_info := text_of(frame, node)

	add_ellipsis :: proc(frame: ^Frame, out: ^[dynamic]Ellipsis, font: int) {
		for existing in out {
			if existing.font == font do return
		}

		shaped := shape_plain(font, ELLIPSIS)
		frame.text_pending ||= shaped.pending
		append(out, Ellipsis{font, shaped})
	}

	add_ellipsis(frame, out, int(text_info.font))

	node_spans := frame.spans[text_info.span_first:][:text_info.span_count]
	for span in node_spans {
		add_ellipsis(frame, out, int(span.font))
	}
}

// Lays out one paragraph; returns true when the line limit was reached.
layout_para :: proc(
	frame: ^Frame,
	node: ^Node,
	shaped: Shaped,
	para_from, para_to: int,
	box_w, line_height: f32,
	max_lines: int,
	wrap, hard_end, more_text: bool,
	ellipses: []Ellipsis,
) -> bool {
	text_info := text_of(frame, node)
	glyphs := shaped_glyphs(shaped)
	size := text_info.font_size
	letter_spacing := text_info.letter_spacing
	scratch := &state.text
	base_level := shaped.base_level

	sizes := glyph_sizes(frame, node, glyphs, para_from)
	resize(&scratch.glyph_x, len(glyphs) + 1)
	scratch.glyph_x[0] = 0
	for _, i in glyphs {
		advance := glyph_adv(glyphs, i, size_at(sizes, i, size), letter_spacing)
		scratch.glyph_x[i + 1] = scratch.glyph_x[i] + advance
	}

	para := str_get(frame, text_info.text)[para_from:para_to]
	breaks := make([dynamic]int, context.temp_allocator)
	if wrap do wrap_lines(glyphs, para, box_w, text_info.wrap, &breaks)

	line_start := 0
	for break_at in breaks {
		line_count := len(frame.lines) - int(text_info.line_first)
		last := line_count + 1 == max_lines
		emit_line(
			frame,
			node,
			glyphs,
			para_from,
			para_to,
			base_level,
			line_start,
			break_at,
			box_w,
			line_height,
			last,
			ellipses,
		)
		if last do return true
		line_start = break_at
	}

	line_count := len(frame.lines) - int(text_info.line_first)
	ink := line_ink(glyphs, line_start, len(glyphs))
	overflows := ink > box_w + WIDTH_TOLERANCE

	if hard_end {
		is_last_line := line_count + 1 == max_lines
		with_ellipsis := is_last_line && (more_text || overflows)
		emit_line(
			frame,
			node,
			glyphs,
			para_from,
			para_to,
			base_level,
			line_start,
			len(glyphs),
			box_w,
			line_height,
			with_ellipsis,
			ellipses,
		)
		return is_last_line
	}

	with_ellipsis := node.max_lines == 1 && overflows
	emit_line(
		frame,
		node,
		glyphs,
		para_from,
		para_to,
		base_level,
		line_start,
		len(glyphs),
		box_w,
		line_height,
		with_ellipsis,
		ellipses,
	)

	return false
}

// wrap_lines puts in breaks where each line after the first starts, for lines box_w wide.
// text-wrap: balance narrows the lines as far as it can without adding one, as Chrome does for
// up to 6 lines; pretty keeps a lone word off the last line.
wrap_lines :: proc(
	glyphs: []Shaped_Glyph,
	para: string,
	box_w: f32,
	wrap: design.Text_Wrap,
	breaks: ^[dynamic]int,
) {
	greedy_breaks(glyphs, para, box_w + WIDTH_TOLERANCE, wrap, breaks)
	lines := len(breaks) + 1

	switch wrap.style {
	case .Auto:
	case .Balance:
		if lines < 2 || lines > 6 do return

		trial := make([dynamic]int, context.temp_allocator)
		low, high := f32(0), box_w
		for high - low > 0.5 {
			mid := (low + high) / 2
			clear(&trial)
			greedy_breaks(glyphs, para, mid + WIDTH_TOLERANCE, wrap, &trial)
			if len(trial) + 1 <= lines {
				high = mid
			} else {
				low = mid
			}
		}

		clear(breaks)
		greedy_breaks(glyphs, para, high + WIDTH_TOLERANCE, wrap, breaks)

	case .Pretty:
		if lines < 2 do return

		last_start := breaks[lines - 2]
		prev_start := 0
		if lines > 2 do prev_start = breaks[lines - 3]

		for i in last_start + 1 ..< len(glyphs) {
			if can_break_before(glyphs, para, i, wrap.word_break) do return
		}

		moved := -1
		for i in prev_start + 1 ..< last_start {
			if can_break_before(glyphs, para, i, wrap.word_break) do moved = i
		}
		if moved < 0 do return

		if line_ink(glyphs, moved, len(glyphs)) <= box_w + WIDTH_TOLERANCE {
			breaks[lines - 2] = moved
		}
	}
}

// greedy_breaks breaks each line at the last opportunity that fits max_w. A word wider than a
// line overflows, unless overflow-wrap lets it break between any two characters.
greedy_breaks :: proc(
	glyphs: []Shaped_Glyph,
	para: string,
	max_w: f32,
	wrap: design.Text_Wrap,
	breaks: ^[dynamic]int,
) {
	glyph_x := state.text.glyph_x[:]
	line_start := 0
	break_at := -1

	for glyph, glyph_idx in glyphs {
		if glyph_idx > line_start && can_break_before(glyphs, para, glyph_idx, wrap.word_break) {
			break_at = glyph_idx
		}

		line_width := glyph_x[glyph_idx + 1] - glyph_x[line_start]
		if .Space in glyph.flags || line_width <= max_w do continue

		if break_at <= line_start {
			if wrap.overflow_wrap == .Normal do continue

			break_at = glyph_idx
			for break_at > line_start && (.Grapheme_Start not_in glyphs[break_at].flags) {
				break_at -= 1
			}
			// A character wider than the line stays on it alone.
			if break_at <= line_start {
				break_at = glyph_idx + 1
				for break_at < len(glyphs) && (.Grapheme_Start not_in glyphs[break_at].flags) {
					break_at += 1
				}
				if break_at >= len(glyphs) do continue
			}
		}

		append(breaks, break_at)
		line_start = break_at
		break_at = -1
	}
}

// can_break_before reports a line break opportunity before glyphs[i]. word-break: break-all
// breaks between any two letters or digits; keep-all never does, even in CJK text.
can_break_before :: proc(
	glyphs: []Shaped_Glyph,
	para: string,
	i: int,
	word_break: design.Word_Break,
) -> bool {
	glyph := glyphs[i]

	// Like Blink, never after a slash before a letter, so URLs and paths keep together.
	if .Break_Before in glyph.flags && rune_at(para, glyphs[i - 1].cluster) == '/' {
		if unicode.is_letter(rune_at(para, glyph.cluster)) do return false
	}

	switch word_break {
	case .Normal:
		return .Break_Before in glyph.flags
	case .Break_All:
		if .Break_Before in glyph.flags do return true
		if .Grapheme_Start not_in glyph.flags do return false
		return is_word_char(para, glyph.cluster) && is_word_char(para, glyphs[i - 1].cluster)
	case .Keep_All:
		if .Break_Before not_in glyph.flags do return false
		return !(is_word_char(para, glyph.cluster) && is_word_char(para, glyphs[i - 1].cluster))
	}

	return false
}

@(private = "file")
is_word_char :: proc(para: string, cluster: u32) -> bool {
	r := rune_at(para, cluster)
	return unicode.is_letter(r) || unicode.is_digit(r)
}

@(private = "file")
rune_at :: proc(para: string, cluster: u32) -> rune {
	if int(cluster) >= len(para) do return 0
	r, _ := utf8.decode_rune_in_string(para[cluster:])
	return r
}

// Width of glyphs[from:to] up to its last non-space glyph, letter spacing included.
line_ink :: proc(glyphs: []Shaped_Glyph, from, to: int) -> f32 {
	glyph_x := state.text.glyph_x[:]
	end := to

	for end > from && (.Space in glyphs[end - 1].flags) {
		end -= 1
	}

	return glyph_x[end] - glyph_x[from]
}

// Lays out glyphs[line_from:line_to] as one line, in visual order. With `ellipsis` the line is cut
// so that it plus "…" fits the box (CSS text-overflow: ellipsis).
emit_line :: proc(
	frame: ^Frame,
	node: ^Node,
	glyphs: []Shaped_Glyph,
	para_from, para_to: int,
	base_level: u8,
	line_from, line_to: int,
	box_w, line_height: f32,
	ellipsis: bool,
	ellipses: []Ellipsis,
) {
	text_info := text_of(frame, node)
	size := text_info.font_size
	letter_spacing := text_info.letter_spacing
	scratch := &state.text
	glyph_x := scratch.glyph_x[:]
	spans := frame.spans[text_info.span_first:][:text_info.span_count]
	width := line_ink(glyphs, line_from, line_to)

	// Logical items of the line.
	clear(&scratch.items)
	end := line_to

	if !ellipsis {
		for end > line_from && (.Space in glyphs[end - 1].flags) {
			end -= 1
		}
	}

	last_span := 0
	span_cursor := 0
	span_of :: span_at

	ellipsis_item: Line_Item
	if ellipsis {
		font := int(text_info.font)
		if line_to > line_from && len(spans) > 0 {
			last_glyph := glyphs[line_to - 1]
			last_glyph_span := span_of(spans, &span_cursor, para_from + int(last_glyph.cluster))
			font = int(spans[last_glyph_span].font)
		}

		ellipsis_shaped := ellipsis_glyph(ellipses, font)
		ellipsis_w := ellipsis_shaped.advance * size
		limit := box_w - ellipsis_w

		cut := line_from
		for i in line_from ..< end {
			width_through := glyph_x[i + 1] - glyph_x[line_from]
			if width_through > limit + WIDTH_TOLERANCE {
				break
			}

			cut = i + 1
		}

		// Cut between characters, never inside one.
		for cut > line_from && cut < end && (.Grapheme_Start not_in glyphs[cut].flags) {
			cut -= 1
		}

		ellipsis_item = Line_Item {
			id       = ellipsis_shaped.id,
			cluster  = -1,
			font     = ellipsis_shaped.font,
			level    = base_level,
			advance  = ellipsis_w,
			offset_x = ellipsis_shaped.offset_x,
			offset_y = ellipsis_shaped.offset_y,
			size     = size,
		}

		end = cut
	}

	span_cursor = 0
	for glyph_idx in line_from ..< end {
		glyph := glyphs[glyph_idx]
		cluster := para_from + int(glyph.cluster)
		span := span_of(spans, &span_cursor, cluster)

		if .Space not_in glyph.flags && .Hidden not_in glyph.flags {
			last_span = span
		}

		item := Line_Item {
			id        = glyph.id,
			cluster   = cluster,
			font      = glyph.font,
			span      = u16(span),
			level     = glyph.level,
			hidden    = .Hidden in glyph.flags || .Space in glyph.flags,
			decorated = true,
			offset_x  = glyph.offset_x,
			offset_y  = glyph.offset_y,
			size      = size,
		}
		if len(spans) > 0 {
			item.size = spans[span].size
			item.shift = spans[span].shift
		}
		item.advance = glyph_adv(glyphs, glyph_idx, item.size, letter_spacing)
		append(&scratch.items, item)
	}

	if ellipsis {
		ellipsis_item.span = u16(last_span)
		ellipsis_item.decorated = false
		append(&scratch.items, ellipsis_item)
	}

	top: f32
	if len(frame.lines) > int(text_info.line_first) {
		previous_line := frame.lines[len(frame.lines) - 1]
		top = previous_line.y + previous_line.h
	}

	above, below := line_box(text_info, spans, scratch.items[:], line_height)
	baseline := top + above
	line_h := above + below

	// Visual order.
	item_count := len(scratch.items)
	resize(&scratch.order, item_count)
	resize(&scratch.levels, item_count)

	for item, i in scratch.items {
		scratch.levels[i] = item.level
	}

	visual_order(scratch.levels[:], scratch.order[:])

	first_glyph := len(frame.glyphs)
	first_decoration := len(frame.decorations)
	pen_x, ink: f32
	run := Decoration_Run{}

	for item_idx in scratch.order {
		item := scratch.items[item_idx]
		item_x := pen_x
		pen_x += item.advance

		if !item.decorated {
			decoration_close(frame, node, &run, ink, baseline)
		} else {
			if !item.hidden do ink = pen_x - letter_spacing
			decoration_step(frame, node, spans, &run, int(item.span), item_x, pen_x, baseline, ink)
		}

		if !item.hidden {
			placed_glyph := Glyph {
				x    = item_x + item.offset_x * item.size,
				y    = baseline - item.offset_y * item.size - item.shift,
				id   = item.id,
				font = item.font,
				span = item.span,
			}
			append(&frame.glyphs, placed_glyph)
		}
	}

	// Like Chrome: the ellipsis follows whatever was kept (a trailing space included) and is not
	// decorated.
	decoration_close(frame, node, &run, ink, baseline)

	line_w := width
	if ellipsis do line_w = pen_x

	shift_x: f32

	// A truncated line that overflowed is start aligned, as in CSS.
	overflowed := ellipsis && width > box_w + WIDTH_TOLERANCE

	align := node.text_align
	if overflowed do align = .Left

	switch align {
	case .Left:
	case .Center:
		shift_x = (box_w - line_w) * 0.5
	case .Right:
		shift_x = box_w - line_w
	}

	if shift_x != 0 {
		for &placed_glyph in frame.glyphs[first_glyph:] {
			placed_glyph.x += shift_x
		}

		for &decoration in frame.decorations[first_decoration:] {
			decoration.x += shift_x
		}
	}

	is_rtl := base_level & 1 == 1

	if state.text_edit.capturing {
		capture_to := line_to
		if ellipsis do capture_to = end

		text_edit_capture_line(
			scratch.items[:],
			scratch.order[:],
			glyphs,
			para_from,
			para_to,
			line_from,
			capture_to,
			end,
			is_rtl,
			top,
			line_h,
			baseline,
			shift_x,
			size,
			letter_spacing,
		)
	}

	start_offset := para_to
	if line_from < len(glyphs) {
		start_offset = para_from + int(glyphs[line_from].cluster)
	}

	end_offset := para_to
	if end < len(glyphs) {
		end_offset = para_from + int(glyphs[end].cluster)
	}

	text_line := Text_Line {
		x           = shift_x,
		y           = top,
		w           = line_w,
		h           = line_h,
		baseline    = baseline,
		glyph_first = u32(first_glyph),
		glyph_count = u32(len(frame.glyphs) - first_glyph),
		start       = u32(start_offset),
		end         = u32(end_offset),
		ellipsis    = ellipsis,
		rtl         = is_rtl,
	}
	append(&frame.lines, text_line)
}

ellipsis_glyph :: proc(ellipses: []Ellipsis, font: int) -> Shaped_Glyph {
	for ellipsis in ellipses {
		if ellipsis.font != font do continue

		glyphs := shaped_glyphs(ellipsis.shape)
		if len(glyphs) > 0 do return glyphs[0]
	}

	return {}
}

// Consecutive characters with the same decoration and color become one segment, spaces
// included, ending at the line's last ink so trailing spaces are not underlined.
Decoration_Run :: struct {
	active:     bool,
	decoration: Text_Decoration,
	color:      Color,
	x0:         f32,
	x1:         f32,
}

@(private = "file")
decoration_step :: proc(
	frame: ^Frame,
	node: ^Node,
	spans: []Span,
	run: ^Decoration_Run,
	span: int,
	x0, x1, baseline, ink: f32,
) {
	decoration := text_of(frame, node).decoration
	color := node.fill

	if len(spans) > 0 {
		decoration = spans[span].decoration
		color = spans[span].color
	}

	style_changed := run.decoration != decoration || run.color != color
	if run.active && style_changed {
		decoration_close(frame, node, run, ink, baseline)
	}

	if decoration.lines == {} {
		return
	}

	if !run.active {
		run^ = {
			active     = true,
			decoration = decoration,
			color      = color,
			x0         = x0,
		}
	}

	run.x1 = x1
}

@(private = "file")
decoration_close :: proc(frame: ^Frame, node: ^Node, run: ^Decoration_Run, ink, baseline: f32) {
	if !run.active do return

	run.active = false
	x1 := min(run.x1, ink)

	if x1 <= run.x0 do return

	text_info := text_of(frame, node)
	size := text_info.font_size
	decoration := run.decoration

	// Chrome rounds the font's thickness to whole px.
	thickness := max(1, math.round(size * DECO_THICKNESS))
	if decoration.thickness > 0 do thickness = decoration.thickness

	color := run.color
	if decoration.has_color do color = decoration.color

	push_line :: proc(
		frame: ^Frame,
		x, y, w, thickness: f32,
		color: Color,
		style: Decoration_Style,
	) {
		if style == .Double {
			second_y := y + thickness * DOUBLE_GAP + thickness
			append(&frame.decorations, Decoration_Rect{x, y, w, thickness, color, .Solid})
			append(&frame.decorations, Decoration_Rect{x, second_y, w, thickness, color, .Solid})
		} else {
			append(&frame.decorations, Decoration_Rect{x, y, w, thickness, color, style})
		}
	}

	// Like Chrome, a double line goes on below its single position, but is centred on a strike.
	band := thickness
	if decoration.style == .Double {
		band = thickness * (2 + DOUBLE_GAP)
	}

	width := x1 - run.x0

	if .Underline in decoration.lines {
		underline_y := baseline + size * UNDERLINE_OFFSET
		push_line(frame, run.x0, underline_y, width, thickness, color, decoration.style)
	}

	if .Line_Through in decoration.lines {
		strike_y := baseline - size * STRIKE_OFFSET - band * 0.5
		push_line(frame, run.x0, strike_y, width, thickness, color, decoration.style)
	}

	if .Overline in decoration.lines {
		ascent, _, _ := font_metrics(int(text_info.font))
		overline_y := baseline - ascent * size - band
		push_line(frame, run.x0, overline_y, width, thickness, color, decoration.style)
	}
}
