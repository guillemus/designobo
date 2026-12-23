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
	atom:               i32, // 1 + its index in Text_Scratch.atoms, 0 for a glyph
}

// An atomic inline of the text being laid out (an inline-block, image or svg child), where the
// text has U+FFFC. Sizes are of its margin box.
Atom :: struct {
	offset: int, // byte offset in the node's text
	node:   int,
	w, h:   f32,
	ascent: f32, // margin box top to its baseline
	margin: [2]f32, // left and top, from its margin box to its border box
	align:  Inline_Align,
	shift:  f32, // px its baseline is raised
}

Text_Scratch :: struct {
	runs:     [dynamic]Shape_Run,
	advances: [dynamic]f32,
	glyph_x:  [dynamic]f32, // glyph_x[k] = x of glyph k from the paragraph start
	sizes:    [dynamic]f32, // each glyph's font size when spans set their own (glyph_sizes)
	items:    [dynamic]Line_Item,
	order:    [dynamic]int,
	levels:   [dynamic]u8,
	// The atomic inlines of the node being measured or laid out, set by layout (text_atoms).
	atoms:    [dynamic]Atom,
	// hang indents the lines of the paragraph being laid out after its first, px (para_hang).
	hang:     f32,
}

text_scratch_init :: proc(scratch: ^Text_Scratch, allocator: runtime.Allocator) {
	scratch.runs = make([dynamic]Shape_Run, 0, 8, allocator)
	scratch.advances = make([dynamic]f32, 0, 256, allocator)
	scratch.glyph_x = make([dynamic]f32, 0, 256, allocator)
	scratch.sizes = make([dynamic]f32, 0, 256, allocator)
	scratch.items = make([dynamic]Line_Item, 0, 256, allocator)
	scratch.order = make([dynamic]int, 0, 256, allocator)
	scratch.levels = make([dynamic]u8, 0, 256, allocator)
	scratch.atoms = make([dynamic]Atom, 0, 16, allocator)
}

// atom_at is the atom whose U+FFFC is at offset of the node's text, -1 for none.
atom_at :: proc(offset: int) -> int {
	atoms := text_scratch_here().atoms[:]
	low, high := 0, len(atoms)
	for low < high {
		mid := (low + high) / 2
		if atoms[mid].offset < offset {
			low = mid + 1
		} else {
			high = mid
		}
	}

	if low < len(atoms) && atoms[low].offset == offset do return low
	return -1
}

// object_adv is a glyph's advance, px: an atom's width where the text has one.
object_adv :: #force_inline proc(glyph: Shaped_Glyph, para_from: int, advance: f32) -> f32 {
	if .Object not_in glyph.flags do return advance

	atom := atom_at(para_from + int(glyph.cluster))
	if atom < 0 do return 0
	return text_scratch_here().atoms[atom].w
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

	fonts_yield()

	node_text := str_get(frame, text_info.text)
	text := node_text[from:to]
	runs := &text_scratch_here().runs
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

	sizes := &text_scratch_here().sizes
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
	size, letter_spacing, word_spacing: f32,
) -> f32 {
	advance := glyphs[glyph_idx].advance * size
	if letter_spacing != 0 {
		is_last_glyph := glyph_idx + 1 == len(glyphs)
		if is_last_glyph || .Grapheme_Start in glyphs[glyph_idx + 1].flags {
			advance += letter_spacing
		}
	}
	if .Word_Sep in glyphs[glyph_idx].flags {
		advance += word_spacing
	}

	return advance
}

// Widest hard line (only '\n' breaks), i.e. the max-content width.
// probe_width is the width of a control's size probe, as Chrome sizes a field: its first line
// (cols characters, the last one wide) at the rounded advance of each. Text fields and textareas
// size by their size or cols attribute this way.
probe_width :: proc(frame: ^Frame, node: ^Node) -> f32 {
	text_info := text_of(frame, node)
	text := str_get(frame, text_info.text)
	first_line := text
	if i := strings.index_byte(text, '\n'); i >= 0 do first_line = text[:i]

	shaped := shape_node_para(frame, node, 0, len(first_line))
	glyphs := shaped_glyphs(shaped)
	n := len(glyphs)
	if n == 0 do return 0

	sizes := glyph_sizes(frame, node, glyphs, 0)
	font_size := text_info.font_size
	average := math.round(
		glyph_adv(glyphs, 0, size_at(sizes, 0, font_size), text_info.letter_spacing, 0),
	)
	widest := math.round(
		glyph_adv(glyphs, n - 1, size_at(sizes, n - 1, font_size), text_info.letter_spacing, 0),
	)
	return f32(n - 1) * average + widest
}

text_max_content :: proc(frame: ^Frame, node: ^Node) -> f32 {
	if node.size_probe do return probe_width(frame, node)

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
			advance := glyph_adv(
				glyphs,
				glyph_idx,
				size,
				text_info.letter_spacing,
				text_info.word_spacing,
			)
			pen_x += object_adv(glyph, from, advance)
			if .Space not_in glyph.flags do ink = pen_x
		}

		if from == 0 && ink > 0 do ink += text_info.indent_px
		widest = max(widest, ink)
	}

	if node.round_up do return math.ceil(widest)

	return widest
}

// Widest piece that never breaks, i.e. the min-content width. Text that never wraps is as wide
// as its max-content.
text_min_content :: proc(frame: ^Frame, node: ^Node) -> f32 {
	text_info := text_of(frame, node)
	if node.size_probe || node.max_lines == 1 || node.nowrap {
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
			advance := glyph_adv(
				glyphs,
				glyph_idx,
				size,
				text_info.letter_spacing,
				text_info.word_spacing,
			)
			pen_x += object_adv(glyph, from, advance)

			if .Space not_in glyph.flags do ink = pen_x
		}

		widest = max(widest, ink)
	}

	return widest
}

// span_shift is how far a span's baseline is raised, px: its vertical-align length, or for the
// keywords, where Chrome puts the span's box against the text's font metrics.
span_shift :: proc(text_info: ^Text_Info, span: Span) -> f32 {
	if span.align == .None do return span.shift

	parent_size := text_info.font_size
	parent_ascent, parent_descent, _ := font_metrics(int(text_info.font))
	child_ascent, child_descent, _ := font_metrics(int(span.font))
	child_ascent = math.round(child_ascent * span.size)
	child_descent = math.round(child_descent * span.size)

	switch span.align {
	case .None:
		return span.shift
	case .Middle:
		x_height := math.round(x_height(int(text_info.font)) * parent_size)
		return x_height / 2 - (child_ascent - child_descent) / 2
	case .Text_Top:
		return math.round(parent_ascent * parent_size) - child_ascent
	case .Text_Bottom:
		return child_descent - math.round(parent_descent * parent_size)
	case .Top, .Bottom:
		// Placed once the line box is known (emit_line).
		return 0
	}

	return span.shift
}

// atom_extent is how far an atom's margin box reaches above and below the line's baseline;
// on_line is false for one aligned to the line's top or bottom, placed once the line is known.
// Its keywords align it against its parent inline box: its span's font, raised by the span's
// shift.
atom_extent :: proc(
	text_info: ^Text_Info,
	spans: []Span,
	item: Line_Item,
) -> (
	above, below: f32,
	on_line: bool,
) {
	atom := text_scratch_here().atoms[item.atom - 1]
	font, size := int(text_info.font), text_info.font_size
	if len(spans) > 0 {
		font, size = int(spans[item.span].font), spans[item.span].size
	}

	switch atom.align {
	case .Top, .Bottom:
		return 0, 0, false
	case .None:
		above = atom.ascent + atom.shift
	case .Middle:
		// Unlike a span's, in LayoutUnits from the unrounded x-height.
		above = math.floor((atom.h + x_height(font) * size) / 2 * 64) / 64
	case .Text_Top:
		ascent, _, _ := font_metrics(font)
		above = math.round(ascent * size)
	case .Text_Bottom:
		_, descent, _ := font_metrics(font)
		above = atom.h - math.round(descent * size)
	}

	above += item.shift
	return above, atom.h - above, true
}

// span_extent is a span's inline box above and below its baseline: its font at its size, a
// unitless line height scaled to that size.
span_extent :: proc(text_info: ^Text_Info, span: Span, line_height: f32) -> (above, below: f32) {
	ascent, descent, gap := font_metrics(int(span.font))
	span_line_height := line_height
	if !text_info.line_height_px {
		span_line_height = line_height * span.size / max(text_info.font_size, 1e-3)
	}
	return line_extent(ascent, descent, gap, span.size, span_line_height)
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

	// Each atom's margin box, and each span's inline box raised by its baseline shift. Those aligned
	// to the line's top or bottom come after (emit_line).
	last_span := -1
	for item in items {
		if item.atom > 0 {
			atom_above, atom_below, on_line := atom_extent(text_info, spans, item)
			if on_line {
				above = max(above, atom_above)
				below = max(below, atom_below)
			}
		}

		if len(spans) == 0 || int(item.span) == last_span do continue

		last_span = int(item.span)
		span := spans[item.span]
		plain := span.size == text_info.font_size && span.shift == 0 && span.align == .None
		if line_height > 0 && plain do continue
		if span.align == .Top || span.align == .Bottom do continue

		font_above, font_below := span_extent(text_info, span, line_height)
		shift := span_shift(text_info, span)
		above = max(above, font_above + shift)
		below = max(below, font_below - shift)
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
	// 0: normal. In 1/64 px like Blink, which floors a multiple; a px line height stored as a
	// ratio is rounded, so it comes back whole.
	line_height := text_info.line_height * text_info.font_size * 64
	line_height =
		(math.round(line_height) if text_info.line_height_px else math.floor(line_height + 1e-3)) /
		64

	max_lines := max(int)
	if node.max_lines > 0 do max_lines = int(node.max_lines)

	wrap := wrap && node.max_lines != 1 && !node.nowrap

	for atom in text_scratch_here().atoms {
		frame.nodes[atom.node].cut = true
	}

	text_info.glyph_first = u32(len(frame.glyphs))
	text_info.line_first = u32(len(frame.lines))
	text_info.decoration_first = u32(len(frame.decorations))

	// Like an empty element in CSS, an empty text has no line box, unless it is being typed in.
	typed_in := text_edit_has(frame, node)
	if len(text) == 0 {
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

	if typed_in do text_edit_capture_begin()
	defer if typed_in do state.text_edit.capturing = false

	// As in CSS, a final line break ends its line without starting another; while typing, the
	// caret needs that line.
	laid_out := text
	if !typed_in && strings.has_suffix(text, "\n") do laid_out = text[:len(text) - 1]

	pos := 0
	for from, to in next_para(laid_out, &pos) {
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
	word_spacing := text_info.word_spacing
	scratch := text_scratch_here()
	base_level := shaped.base_level

	sizes := glyph_sizes(frame, node, glyphs, para_from)
	resize(&scratch.glyph_x, len(glyphs) + 1)
	scratch.glyph_x[0] = 0
	for glyph, i in glyphs {
		advance := glyph_adv(glyphs, i, size_at(sizes, i, size), letter_spacing, word_spacing)
		scratch.glyph_x[i + 1] = scratch.glyph_x[i] + object_adv(glyph, para_from, advance)
	}

	para := str_get(frame, text_info.text)[para_from:para_to]
	breaks := make([dynamic]int, context.temp_allocator)
	indent: f32
	if len(frame.lines) == int(text_info.line_first) do indent = first_line_indent(text_info, box_w)
	scratch.hang = 0
	if text_info.lists && wrap do scratch.hang = para_hang(glyphs, scratch.glyph_x[:], para, box_w)
	if wrap do wrap_lines(glyphs, para, box_w, indent, scratch.hang, text_info.wrap, &breaks)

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
			false,
			ellipses,
		)
		if last do return true
		line_start = break_at
	}

	line_count := len(frame.lines) - int(text_info.line_first)
	ink := line_ink(glyphs, line_start, len(glyphs))
	last_indent: f32
	if line_count == 0 do last_indent = indent
	if line_start > 0 do last_indent = scratch.hang
	overflows := ink > box_w - last_indent + WIDTH_TOLERANCE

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
			true,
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
		true,
		ellipses,
	)

	return false
}

// wrap_lines puts in breaks where each line after the first starts, for lines box_w wide: the first
// one indented by indent and the others by hang.
// text-wrap: balance narrows the lines as far as it can without adding one, as Chrome does for
// up to 6 lines; pretty keeps a lone word off the last line.
wrap_lines :: proc(
	glyphs: []Shaped_Glyph,
	para: string,
	box_w, indent, hang: f32,
	wrap: design.Text_Wrap,
	breaks: ^[dynamic]int,
) {
	greedy_breaks(
		glyphs,
		para,
		box_w - hang + WIDTH_TOLERANCE,
		box_w - indent + WIDTH_TOLERANCE,
		wrap,
		breaks,
	)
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
			greedy_breaks(
				glyphs,
				para,
				mid + WIDTH_TOLERANCE,
				mid - indent + WIDTH_TOLERANCE,
				wrap,
				&trial,
			)
			if len(trial) + 1 <= lines {
				high = mid
			} else {
				low = mid
			}
		}

		clear(breaks)
		greedy_breaks(
			glyphs,
			para,
			high + WIDTH_TOLERANCE,
			high - indent + WIDTH_TOLERANCE,
			wrap,
			breaks,
		)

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
	max_w, first_max_w: f32,
	wrap: design.Text_Wrap,
	breaks: ^[dynamic]int,
) {
	glyph_x := text_scratch_here().glyph_x[:]
	line_start := 0
	break_at := -1
	line_max := first_max_w

	for glyph, glyph_idx in glyphs {
		if glyph_idx > line_start && can_break_before(glyphs, para, glyph_idx, wrap.word_break) {
			break_at = glyph_idx
		}

		line_width := glyph_x[glyph_idx + 1] - glyph_x[line_start]
		if .Space in glyph.flags || line_width <= line_max do continue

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
		line_max = max_w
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
	glyph_x := text_scratch_here().glyph_x[:]
	end := to

	for end > from && (.Space in glyphs[end - 1].flags) {
		end -= 1
	}

	return glyph_x[end] - glyph_x[from]
}

// first_line_indent is text-indent in px for the text's first line, `box_w` wide.
first_line_indent :: proc(text_info: ^Text_Info, box_w: f32) -> f32 {
	return text_info.indent_px + text_info.indent_pct * box_w
}

// para_hang is how far the lines a list item wraps to are indented: the width of its marker.
// glyph_x is where each glyph starts.
@(private = "file")
para_hang :: proc(glyphs: []Shaped_Glyph, glyph_x: []f32, para: string, box_w: f32) -> f32 {
	marker := design.line_marker(para)
	if marker.length == 0 do return 0

	for glyph, i in glyphs {
		if glyph.level & 1 == 1 do return 0
		if int(glyph.cluster) < marker.length do continue

		hang := glyph_x[i]
		if hang > box_w * MAX_HANG do return 0
		return hang
	}

	return 0
}

// A marker wider than this part of its text doesn't indent the lines after it.
@(private = "file")
MAX_HANG :: 0.5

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
	paragraph_end: bool,
	ellipses: []Ellipsis,
) {
	text_info := text_of(frame, node)
	size := text_info.font_size
	letter_spacing := text_info.letter_spacing
	word_spacing := text_info.word_spacing
	scratch := text_scratch_here()
	glyph_x := scratch.glyph_x[:]
	spans := frame.spans[text_info.span_first:][:text_info.span_count]
	width := line_ink(glyphs, line_from, line_to)

	indent: f32
	if len(frame.lines) == int(text_info.line_first) do indent = first_line_indent(text_info, box_w)
	if line_from > 0 do indent = scratch.hang
	avail := box_w - indent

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
		limit := avail - ellipsis_w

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

	// A paragraph's last line, and the one before a forced break, takes text-align-last.
	line_align := node.text_align
	if paragraph_end {
		switch text_info.align_last {
		case .Auto:
			if line_align == .Justify do line_align = .Left
		case .Left:
			line_align = .Left
		case .Center:
			line_align = .Center
		case .Right:
			line_align = .Right
		case .Justify:
			line_align = .Justify
		}
	}

	// text-align: justify spreads the words of the line, which then starts.
	justify_extra: f32
	if line_align == .Justify && !ellipsis && width < avail {
		words := 0
		for glyph_idx in line_from ..< end {
			if .Word_Sep in glyphs[glyph_idx].flags do words += 1
		}
		if words > 0 do justify_extra = (avail - width) / f32(words)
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
			item.shift = span_shift(text_info, spans[span])
		}
		item.advance = glyph_adv(glyphs, glyph_idx, item.size, letter_spacing, word_spacing)
		if .Object in glyph.flags {
			atom := atom_at(cluster)
			item.advance = atom >= 0 ? scratch.atoms[atom].w : 0
			item.atom = i32(atom + 1)
			item.decorated = false
		}
		if .Word_Sep in glyph.flags do item.advance += justify_extra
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
	if state.text_edit.capturing && len(glyphs) == 0 {
		if typing, ok := text_edit_typing_span(para_from); ok {
			typing_above, typing_below := span_extent(text_info, typing, line_height)
			above = max(above, typing_above)
			below = max(below, typing_below)
		}
	}

	// What is aligned to the line's top or bottom grows the line to fit, in order, as in Chrome.
	for item in scratch.items {
		align := Inline_Align.None
		h: f32
		if item.atom > 0 {
			atom := scratch.atoms[item.atom - 1]
			align, h = atom.align, atom.h
		} else if len(spans) > 0 {
			span := spans[item.span]
			align = span.align
			if align == .Top || align == .Bottom {
				font_above, font_below := span_extent(text_info, span, line_height)
				h = font_above + font_below
			}
		}

		#partial switch align {
		case .Top:
			if above + below < h do below = h - above
		case .Bottom:
			if above + below < h do above = h - below
		}
	}
	for &item in scratch.items {
		if item.atom > 0 || len(spans) == 0 do continue
		span := spans[item.span]
		if span.align != .Top && span.align != .Bottom do continue

		font_above, font_below := span_extent(text_info, span, line_height)
		item.shift = above - font_above if span.align == .Top else font_below - below
	}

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

		if item.atom > 0 {
			atom := scratch.atoms[item.atom - 1]
			atom_above: f32
			switch atom.align {
			case .Top:
				atom_above = above
			case .Bottom:
				atom_above = atom.h - below
			case .None, .Middle, .Text_Top, .Text_Bottom:
				atom_above, _, _ = atom_extent(text_info, spans, item)
			}
			atom_node := &frame.nodes[atom.node]
			atom_node.cut = false
			atom_node.line_x = item_x + atom.margin[0]
			atom_node.line_y = baseline - atom_above + atom.margin[1]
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
	if ellipsis || justify_extra > 0 do line_w = pen_x

	shift_x: f32

	// A truncated line that overflowed is start aligned, as in CSS.
	overflowed := ellipsis && width > avail + WIDTH_TOLERANCE

	align := line_align
	if overflowed do align = .Left

	switch align {
	case .Left, .Justify:
		shift_x = indent
	case .Center:
		shift_x = indent + (avail - line_w) * 0.5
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

		for item in scratch.items {
			if item.atom > 0 do frame.nodes[scratch.atoms[item.atom - 1].node].line_x += shift_x
		}
	}

	is_rtl := base_level & 1 == 1

	if frame_maker == nil && state.text_edit.capturing {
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
			word_spacing,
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
		if decoration.has_offset do underline_y = baseline + decoration.underline_offset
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
