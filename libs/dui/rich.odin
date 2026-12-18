package dui

import "core:strings"
import "core:unicode/utf8"

Span :: struct {
	text:      string,
	style:     Text_Style,
	fill:      Color,
	underline: Color,
}

Rich_Run :: struct {
	font:      Font,
	size:      f32,
	color:     Color,
	fill:      Color,
	underline: Color,
	line_h:    f32,
	ascent:    f32,
	descent:   f32,
}

Rich_Frag :: struct {
	span:  i32,
	start: i32,
	end:   i32,
	x:     f32,
	w:     f32,
	level: u8,
}

Rich_Line :: struct {
	first:   i32,
	count:   i32,
	y:       f32,
	h:       f32,
	ascent:  f32,
	descent: f32,
	width:   f32,
	rtl:     bool,
}

Rich_Layout :: struct {
	spans:    []Span,
	base:     []i32,
	runs:     []Rich_Run,
	frags:    []Rich_Frag,
	lines:    []Rich_Line,
	width:    f32,
	height:   f32,
	max_word: f32,
}

@(private)
Rich_Break :: struct {
	frag:  int,
	at:    i32,
	x:     f32,
	width: f32,
}

@(private)
Rich_Builder :: struct {
	layout:     ^Rich_Layout,
	frags:      [dynamic]Rich_Frag,
	lines:      [dynamic]Rich_Line,
	tail:       [dynamic]Rich_Frag,
	line_first: int,
	x:          f32,
	solid_x:    f32,
	break_at:   Rich_Break,
	has_break:  bool,
	word:       f32,
}

@(private)
rich_emit :: proc(builder: ^Rich_Builder, width: f32, fallback: int) {
	line := Rich_Line {
		first = i32(builder.line_first),
		count = i32(len(builder.frags) - builder.line_first),
		width = width,
	}

	for frag in builder.frags[builder.line_first:] {
		run := builder.layout.runs[frag.span]
		line.h = max(line.h, run.line_h)
		line.ascent = max(line.ascent, run.ascent)
		line.descent = max(line.descent, run.descent)
	}

	if line.count == 0 && fallback >= 0 {
		run := builder.layout.runs[fallback]
		line.h = run.line_h
		line.ascent = run.ascent
		line.descent = run.descent
	}

	append(&builder.lines, line)
	builder.line_first = len(builder.frags)
	builder.has_break = false
}

@(private)
rich_break :: proc(builder: ^Rich_Builder, break_point: Rich_Break) {
	clear(&builder.tail)

	invariant(break_point.frag >= 0 && break_point.frag < len(builder.frags), "dui: rich break point names a frag out of range")
	frag := builder.frags[break_point.frag]
	invariant(break_point.at >= frag.start && break_point.at <= frag.end, "dui: rich break point is outside its frag")
	invariant(
		break_point.x >= frag.x - 0.01 && break_point.x <= frag.x + frag.w + 0.01,
		"dui: rich break x is outside its frag",
	)
	if break_point.at < frag.end {
		tail_frag := Rich_Frag {
			span  = frag.span,
			start = break_point.at,
			end   = frag.end,
			x     = break_point.x,
			w     = frag.x + frag.w - break_point.x,
		}
		append(&builder.tail, tail_frag)
	}

	for frag_idx in break_point.frag + 1 ..< len(builder.frags) {
		append(&builder.tail, builder.frags[frag_idx])
	}

	builder.frags[break_point.frag].end = break_point.at
	builder.frags[break_point.frag].w = break_point.x - frag.x
	resize(&builder.frags, break_point.frag + 1)
	rich_emit(builder, break_point.width, int(frag.span))

	for tail_frag in builder.tail {
		moved := tail_frag
		moved.x -= break_point.x
		append(&builder.frags, moved)
	}

	builder.x -= break_point.x
	builder.solid_x = max(0, builder.solid_x - break_point.x)
}

@(private)
rich_next_rune :: proc(spans: []Span, span_idx: int, at: int, segment_end: int) -> rune {
	text := spans[span_idx].text
	if at < segment_end {
		r, _ := utf8.decode_rune_in_string(text[at:])
		return r
	}
	if segment_end < len(text) do return 0

	for next_span in spans[span_idx + 1:] {
		if len(next_span.text) > 0 {
			r, _ := utf8.decode_rune_in_string(next_span.text)
			return r
		}
	}
	return 0
}

layout_rich :: proc(
	ui: ^UI,
	spans: []Span,
	base: Text_Style,
	max_w: f32,
	allocator := context.allocator,
) -> ^Rich_Layout {
	rich_layout := new(Rich_Layout, allocator)
	rich_layout.spans = spans
	rich_layout.runs = make([]Rich_Run, len(spans), allocator)

	rich_layout.base = make([]i32, len(spans), allocator)
	text_offset: i32
	for span, span_idx in spans {
		rich_layout.base[span_idx] = text_offset
		text_offset += i32(len(span.text))
	}

	for span, span_idx in spans {
		style := merge_style(base, span.style)
		font := resolve_font(ui, style)
		empty_shape := shape(ui, font, style.size, "")
		rich_layout.runs[span_idx] = {
			font      = font,
			size      = style.size,
			color     = style.color,
			fill      = span.fill,
			underline = span.underline,
			line_h    = line_height_of(style),
			ascent    = empty_shape.ascent,
			descent   = empty_shape.descent,
		}
	}

	builder := Rich_Builder {
		layout = rich_layout,
		frags  = make([dynamic]Rich_Frag, 0, len(spans) + 4, allocator),
		lines  = make([dynamic]Rich_Line, 0, 4, allocator),
		tail   = make([dynamic]Rich_Frag, 0, 8, allocator),
	}

	needs_bidi := base.dir == .RTL
	for span, span_idx in spans {
		run := rich_layout.runs[span_idx]
		text := span.text
		segment_start := 0

		for {
			newline := strings.index_byte(text[segment_start:], '\n')

			segment_end := len(text)
			if newline >= 0 do segment_end = segment_start + newline

			if segment_end > segment_start {
				shaped := shape(ui, run.font, run.size, text[segment_start:segment_end])
				needs_bidi ||= shaped.bidi
				clusters := shaped.clusters[:]

				cluster_idx := 0
				for cluster_idx < len(clusters) {
					cluster := clusters[cluster_idx]
					offset := i32(segment_start) + cluster.offset

					next := i32(segment_end)
					if cluster_idx + 1 < len(clusters) {
						next = i32(segment_start) + clusters[cluster_idx + 1].offset
					}

					char := text[offset]
					is_space := is_break_space(char)

					overflows := max_w > 0 && builder.x + cluster.w > max_w + 0.01
					line_has_frags := len(builder.frags) > builder.line_first && builder.x > 0
					if !is_space && overflows && line_has_frags {
						if builder.has_break {
							rich_break(&builder, builder.break_at)
						} else {
							last_idx := len(builder.frags) - 1
							line_end := Rich_Break {
								frag  = last_idx,
								at    = builder.frags[last_idx].end,
								x     = builder.x,
								width = builder.solid_x,
							}
							rich_break(&builder, line_end)
						}
						continue
					}

					frag_count := len(builder.frags)
					extends_last := false
					if frag_count > builder.line_first {
						last_frag := builder.frags[frag_count - 1]
						extends_last = last_frag.span == i32(span_idx) && last_frag.end == offset
					}

					if extends_last {
						builder.frags[frag_count - 1].end = next
						builder.frags[frag_count - 1].w += cluster.w
					} else {
						new_frag := Rich_Frag {
							span  = i32(span_idx),
							start = offset,
							end   = next,
							x     = builder.x,
							w     = cluster.w,
						}
						append(&builder.frags, new_frag)
					}

					builder.x += cluster.w

					if is_space {
						builder.break_at = {
							frag  = len(builder.frags) - 1,
							at    = next,
							x     = builder.x,
							width = builder.solid_x,
						}
						builder.has_break = true
						builder.word = 0
					} else {
						builder.solid_x = builder.x
						builder.word += cluster.w
						rich_layout.max_word = max(rich_layout.max_word, builder.word)

						// Between two ASCII characters only a dash or a slash can break, as
						// measure_para knows: most text skips decoding both.
						next_ascii := int(next) < segment_end && text[next] < 0x80
						no_break := char < 0x80 && char != '-' && char != '/' && next_ascii
						if no_break {
							when DUI_ASSERTS {
								ascii_break := can_break_between(rune(char), rune(text[next]))
								invariant(!ascii_break, "dui: two ASCII characters break")
							}
						} else {
							here, _ := utf8.decode_rune_in_string(text[offset:])
							after := rich_next_rune(spans, span_idx, int(next), segment_end)
							if can_break_between(here, after) {
								builder.break_at = {
									frag  = len(builder.frags) - 1,
									at    = next,
									x     = builder.x,
									width = builder.x,
								}
								builder.has_break = true
								builder.word = 0
							}
						}
					}
					cluster_idx += 1
				}
			}

			if newline < 0 do break

			rich_emit(&builder, builder.solid_x, span_idx)
			builder.x = 0
			builder.solid_x = 0
			builder.word = 0
			segment_start = segment_end + 1
		}
	}

	if len(builder.frags) > builder.line_first || len(builder.lines) == 0 {
		last_span := -1
		if len(spans) > 0 {
			last_span = len(spans) - 1
		}
		rich_emit(&builder, builder.solid_x, last_span)
	}

	if needs_bidi {
		rich_bidi(ui, rich_layout, &builder, base.dir, allocator)
	}

	y: f32
	for &line in builder.lines {
		if line.h == 0 {
			line.h = line_height_of(base)
			empty_shape := shape(ui, resolve_font(ui, base), base.size, "")
			line.ascent = empty_shape.ascent
			line.descent = empty_shape.descent
		}

		line.y = y
		y += line.h
		rich_layout.width = max(rich_layout.width, line.width)
	}

	when DUI_ASSERTS {
		for line in builder.lines {
			invariant(line.first >= 0 && line.count >= 0 && int(line.first + line.count) <= len(builder.frags), "dui: rich line frag range is out of bounds")
		}
		next_frag: i32 = 0
		for line in builder.lines {
			invariant(line.first == next_frag, "dui: rich lines do not tile the frags")
			next_frag = line.first + line.count
		}
		invariant(int(next_frag) == len(builder.frags), "dui: rich lines do not cover every frag")
		for frag in builder.frags {
			invariant(frag.span >= 0 && int(frag.span) < len(spans), "dui: a rich frag names a span out of range")
			invariant(
				frag.start >= 0 && frag.start <= frag.end && int(frag.end) <= len(spans[frag.span].text),
				"dui: a rich frag range is outside its span's text",
			)
		}
	}

	rich_layout.frags = builder.frags[:]
	rich_layout.lines = builder.lines[:]
	rich_layout.height = y
	return rich_layout
}

draw_rich :: proc(ui: ^UI, rich_layout: ^Rich_Layout, x, y, w: f32, align: Align, clip: Rect) {
	for line in rich_layout.lines {
		top := y + line.y
		if top + line.h < clip.y || top > clip.y + clip.h {
			continue
		}

		line_x := x + rich_line_x(rich_layout, line, w, align)

		baseline := top + (line.h - (line.ascent + line.descent)) / 2 + line.ascent

		for frag in rich_layout.frags[line.first:line.first + line.count] {
			if frag.end <= frag.start do continue

			run := rich_layout.runs[frag.span]
			frag_x := line_x + frag.x
			text_y := baseline - run.ascent

			if run.fill.a > 0 {
				draw_rect(ui, {frag_x, text_y, frag.w, run.ascent + run.descent}, run.fill)
			}

			frag_text := rich_layout.spans[frag.span].text[frag.start:frag.end]
			draw_text(
				ui,
				{frag_x, text_y},
				frag_text,
				run.font,
				run.size,
				run.color,
				frag.level & 1 == 1,
			)

			if run.underline.a > 0 {
				underline_y := baseline + max(1, run.size * 0.08)
				draw_line(
					ui,
					{frag_x, underline_y},
					{frag_x + frag.w, underline_y},
					1,
					run.underline,
				)
			}
		}
	}
}

rich_text :: proc(
	ui: ^UI,
	spans: []Span,
	options: Text_Options = {},
	loc := #caller_location,
) -> Result {
	id := make_id(ui, loc, options.key)
	if try_cull(ui, id, {width = options.width}) do return {id = id}

	box := Box {
		width = options.width,
		text = {
			font = options.font,
			size = options.size,
			color = options.color,
			weight = options.weight,
			line_height = options.line_height,
			mono = options.mono,
			dir = options.dir,
		},
		role = options.role,
	}
	new_node_idx := add_node(ui, id, .Text, box)
	node := &ui.nodes[new_node_idx]

	total_len := 0
	for span in spans {
		total_len += len(span.text)
	}

	text_buffer := make([]u8, total_len, ui.temp)
	span_copies := make([]Span, len(spans), ui.temp)
	at := 0
	for span, span_idx in spans {
		copy(text_buffer[at:], span.text)
		span_copies[span_idx] = span
		span_copies[span_idx].text = string(text_buffer[at:at + len(span.text)])
		at += len(span.text)
	}

	nt := node_text_mut(ui, node)
	nt.text = string(text_buffer)
	nt.spans = span_copies
	if !options.nowrap do node.bits += {.Wrap}
	node.text_align = options.align

	ui.last_id = id
	ui.last_node = new_node_idx
	sel_register(ui, new_node_idx)
	return interact(ui, id)
}

@(private)
rich_bidi :: proc(
	ui: ^UI,
	rich_layout: ^Rich_Layout,
	builder: ^Rich_Builder,
	dir: Text_Dir,
	allocator := context.allocator,
) {
	spans := rich_layout.spans
	total := 0
	for span in spans {
		total += len(span.text)
	}

	buffer := make([]u8, total, ui.temp)
	for span, span_idx in spans {
		invariant(rich_layout.base[span_idx] >= 0 && int(rich_layout.base[span_idx]) + len(span.text) <= total, "dui: rich span base overflows the text buffer")
		copy(buffer[rich_layout.base[span_idx]:], span.text)
	}
	text := string(buffer)

	levels := make([]u8, total, ui.temp)
	paras := make([dynamic][2]int, 0, 4, ui.temp)
	para_start := 0
	for {
		newline := strings.index_byte(text[para_start:], '\n')
		para_end := total
		if newline >= 0 do para_end = para_start + newline

		para_level := bidi_levels(
			text[para_start:para_end],
			dir,
			levels[para_start:para_end],
			ui.temp,
		)
		append(&paras, [2]int{para_start, int(para_level)})
		if newline < 0 do break

		levels[para_end] = para_level
		para_start = para_end + 1
	}

	frags := make([dynamic]Rich_Frag, 0, len(builder.frags) + 8, allocator)
	for &line in builder.lines {
		first := len(frags)
		line_frags := builder.frags[line.first:line.first + line.count]
		line.first = i32(first)
		if len(line_frags) == 0 do continue

		head := line_frags[0]
		tail := line_frags[len(line_frags) - 1]
		line_start := int(rich_layout.base[head.span] + head.start)
		line_end := int(rich_layout.base[tail.span] + tail.end)
		invariant(line_start <= line_end && line_end <= total, "dui: a rich line range is outside the bidi text")

		para_level: u8 = 0
		for para in paras {
			if para[0] <= line_start do para_level = u8(para[1])
		}
		line.rtl = para_level & 1 == 1

		trail := line_end
		for trail > line_start && is_break_space(text[trail - 1]) {
			trail -= 1
		}

		plain := !line.rtl
		for level in levels[line_start:trail] {
			if level != 0 {
				plain = false
				break
			}
		}
		if plain {
			append(&frags, ..line_frags)
			continue
		}

		for frag in line_frags {
			span_base := int(rich_layout.base[frag.span])
			at := int(frag.start)
			for at < int(frag.end) {
				level := para_level
				if span_base + at < trail {
					level = levels[span_base + at]
				}

				next := at + 1
				for next < int(frag.end) && span_base + next != trail {
					next_level := para_level
					if span_base + next < trail {
						next_level = levels[span_base + next]
					}
					if next_level != level do break

					next += 1
				}

				piece := Rich_Frag {
					span  = frag.span,
					start = i32(at),
					end   = i32(next),
					level = level,
				}
				append(&frags, piece)
				at = next
			}
		}

		pieces := frags[first:]
		bidi_reorder(pieces)

		pen: f32
		trail_w: f32
		for &piece in pieces {
			run := rich_layout.runs[piece.span]
			piece_text := spans[piece.span].text[piece.start:piece.end]
			piece.w = shape(ui, run.font, run.size, piece_text, piece.level & 1 == 1).width
			piece.x = pen
			pen += piece.w
			if int(rich_layout.base[piece.span] + piece.start) >= trail {
				trail_w += piece.w
			}
		}

		if line.rtl {
			for &piece in pieces {
				piece.x -= trail_w
			}
		}
		line.width = pen - trail_w
		line.count = i32(len(frags) - first)
	}
	delete(builder.frags)
	builder.frags = frags
}

// A rich text's layout for one width, kept for the next frames, which use it while its spans,
// style and width are unchanged. The layout reads nothing else but the fonts and how text
// shapes: a new font set or shape cache drops them all, and one that shaped a pending text is
// never kept.
Rich_Memo :: struct {
	frame:    u64,
	base:     Text_Style,
	spans:    [dynamic]Span,
	bytes:    [dynamic]u8,
	offsets:  [dynamic]i32,
	runs:     [dynamic]Rich_Run,
	frags:    [dynamic]Rich_Frag,
	lines:    [dynamic]Rich_Line,
	width:    f32,
	height:   f32,
	max_word: f32,
}

Rich_Memo_Key :: struct {
	id:    Id,
	max_w: u32,
}

Rich_Memos :: struct {
	by_key:    map[Rich_Memo_Key]^Rich_Memo,
	fonts:     Font_Set,
	bold_text: bool,
}

// layout_rich for a node's text, through its memo.
@(private)
layout_rich_node :: proc(ui: ^UI, node: ^Node, max_w: f32) -> ^Rich_Layout {
	nt := &ui.node_texts[node.text_idx]
	key := Rich_Memo_Key{node.id, transmute(u32)max_w}
	memo := ui.rich_memos.by_key[key]
	if memo != nil && !ui.check_skips && rich_memo_matches(memo, nt.spans, nt.style) {
		memo.frame = ui.frame
		rich_layout := new(Rich_Layout, ui.temp)
		rich_layout^ = {
			spans    = nt.spans,
			base     = memo.offsets[:],
			runs     = memo.runs[:],
			frags    = memo.frags[:],
			lines    = memo.lines[:],
			width    = memo.width,
			height   = memo.height,
			max_word = memo.max_word,
		}
		return rich_layout
	}

	rich_layout := layout_rich(ui, nt.spans, nt.style, max_w, ui.temp)
	if rich_memo_keepable(ui, nt.spans, nt.style, rich_layout) {
		if memo == nil {
			if ui.rich_memos.by_key == nil {
				ui.rich_memos.by_key = make(map[Rich_Memo_Key]^Rich_Memo, 64, ui.allocator)
			}
			memo = new(Rich_Memo, ui.allocator)
			ui.rich_memos.by_key[key] = memo
		}
		rich_memo_record(ui, memo, nt.spans, nt.style, rich_layout)
	} else if memo != nil {
		delete_key(&ui.rich_memos.by_key, key)
		rich_memo_free(ui, memo)
	}
	return rich_layout
}

@(private)
rich_memo_matches :: proc(memo: ^Rich_Memo, spans: []Span, base: Text_Style) -> bool {
	if memo.base != base || len(memo.spans) != len(spans) do return false

	for &saved, span_idx in memo.spans {
		span := &spans[span_idx]
		same := saved.style == span.style && saved.fill == span.fill && saved.underline == span.underline
		if !same || saved.text != span.text do return false
	}
	return true
}

// Whether every text it shaped is final, as a pending one shapes again later, and left to right,
// as rich_bidi shapes more.
@(private)
rich_memo_keepable :: proc(ui: ^UI, spans: []Span, base: Text_Style, rich_layout: ^Rich_Layout) -> bool {
	if base.dir == .RTL do return false

	final :: proc(ui: ^UI, font: Font, size: f32, text: string) -> bool {
		entry := ui.shapes[shape_key(font, size, text, false)]
		return entry != nil && !entry.shaped.pending && !entry.shaped.bidi
	}
	if !final(ui, resolve_font(ui, base), base.size, "") do return false

	for span, span_idx in spans {
		run := &rich_layout.runs[span_idx]
		if !final(ui, run.font, run.size, "") do return false

		text := span.text
		for len(text) > 0 {
			segment_end := strings.index_byte(text, '\n')
			if segment_end < 0 do segment_end = len(text)
			if segment_end > 0 && !final(ui, run.font, run.size, text[:segment_end]) do return false
			if segment_end == len(text) do break

			text = text[segment_end + 1:]
		}
	}
	return true
}

@(private)
rich_memo_record :: proc(ui: ^UI, memo: ^Rich_Memo, spans: []Span, base: Text_Style, rich_layout: ^Rich_Layout) {
	clear(&memo.bytes)
	for span in spans {
		append(&memo.bytes, span.text)
	}
	clear(&memo.spans)
	at := 0
	for span in spans {
		saved := span
		saved.text = string(memo.bytes[at:at + len(span.text)])
		append(&memo.spans, saved)
		at += len(span.text)
	}
	clear(&memo.offsets)
	append(&memo.offsets, ..rich_layout.base)
	clear(&memo.runs)
	append(&memo.runs, ..rich_layout.runs)
	clear(&memo.frags)
	append(&memo.frags, ..rich_layout.frags)
	clear(&memo.lines)
	append(&memo.lines, ..rich_layout.lines)
	memo.base = base
	memo.width = rich_layout.width
	memo.height = rich_layout.height
	memo.max_word = rich_layout.max_word
	memo.frame = ui.frame
}

@(private)
rich_memo_free :: proc(ui: ^UI, memo: ^Rich_Memo) {
	delete(memo.spans)
	delete(memo.bytes)
	delete(memo.offsets)
	delete(memo.runs)
	delete(memo.frags)
	delete(memo.lines)
	free(memo, ui.allocator)
}

// Drops the memos two frames went without, and all of them for a new font set.
@(private)
rich_memos_evict :: proc(ui: ^UI) {
	memos := &ui.rich_memos
	if memos.fonts != ui.fonts || memos.bold_text != ui.system.bold_text {
		rich_memos_clear(ui)
		memos.fonts = ui.fonts
		memos.bold_text = ui.system.bold_text
	}
	if len(memos.by_key) == 0 do return

	dead_keys: [dynamic]Rich_Memo_Key
	for key, memo in memos.by_key {
		if memo.frame + 2 >= ui.frame do continue

		if dead_keys == nil do dead_keys = make([dynamic]Rich_Memo_Key, 0, 16, ui.temp)
		append(&dead_keys, key)
	}
	for key in dead_keys {
		rich_memo_free(ui, memos.by_key[key])
		delete_key(&memos.by_key, key)
	}
}

@(private)
rich_memos_clear :: proc(ui: ^UI) {
	for _, memo in ui.rich_memos.by_key {
		rich_memo_free(ui, memo)
	}
	clear(&ui.rich_memos.by_key)
}

rich_memos_destroy :: proc(ui: ^UI) {
	rich_memos_clear(ui)
	delete(ui.rich_memos.by_key)
}
