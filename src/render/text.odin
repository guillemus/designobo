package renderer

import "base:runtime"
import "core:math"
import "core:strings"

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

// A glyph ready to be placed on a line.
Line_Item :: struct {
	id:      u32,
	cluster: int, // byte offset in the node's text, -1 for the ellipsis
	font:    u16,
	span:    u16,
	level:   u8,
	hidden:  bool,
	deco:    bool, // false for the ellipsis, which is not underlined
	adv:     f32, // px, letter spacing included
	ox, oy:  f32, // em
}

Text_Scratch :: struct {
	runs:   [dynamic]Shape_Run,
	advs:   [dynamic]f32,
	pre:    [dynamic]f32, // pre[k] = x of glyph k from the paragraph start
	items:  [dynamic]Line_Item,
	order:  [dynamic]int,
	levels: [dynamic]u8,
}

text_scratch_init :: proc(s: ^Text_Scratch) {
	s.runs = make([dynamic]Shape_Run, 0, 8, st.alloc)
	s.advs = make([dynamic]f32, 0, 256, st.alloc)
	s.pre = make([dynamic]f32, 0, 256, st.alloc)
	s.items = make([dynamic]Line_Item, 0, 256, st.alloc)
	s.order = make([dynamic]int, 0, 256, st.alloc)
	s.levels = make([dynamic]u8, 0, 256, st.alloc)
}

// Paragraphs are separated by '\n'; the text after a final '\n' is an empty paragraph.
next_para :: proc(text: string, pos: ^int) -> (from, to: int, ok: bool) {
	if pos^ > len(text) {
		return
	}
	from = pos^
	i := strings.index_byte(text[from:], '\n')
	to = i < 0 ? len(text) : from + i
	pos^ = to + 1
	return from, to, true
}

// Shapes text[from:to] of a node with the font of each span (or the node's font).
shape_node_para :: proc(fr: ^Frame, n: ^Node, from, to: int) -> Shaped {
	ti := text_of(fr, n)
	if from == to {
		return {}
	}

	text := str_get(fr, ti.text)[from:to]
	runs := &st.text.runs
	clear(runs)

	if ti.span_count == 0 {
		append(runs, Shape_Run{0, len(text), int(ti.font), ti.features})
	} else {
		for sp in fr.spans[ti.span_first:][:ti.span_count] {
			a := max(int(sp.start), from) - from
			b := min(int(sp.end), to) - from
			if b <= a {
				continue
			}

			if k := len(runs) - 1; k >= 0 && runs[k].font == int(sp.font) && runs[k].features == sp.features {
				runs[k].to = b
			} else {
				append(runs, Shape_Run{a, b, int(sp.font), sp.features})
			}
		}

		if len(runs) == 0 {
			append(runs, Shape_Run{0, len(text), int(ti.font), ti.features})
		}

		runs[0].from = 0
		runs[len(runs) - 1].to = len(text)
	}

	shaped := shape_paragraph(text, runs[:], ti.letter_spacing != 0, n.direction)
	fr.text_pending ||= shaped.pending
	return shaped
}

// Advance of glyph k in px: letter spacing goes after the last glyph of each character.
glyph_adv :: #force_inline proc(glyphs: []Shaped_Glyph, k: int, size, ls: f32) -> f32 {
	a := glyphs[k].adv * size
	if ls != 0 && (k + 1 == len(glyphs) || .Grapheme_Start in glyphs[k + 1].flags) {
		a += ls
	}
	return a
}

// Widest hard line (only '\n' breaks), i.e. the max-content width.
text_max_content :: proc(fr: ^Frame, n: ^Node) -> f32 {
	ti := text_of(fr, n)
	text := str_get(fr, ti.text)
	widest: f32
	pos := 0

	for from, to in next_para(text, &pos) {
		glyphs := shaped_glyphs(shape_node_para(fr, n, from, to))
		x, ink: f32

		for g, k in glyphs {
			x += glyph_adv(glyphs, k, ti.font_size, ti.letter_spacing)
			if .Space not_in g.flags {
				ink = x
			}
		}

		widest = max(widest, ink)
	}

	return widest
}

// Widest piece that never breaks, i.e. the min-content width. Text that never wraps is as wide
// as its max-content.
text_min_content :: proc(fr: ^Frame, n: ^Node) -> f32 {
	ti := text_of(fr, n)
	if n.max_lines == 1 || n.nowrap {
		return n.content_w
	}

	text := str_get(fr, ti.text)
	widest: f32
	pos := 0

	for from, to in next_para(text, &pos) {
		glyphs := shaped_glyphs(shape_node_para(fr, n, from, to))
		x, ink: f32

		for g, k in glyphs {
			if .Break_Before in g.flags {
				widest = max(widest, ink)
				x, ink = 0, 0
			}

			x += glyph_adv(glyphs, k, ti.font_size, ti.letter_spacing)

			if .Space not_in g.flags {
				ink = x
			}
		}

		widest = max(widest, ink)
	}

	return widest
}

// A font's part of a line box above and below the baseline. CSS half-leading centers the
// ascent+descent box (each rounded to whole px, like Blink) in the line height; lh 0 is
// line-height: normal, the font's ascent + descent + line gap.
line_extent :: proc(ascent, descent, gap, size, lh: f32) -> (above, below: f32) {
	asc := math.round(ascent * size)
	desc := math.round(descent * size)
	h := lh > 0 ? lh : asc + desc + math.round(gap * size)
	above = math.floor((h - (asc + desc)) * 0.5) + asc
	return above, h - above
}

// The line box of items: with line-height normal it fits the font of the text and of each span
// on the line, as Chrome's inline boxes do. Fallback faces stand in for OS fonts whose metrics
// differ (Noto Sans Symbols is twice Inter's height), so they do not count.
line_box :: proc(ti: ^Text_Info, spans: []Span, items: []Line_Item, lh: f32) -> (above, below: f32) {
	ascent, descent, gap := font_metrics(int(ti.font))
	above, below = line_extent(ascent, descent, gap, ti.font_size, lh)

	if lh > 0 || len(spans) == 0 {
		return
	}

	last := -1
	for it in items {
		font := int(spans[it.span].font)
		if font == last {
			continue
		}

		last = font
		ascent, descent, gap = font_metrics(font)
		a, b := line_extent(ascent, descent, gap, ti.font_size, 0)
		above, below = max(above, a), max(below, b)
	}

	return
}

// Greedy line breaking; a word wider than the box overflows like CSS `overflow-wrap: normal`.
// maxLines 1 is `white-space: nowrap; text-overflow: ellipsis`; maxLines n > 1 is
// `-webkit-line-clamp: n`. Emits glyphs, lines and decorations into the frame and returns the
// height.
layout_text :: proc(fr: ^Frame, n: ^Node, box_w: f32, wrap: bool) -> f32 {
	ti := text_of(fr, n)
	text := str_get(fr, ti.text)
	lh := ti.line_height * ti.font_size // 0: normal
	max_lines := n.max_lines > 0 ? int(n.max_lines) : max(int)
	wrap := wrap && n.max_lines != 1 && !n.nowrap

	ti.glyph_first = u32(len(fr.glyphs))
	ti.line_first = u32(len(fr.lines))
	ti.deco_first = u32(len(fr.decos))

	// Like an empty element in CSS, an empty text has no line box, unless it is being typed in.
	if len(text) == 0 && !(st.te.active && str_get(fr, n.id) == string(st.te.id[:])) {
		ti.glyph_count, ti.line_count, ti.deco_count = 0, 0, 0
		return 0
	}

	// Ellipsis glyphs are shaped up front: shaping later could move the pool under the slices.
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	ell := make([dynamic]Ellipsis, context.temp_allocator)

	if n.max_lines > 0 {
		ellipsis_shape(fr, n, &ell)
	}

	te_capture_begin(fr, n)
	defer te_capture_end()
	pos := 0
	for from, to in next_para(text, &pos) {
		hard_end := to < len(text)
		shaped := shape_node_para(fr, n, from, to)
		done := layout_para(fr, n, shaped, from, to, box_w, lh, max_lines, wrap, hard_end, to + 1 < len(text), ell[:])
		if done {
			break
		}
	}

	ti.glyph_count = u32(len(fr.glyphs)) - ti.glyph_first
	ti.line_count = u32(len(fr.lines)) - ti.line_first
	ti.deco_count = u32(len(fr.decos)) - ti.deco_first

	if ti.line_count == 0 {
		return 0
	}

	last := fr.lines[len(fr.lines) - 1]
	return last.y + last.h
}

Ellipsis :: struct {
	font:  int,
	shape: Shaped,
}

ellipsis_shape :: proc(fr: ^Frame, n: ^Node, out: ^[dynamic]Ellipsis) {
	ti := text_of(fr, n)
	add :: proc(fr: ^Frame, out: ^[dynamic]Ellipsis, font: int) {
		for e in out {
			if e.font == font {
				return
			}
		}

		shaped := shape_plain(font, ELLIPSIS)
		fr.text_pending ||= shaped.pending
		append(out, Ellipsis{font, shaped})
	}

	add(fr, out, int(ti.font))
	for sp in fr.spans[ti.span_first:][:ti.span_count] {
		add(fr, out, int(sp.font))
	}
}

// Lays out one paragraph; returns true when the line limit was reached.
layout_para :: proc(
	fr: ^Frame,
	n: ^Node,
	shaped: Shaped,
	para_from, para_to: int,
	box_w, lh: f32,
	max_lines: int,
	wrap, hard_end, more_text: bool,
	ell: []Ellipsis,
) -> bool {
	ti := text_of(fr, n)
	glyphs := shaped_glyphs(shaped)
	size, ls := ti.font_size, ti.letter_spacing
	sc := &st.text
	base := shaped.base_level

	resize(&sc.pre, len(glyphs) + 1)
	sc.pre[0] = 0
	for _, k in glyphs {
		sc.pre[k + 1] = sc.pre[k] + glyph_adv(glyphs, k, size, ls)
	}

	max_w := wrap ? box_w + 0.01 : max(f32)
	line_start, brk := 0, -1

	for i := 0; i < len(glyphs); i += 1 {
		g := glyphs[i]
		lines := len(fr.lines) - int(ti.line_first)

		if .Break_Before in g.flags && i > line_start {
			brk = i
		}

		if .Space in g.flags || sc.pre[i + 1] - sc.pre[line_start] <= max_w || brk <= line_start {
			continue
		}

		if lines + 1 == max_lines {
			emit_line(fr, n, glyphs, para_from, para_to, base, line_start, brk, box_w, lh, true, ell)
			return true
		}

		emit_line(fr, n, glyphs, para_from, para_to, base, line_start, brk, box_w, lh, false, ell)
		line_start, brk = brk, -1
	}

	lines := len(fr.lines) - int(ti.line_first)
	ink := line_ink(glyphs, line_start, len(glyphs))

	if hard_end {
		last := lines + 1 == max_lines
		emit_line(
			fr,
			n,
			glyphs,
			para_from,
			para_to,
			base,
			line_start,
			len(glyphs),
			box_w,
			lh,
			last && (more_text || ink > box_w + 0.01),
			ell,
		)
		return last
	}

	emit_line(
		fr,
		n,
		glyphs,
		para_from,
		para_to,
		base,
		line_start,
		len(glyphs),
		box_w,
		lh,
		n.max_lines == 1 && ink > box_w + 0.01,
		ell,
	)
	return false
}

// Width of glyphs[a:b] up to its last non-space glyph, letter spacing included.
line_ink :: proc(glyphs: []Shaped_Glyph, a, b: int) -> f32 {
	pre := st.text.pre[:]
	end := b

	for end > a && (.Space in glyphs[end - 1].flags) {
		end -= 1
	}

	return pre[end] - pre[a]
}

// Lays out glyphs[a:b] as one line, in visual order. With `ellipsis` the line is cut so that it
// plus "…" fits the box (CSS text-overflow: ellipsis).
emit_line :: proc(
	fr: ^Frame,
	n: ^Node,
	glyphs: []Shaped_Glyph,
	para_from, para_to: int,
	base_level: u8,
	a, b: int,
	box_w, lh: f32,
	ellipsis: bool,
	ell: []Ellipsis,
) {
	ti := text_of(fr, n)
	size, ls := ti.font_size, ti.letter_spacing
	sc := &st.text
	pre := sc.pre[:]
	spans := fr.spans[ti.span_first:][:ti.span_count]
	width := line_ink(glyphs, a, b)

	// Logical items of the line.
	clear(&sc.items)
	end := b

	if !ellipsis {
		for end > a && (.Space in glyphs[end - 1].flags) {
			end -= 1
		}
	}

	last_span := 0
	k := 0

	span_of :: proc(spans: []Span, cursor: ^int, off: int) -> int {
		if len(spans) == 0 {
			return 0
		}
		if cursor^ >= len(spans) || u32(off) < spans[cursor^].start {
			cursor^ = 0
		}
		for cursor^ + 1 < len(spans) && u32(off) >= spans[cursor^].end {
			cursor^ += 1
		}
		return cursor^
	}

	ell_item: Line_Item
	if ellipsis {
		font := int(ti.font)
		if b > a && len(spans) > 0 {
			font = int(spans[span_of(spans, &k, para_from + int(glyphs[b - 1].cluster))].font)
		}

		e := ellipsis_glyph(ell, font)
		ell_w := e.adv * size
		limit := box_w - ell_w

		cut := a
		for c in a ..< end {
			if pre[c + 1] - pre[a] > limit + 0.01 {
				break
			}
			cut = c + 1
		}

		// Cut between characters, never inside one.
		for cut > a && cut < end && (.Grapheme_Start not_in glyphs[cut].flags) {
			cut -= 1
		}

		ell_item = Line_Item {
			id      = e.id,
			cluster = -1,
			font    = e.font,
			level   = base_level,
			adv     = ell_w,
			ox      = e.ox,
			oy      = e.oy,
		}

		end = cut
	}

	k = 0
	for c in a ..< end {
		g := glyphs[c]
		span := span_of(spans, &k, para_from + int(g.cluster))

		if .Space not_in g.flags && .Hidden not_in g.flags {
			last_span = span
		}

		append(
			&sc.items,
			Line_Item {
				id = g.id,
				cluster = para_from + int(g.cluster),
				font = g.font,
				span = u16(span),
				level = g.level,
				hidden = .Hidden in g.flags || .Space in g.flags,
				deco = true,
				adv = glyph_adv(glyphs, c, size, ls),
				ox = g.ox,
				oy = g.oy,
			},
		)
	}

	if ellipsis {
		ell_item.span = u16(last_span)
		ell_item.deco = false
		append(&sc.items, ell_item)
	}

	top: f32
	if len(fr.lines) > int(ti.line_first) {
		prev := fr.lines[len(fr.lines) - 1]
		top = prev.y + prev.h
	}

	above, below := line_box(ti, spans, sc.items[:], lh)
	baseline := top + above
	line_h := above + below

	// Visual order.
	count := len(sc.items)
	resize(&sc.order, count)
	resize(&sc.levels, count)

	for it, i in sc.items {
		sc.levels[i] = it.level
	}

	visual_order(sc.levels[:], sc.order[:])

	first := len(fr.glyphs)
	deco_first := len(fr.decos)
	x, ink: f32
	run := Deco_Run{}

	for oi in sc.order {
		it := sc.items[oi]
		x0 := x
		x += it.adv

		if !it.deco {
			deco_close(fr, n, &run, ink, baseline)
		} else {
			if !it.hidden {
				ink = x - ls
			}
			deco_step(fr, n, spans, &run, int(it.span), x0, x, baseline, ink)
		}

		if !it.hidden {
			append(
				&fr.glyphs,
				Glyph{x = x0 + it.ox * size, y = baseline - it.oy * size, id = it.id, font = it.font, span = it.span},
			)
		}
	}

	// Like Chrome: the ellipsis follows whatever was kept (a trailing space included) and is not
	// decorated.
	deco_close(fr, n, &run, ink, baseline)

	line_w := ellipsis ? x : width
	dx: f32

	// A truncated line that overflowed is start aligned, as in CSS.
	overflowed := ellipsis && width > box_w + 0.01

	switch overflowed ? .Left : n.text_align {
	case .Left:
	case .Center:
		dx = (box_w - line_w) * 0.5
	case .Right:
		dx = box_w - line_w
	}

	if dx != 0 {
		for &g in fr.glyphs[first:] {
			g.x += dx
		}

		for &d in fr.decos[deco_first:] {
			d.x += dx
		}
	}

	if st.te.capturing {
		te_capture_line(
			sc.items[:],
			sc.order[:],
			glyphs,
			para_from,
			para_to,
			a,
			ellipsis ? end : b,
			end,
			base_level & 1 == 1,
			top,
			line_h,
			baseline,
			dx,
			size,
			ls,
		)
	}

	append(
		&fr.lines,
		Text_Line {
			x = dx,
			y = top,
			w = line_w,
			h = line_h,
			baseline = baseline,
			glyph_first = u32(first),
			glyph_count = u32(len(fr.glyphs) - first),
			start = u32(a < len(glyphs) ? para_from + int(glyphs[a].cluster) : para_to),
			end = u32(end < len(glyphs) ? para_from + int(glyphs[end].cluster) : para_to),
			ellipsis = ellipsis,
			rtl = base_level & 1 == 1,
		},
	)
}

ellipsis_glyph :: proc(ell: []Ellipsis, font: int) -> Shaped_Glyph {
	for e in ell {
		if e.font == font {
			g := shaped_glyphs(e.shape)
			if len(g) > 0 {
				return g[0]
			}
		}
	}
	return {}
}

// Consecutive characters with the same decoration and color become one segment, spaces
// included, ending at the line's last ink so trailing spaces are not underlined.
Deco_Run :: struct {
	active: bool,
	deco:   Text_Deco,
	color:  Color,
	x0:     f32,
	x1:     f32,
}

@(private = "file")
deco_step :: proc(fr: ^Frame, n: ^Node, spans: []Span, run: ^Deco_Run, span: int, x0, x1, baseline, ink: f32) {
	deco := text_of(fr, n).decoration
	color := n.fill

	if len(spans) > 0 {
		deco = spans[span].decoration
		color = spans[span].color
	}

	if run.active && (run.deco != deco || run.color != color) {
		deco_close(fr, n, run, ink, baseline)
	}

	if deco.lines == {} {
		return
	}

	if !run.active {
		run^ = {
			active = true,
			deco   = deco,
			color  = color,
			x0     = x0,
		}
	}

	run.x1 = x1
}

@(private = "file")
deco_close :: proc(fr: ^Frame, n: ^Node, run: ^Deco_Run, ink, baseline: f32) {
	if !run.active {
		return
	}

	run.active = false
	x1 := min(run.x1, ink)

	if x1 <= run.x0 {
		return
	}

	size := text_of(fr, n).font_size
	d := run.deco

	// Chrome rounds the font's thickness to whole px.
	th := d.thickness > 0 ? d.thickness : max(1, math.round(size * DECO_THICKNESS))
	color := d.has_color ? d.color : run.color

	line :: proc(fr: ^Frame, x, y, w, th: f32, color: Color, style: Deco_Style) {
		if style == .Double {
			append(&fr.decos, Deco{x, y, w, th, color, .Solid})
			append(&fr.decos, Deco{x, y + th * DOUBLE_GAP + th, w, th, color, .Solid})
		} else {
			append(&fr.decos, Deco{x, y, w, th, color, style})
		}
	}

	// Like Chrome, a double line goes on below its single position, but is centred on a strike.
	band := d.style == .Double ? th * (2 + DOUBLE_GAP) : th

	if .Underline in d.lines {
		line(fr, run.x0, baseline + size * UNDERLINE_OFFSET, x1 - run.x0, th, color, d.style)
	}

	if .Line_Through in d.lines {
		line(fr, run.x0, baseline - size * STRIKE_OFFSET - band * 0.5, x1 - run.x0, th, color, d.style)
	}

	if .Overline in d.lines {
		ascent, _, _ := font_metrics(int(text_of(fr, n).font))
		line(fr, run.x0, baseline - ascent * size - band, x1 - run.x0, th, color, d.style)
	}
}
