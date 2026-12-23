package dui

import "core:mem"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"

// Frames a shape is kept without being drawn. Typing makes a new paragraph each key and the old
// one is never drawn again, so keeping shapes longer grows the cache by the paragraph per key.
SHAPE_MAX_AGE :: 2
SHAPE_FREE_CAP :: 1024
// The fast slots grow to four times the shapes in use, so few of them collide.
SHAPE_FAST_MIN :: 4096
SHAPE_FAST_MAX :: 1 << 18

Shape_Entry :: struct {
	shaped: Shaped,
	frame:  u64,
}

@(private)
shape_key :: #force_inline proc(font: Font, size: f32, text: string, rtl: bool) -> u64 {
	font_size_hash := mix(u64(font) + 7, u64(transmute(u32)size))
	key := mix(font_size_hash, hash_string(text)) ~ u64(len(text))
	if rtl do key = mix(key, 0x7a1)
	return key
}

shape :: proc(ui: ^UI, font: Font, size: f32, text: string, rtl := false) -> ^Shaped {
	key := shape_key(font, size, text, rtl)

	if len(ui.shape_fast) == 0 {
		ui.shape_fast = make([]Shape_Fast_Slot, SHAPE_FAST_MIN, ui.allocator)
	}
	slot := &ui.shape_fast[key & u64(len(ui.shape_fast) - 1)]
	if slot.entry != nil && slot.key == key {
		cached := slot.entry
		if !cached.shaped.pending {
			when DUI_ASSERTS {
				mapped, ok := ui.shapes[slot.key]
				invariant(ok && mapped == cached, "dui: shape fast slot disagrees with the shape map")
			}
			cached.frame = ui.frame
			return &cached.shaped
		}
	}

	if cached, ok := ui.shapes[key]; ok {
		if cached.shaped.pending && cached.frame != ui.frame && ui.host.shape != nil {
			clear(&cached.shaped.clusters)
			clear(&cached.shaped.segs)
			cached.shaped.width = 0
			cached.shaped.pending = false
			cached.shaped.measured = false
			ui.host.shape(ui.host.user, font, size, text, rtl, &cached.shaped)
			cached.shaped.rtl = rtl
		}

		cached.frame = ui.frame
		slot^ = {key, cached}
		return &cached.shaped
	}

	zone(.Shape)
	count(.Shape_Misses)
	count(.Shaped_Bytes, len(text))

	entry: ^Shape_Entry
	if len(ui.shape_free) > 0 {
		entry = pop(&ui.shape_free)
		clusters := entry.shaped.clusters
		segs := entry.shaped.segs
		clear(&clusters)
		clear(&segs)
		entry.shaped = {
			clusters = clusters,
			segs     = segs,
		}
	} else {
		entry = new(Shape_Entry, ui.allocator)
		entry.shaped.clusters = make([dynamic]Cluster, 0, len(text), ui.allocator)
	}
	if ui.host.shape != nil {
		ui.host.shape(ui.host.user, font, size, text, rtl, &entry.shaped)
	} else {
		fallback_shape(size, text, &entry.shaped, rtl)
	}
	entry.shaped.rtl = rtl
	entry.shaped.bidi = has_rtl(text)

	entry.frame = ui.frame
	ui.shapes[key] = entry
	if len(ui.shapes) * 4 > len(ui.shape_fast) && len(ui.shape_fast) < SHAPE_FAST_MAX {
		fast_size := len(ui.shape_fast) * 4
		delete(ui.shape_fast, ui.allocator)
		ui.shape_fast = make([]Shape_Fast_Slot, fast_size, ui.allocator)
	}
	ui.shape_fast[key & u64(len(ui.shape_fast) - 1)] = {key, entry}

	return &entry.shaped
}

fallback_shape :: proc(size: f32, text: string, out: ^Shaped, rtl := false) {
	advance := size * 0.55

	pen_x: f32
	for _, offset in text {
		append(&out.clusters, Cluster{offset = i32(offset), x = pen_x, w = advance})
		pen_x += advance
	}

	if rtl {
		for &cluster in out.clusters {
			cluster.x = pen_x - cluster.x - cluster.w
		}
	}

	out.width = pen_x
	out.ascent = size * 0.8
	out.descent = size * 0.2
}

@(private)
evict_shapes :: proc(ui: ^UI) {
	if len(ui.shapes) == 0 do return

	dead_keys: [dynamic]u64
	for key, entry in ui.shapes {
		if entry.frame + SHAPE_MAX_AGE < ui.frame {
			if dead_keys == nil do dead_keys = make([dynamic]u64, 0, 64, ui.temp)
			append(&dead_keys, key)
		}
	}

	if len(dead_keys) > 0 {
		for key in dead_keys {
			entry := ui.shapes[key]
			if len(ui.shape_fast) > 0 {
				slot := &ui.shape_fast[key & u64(len(ui.shape_fast) - 1)]
				if slot.entry == entry do slot^ = {}
			}
			delete_key(&ui.shapes, key)
			_, still_mapped := ui.shapes[key]
			invariant(!still_mapped, "dui: evicted shape is still in the shape map")
			if len(ui.shape_fast) > 0 {
				slot := &ui.shape_fast[key & u64(len(ui.shape_fast) - 1)]
				invariant(slot.entry != entry, "dui: evicted shape is still in a fast slot")
			}
			if len(ui.shape_free) < SHAPE_FREE_CAP &&
			   cap(entry.shaped.clusters) <= 128 &&
			   cap(entry.shaped.levels) == 0 &&
			   cap(entry.shaped.segs) <= 32 {
				append(&ui.shape_free, entry)
			} else {
				free_shape(ui, entry)
			}
		}

		// Rehash oversized map after large bursts (e.g. cold 20k-row frame) so evict_shapes
		// stops scanning 100k+ empty buckets every frame.
		if cap(ui.shapes) > 1024 && len(ui.shapes) * 8 < cap(ui.shapes) {
			fresh := make(map[u64]^Shape_Entry, max(len(ui.shapes) * 2, 256), ui.allocator)
			for key, entry in ui.shapes {
				fresh[key] = entry
			}
			delete(ui.shapes)
			ui.shapes = fresh
		}
	}
}

@(private)
shapes_clear :: proc(ui: ^UI) {
	ui.shape_epoch += 1
	layout_memos_clear(ui)
	rich_memos_clear(ui)
	for _, entry in ui.shapes {
		free_shape(ui, entry)
	}
	clear(&ui.shapes)
	for entry in ui.shape_free {
		free_shape(ui, entry)
	}
	clear(&ui.shape_free)
	if len(ui.shape_fast) > 0 do slice.zero(ui.shape_fast)
}

@(private)
free_shape :: proc(ui: ^UI, entry: ^Shape_Entry) {
	delete(entry.shaped.clusters)
	delete(entry.shaped.levels)
	delete(entry.shaped.segs)
	free(entry, ui.allocator)
}

Line :: struct {
	start:      int,
	end:        int,
	para_start: int,
	shape:      ^Shaped,
	x0:         f32,
	width:      f32,
	y:          f32,
	x:          f32,
	soft:       bool,
	rtl:        bool,
	runs:       []Bidi_Run,
}

Text_Layout :: struct {
	text:     string,
	font:     Font,
	size:     f32,
	line_h:   f32,
	ascent:   f32,
	descent:  f32,
	lines:    []Line,
	width:    f32,
	height:   f32,
	max_word: f32,
	single:   [1]Line,
	// Set for a text area, whose lines are here instead of in lines: read them with line_at.
	kept:     ^Field_Layout,
}

line_count :: #force_inline proc(text_layout: ^Text_Layout) -> int {
	if text_layout.kept != nil do return field_layout_count(text_layout.kept)

	return len(text_layout.lines)
}

line_at :: #force_inline proc(text_layout: ^Text_Layout, line_idx: int) -> Line {
	if text_layout.kept != nil do return field_layout_full_line(text_layout.kept, line_idx)

	return text_layout.lines[line_idx]
}

@(private)
is_break_space :: proc(b: u8) -> bool {
	return b == ' ' || b == '\t'
}

@(private)
is_cjk :: proc(r: rune) -> bool {
	return(
		(r >= 0x3000 && r <= 0x30ff) ||
		(r >= 0x3400 && r <= 0x4dbf) ||
		(r >= 0x4e00 && r <= 0x9fff) ||
		(r >= 0xac00 && r <= 0xd7af) ||
		(r >= 0xf900 && r <= 0xfaff) ||
		(r >= 0xff00 && r <= 0xffef) \
	)
}

@(private)
no_line_start :: proc(r: rune) -> bool {
	switch r {
	case ')', ']', '}', ',', '.', ':', ';', '!', '?', '/':
		return true
	case '、',
	     '。',
	     '，',
	     '．',
	     '：',
	     '；',
	     '？',
	     '！',
	     '」',
	     '』',
	     '）',
	     '〕',
	     '］',
	     '｝',
	     '〉',
	     '》',
	     '】',
	     '〙',
	     '〗',
	     '〟':
		return true
	case '’',
	     '”',
	     'ゝ',
	     'ゞ',
	     'ヽ',
	     'ヾ',
	     '々',
	     '〻',
	     '・',
	     '‥',
	     '…',
	     '％',
	     '\u200b':
		return true
	}
	return false
}

@(private)
no_line_end :: proc(r: rune) -> bool {
	switch r {
	case '(',
	     '[',
	     '{',
	     '「',
	     '『',
	     '（',
	     '〔',
	     '［',
	     '｛',
	     '〈',
	     '《',
	     '【',
	     '〘',
	     '〖',
	     '〝',
	     '‘',
	     '“':
		return true
	}
	return false
}

@(private)
can_break_between :: proc(before, after: rune) -> bool {
	if before == 0 || after == 0 || after == ' ' || after == '\t' {
		return false
	}

	if before == ' ' || before == '\t' || before == '\u200b' {
		return true
	}

	if no_line_start(after) || no_line_end(before) {
		return false
	}

	switch before {
	case '-', '\u2010', '\u2013', '\u2014':
		return true
	case '/':
		return after != '/' && !(after >= '0' && after <= '9')
	}

	if after == '\u2014' do return true

	return is_cjk(before) || is_cjk(after)
}

@(private)
alloc_text_layout :: #force_inline proc(ui: ^UI, allocator: mem.Allocator) -> ^Text_Layout {
	if allocator.procedure == ui.temp.procedure && allocator.data == ui.temp.data {
		if ui.tl_rem > 0 {
			p := ui.tl_cur
			ui.tl_cur = ui.tl_cur[1:]
			ui.tl_rem -= 1
			return p
		}
		return alloc_text_layout_slow(ui)
	}
	return new(Text_Layout, allocator)
}

@(private)
alloc_text_layout_slow :: proc(ui: ^UI) -> ^Text_Layout {
	SLAB :: 256
	bytes, err := mem.alloc_bytes_non_zeroed(
		SLAB * size_of(Text_Layout),
		align_of(Text_Layout),
		ui.temp,
	)
	if err != nil do return new(Text_Layout, ui.temp)
	base := ([^]Text_Layout)(raw_data(bytes))
	ui.tl_cur = base[1:]
	ui.tl_rem = SLAB - 1
	return base
}

// A single-line LTR text that needs no wrapping: its one line lives inside the layout.
@(private)
layout_line :: #force_inline proc(
	ui: ^UI,
	text: string,
	font: Font,
	size: f32,
	line_h: f32,
	shaped: ^Shaped,
	allocator: mem.Allocator,
) -> ^Text_Layout {
	text_layout := alloc_text_layout(ui, allocator)
	text_layout.text = text
	text_layout.font = font
	text_layout.size = size
	text_layout.line_h = line_h
	text_layout.ascent = shaped.ascent
	text_layout.descent = shaped.descent
	text_layout.height = line_h
	text_layout.single[0] = {
		shape = shaped,
	}
	if len(shaped.clusters) == 0 {
		text_layout.width = 0
		text_layout.max_word = 0
	} else {
		text_layout.width = shaped.trim_width
		text_layout.max_word = shaped.max_word
		text_layout.single[0].end = len(text)
		text_layout.single[0].x0 = shaped.x0
		text_layout.single[0].width = shaped.trim_width
	}
	if text_layout.ascent == 0 {
		empty_shape := shape(ui, font, size, "")
		text_layout.ascent = empty_shape.ascent
		text_layout.descent = empty_shape.descent
	}
	text_layout.lines = text_layout.single[:]
	return text_layout
}

layout_text :: proc(
	ui: ^UI,
	text: string,
	style: Text_Style,
	max_w: f32,
	allocator := context.allocator,
) -> ^Text_Layout {
	font := resolve_font(ui, style)
	line_h := line_height_of(style)

	// Fast path: single-line LTR text with no newline — inline Line inside Text_Layout (zero slice alloc!).
	newline := strings.index_byte(text, '\n')
	if newline < 0 && style.dir != .RTL {
		shaped := shape(ui, font, style.size, text)
		if !shaped.bidi {
			if !shaped.measured do measure_para(shaped, text)
			if len(shaped.clusters) == 0 || max_w <= 0 || shaped.extent <= max_w + 0.01 {
				return layout_line(ui, text, font, style.size, line_h, shaped, allocator)
			}

			// Single-paragraph wrapping LTR text (already shaped & measured!).
			text_layout := alloc_text_layout(ui, allocator)
			text_layout^ = {
				text    = text,
				font    = font,
				size    = style.size,
				line_h  = line_h,
				ascent  = shaped.ascent,
				descent = shaped.descent,
			}
			if text_layout.ascent == 0 {
				empty_s := shape(ui, font, style.size, "")
				text_layout.ascent = empty_s.ascent
				text_layout.descent = empty_s.descent
			}
			est_lines := max(4, int(shaped.extent / max(max_w, 1)) + 2)
			lines := make([dynamic]Line, 0, est_lines, allocator)
			wrap_para(ui, text_layout, &lines, text, 0, shaped, max_w)
			for &line, line_idx in lines {
				line.y = f32(line_idx) * line_h
				text_layout.width = max(text_layout.width, line.width)
			}
			text_layout.lines = lines[:]
			text_layout.height = f32(len(lines)) * line_h
			return text_layout
		}
	}

	text_layout := new(Text_Layout, allocator)
	text_layout.text = text
	text_layout.font = font
	text_layout.size = style.size
	text_layout.line_h = line_h

	lines := make([dynamic]Line, 0, 4, allocator)
	para_start := 0
	any_bidi := false
	first_para := true
	for {
		nl: int
		if first_para {
			nl = newline
			first_para = false
		} else {
			rel := strings.index_byte(text[para_start:], '\n')
			nl = para_start + rel if rel >= 0 else -1
		}

		para_end := nl
		if nl < 0 do para_end = len(text)

		para := text[para_start:para_end]
		shaped := shape(ui, text_layout.font, text_layout.size, para)
		if text_layout.ascent == 0 {
			text_layout.ascent = shaped.ascent
			text_layout.descent = shaped.descent
		}

		if style.dir == .RTL || shaped.bidi {
			bidi := shape_bidi(ui, text_layout.font, text_layout.size, para, style.dir)
			any_bidi = true
			first := len(lines)
			wrap_para(ui, text_layout, &lines, para, para_start, bidi, max_w)
			for &line in lines[first:] {
				bidi_line(ui, text_layout, &line, para, bidi, allocator)
			}
		} else {
			wrap_para(ui, text_layout, &lines, para, para_start, shaped, max_w)
		}

		if nl < 0 do break

		para_start = nl + 1
	}

	if text_layout.ascent == 0 {
		shaped := shape(ui, text_layout.font, text_layout.size, "")
		text_layout.ascent = shaped.ascent
		text_layout.descent = shaped.descent
	}

	for &line, line_idx in lines {
		invariant(line.start >= 0 && line.start <= line.end && line.end <= len(text), "dui: text layout line is out of bounds")
		invariant(line.para_start <= line.start, "dui: text layout line starts before its paragraph")
		if line_idx > 0 {
			invariant(line.start >= lines[line_idx - 1].end, "dui: text layout lines overlap or are out of order")
		}
		line.y = f32(line_idx) * text_layout.line_h
		text_layout.width = max(text_layout.width, line.width)
	}

	text_layout.lines = lines[:]
	text_layout.height = f32(len(lines)) * text_layout.line_h
	if any_bidi {
		align_text(text_layout, text_layout.width, .Start)
	}

	return text_layout
}

align_text :: #force_inline proc(text_layout: ^Text_Layout, w: f32, align: Align) {
	if (align == .Start || align == .Stretch) &&
	   len(text_layout.lines) == 1 &&
	   !text_layout.lines[0].rtl {
		text_layout.lines[0].x = 0
		return
	}
	if text_layout.kept != nil {
		text_layout.kept.align = align
		text_layout.kept.align_w = w
		return
	}
	for &line in text_layout.lines {
		align_line(&line, w, align)
	}
}

@(private)
align_line :: #force_inline proc(line: ^Line, w: f32, align: Align) {
	switch align {
	case .Start, .Stretch:
		line.x = 0
		if line.rtl do line.x = max(0, w - line.width)
	case .Center:
		line.x = (w - line.width) / 2
	case .End:
		line.x = w - line.width
		if line.rtl do line.x = 0
	}
}

@(private)
is_bidi :: #force_inline proc(line: Line) -> bool {
	return line.rtl || len(line.runs) > 0
}

@(private)
build_wrap_segs :: proc(shaped: ^Shaped, para: string, allocator: mem.Allocator) {
	clusters := shaped.clusters[:]
	if len(clusters) == 0 do return
	if shaped.segs.allocator.procedure == nil {
		shaped.segs = make([dynamic]Wrap_Seg, 0, max(8, len(clusters) / 6), allocator)
	} else {
		clear(&shaped.segs)
	}

	seg_start := 0
	vis_right: f32 = -1e30
	c0 := clusters[0]
	if !is_break_space(para[c0.offset]) {
		vis_right = c0.x + c0.w
	}

	for i in 1 ..< len(clusters) {
		prev := clusters[i - 1]
		cur := clusters[i]
		b0 := para[prev.offset]
		b1 := para[cur.offset]
		can_break := false
		if b0 < 0x80 && b1 < 0x80 {
			if b0 == ' ' || b0 == '\t' || b0 == '-' || b0 == '/' {
				can_break = can_break_between(rune(b0), rune(b1))
			}
		} else {
			before, _ := utf8.decode_rune_in_string(para[prev.offset:])
			after, _ := utf8.decode_rune_in_string(para[cur.offset:])
			can_break = can_break_between(before, after)
		}

		if can_break {
			append(
				&shaped.segs,
				Wrap_Seg {
					first = i32(seg_start),
					next = i32(i),
					start_x = clusters[seg_start].x,
					vis_right = vis_right,
				},
			)
			seg_start = i
			vis_right = -1e30
		}

		if !is_break_space(b1) {
			vis_right = max(vis_right, cur.x + cur.w)
		}
	}

	append(
		&shaped.segs,
		Wrap_Seg {
			first = i32(seg_start),
			next = i32(len(clusters)),
			start_x = clusters[seg_start].x,
			vis_right = vis_right,
		},
	)
	when DUI_ASSERTS {
		invariant(shaped.segs[0].first == 0, "dui: wrap segments do not start at the first cluster")
		for seg, seg_idx in shaped.segs {
			invariant(seg.first < seg.next, "dui: a wrap segment is empty")
			if seg_idx > 0 {
				invariant(seg.first == shaped.segs[seg_idx - 1].next, "dui: wrap segments do not tile the clusters")
			}
		}
	}
}

@(private)
wrap_para :: proc(
	ui: ^UI,
	text_layout: ^Text_Layout,
	lines: ^[dynamic]Line,
	para: string,
	para_start: int,
	shaped: ^Shaped,
	max_w: f32,
) {
	clusters := shaped.clusters[:]
	if len(clusters) == 0 {
		empty_line := Line {
			start      = para_start,
			end        = para_start,
			para_start = para_start,
			shape      = shaped,
		}
		append(lines, empty_line)
		return
	}

	if !shaped.measured do measure_para(shaped, para)
	text_layout.max_word = max(text_layout.max_word, shaped.max_word)

	// Wraps only where a cluster would end past max_w, so text that fits stays one line.
	if max_w <= 0 || shaped.extent <= max_w + 0.01 {
		emit_line(lines, para, para_start, shaped, 0, len(clusters), false)
		return
	}

	if len(shaped.segs) == 0 {
		build_wrap_segs(shaped, para, ui.allocator)
	}

	segs := shaped.segs[:]
	limit := max_w + 0.01
	line_start := 0
	origin_x := clusters[0].x
	s := 0
	for s < len(segs) {
		seg := segs[s]
		if seg.vis_right - origin_x <= limit {
			s += 1
			continue
		}

		seg_first := int(seg.first)
		if seg_first > line_start {
			emit_line(lines, para, para_start, shaped, line_start, seg_first, true)
			line_start = seg_first
			origin_x = seg.start_x
			continue
		}

		// Single segment wider than max_w: break by cluster inside [line_start ..< seg.next].
		seg_next := int(seg.next)
		for c := line_start + 1; c < seg_next; c += 1 {
			cl := clusters[c]
			if !is_break_space(para[cl.offset]) && cl.x + cl.w - origin_x > limit {
				emit_line(lines, para, para_start, shaped, line_start, c, true)
				line_start = c
				origin_x = cl.x
			}
		}
		s += 1
	}

	emit_line(lines, para, para_start, shaped, line_start, len(clusters), false)
}

// The shaped text's widest word and the width it takes on one line, kept with it in the shape
// cache: the same for every layout of it.
@(private)
measure_para :: proc(shaped: ^Shaped, para: string) {
	clusters := shaped.clusters[:]
	if len(clusters) == 0 {
		shaped.measured = true
		return
	}
	base_x := clusters[0].x
	max_word, extent: f32
	word_start := 0
	last_vis := -1
	for cluster_idx in 0 ..< len(clusters) {
		cluster := clusters[cluster_idx]
		b1 := para[cluster.offset]
		if is_break_space(b1) {
			word_width := cluster.x - clusters[word_start].x
			max_word = max(max_word, word_width)
			word_start = cluster_idx + 1
			continue
		}

		last_vis = cluster_idx
		extent = max(extent, cluster.x + cluster.w - base_x)
		if cluster_idx > word_start {
			previous := clusters[cluster_idx - 1]
			b0 := para[previous.offset]
			can_break := false
			if b0 < 0x80 && b1 < 0x80 {
				if b0 == '-' || b0 == '/' {
					can_break = can_break_between(rune(b0), rune(b1))
				}
			} else {
				before, _ := utf8.decode_rune_in_string(para[previous.offset:])
				after, _ := utf8.decode_rune_in_string(para[cluster.offset:])
				can_break = can_break_between(before, after)
			}
			if can_break {
				word_width := cluster.x - clusters[word_start].x
				max_word = max(max_word, word_width)
				word_start = cluster_idx
			}
		}

		if cluster_idx == len(clusters) - 1 {
			word_width := cluster.x + cluster.w - clusters[word_start].x
			max_word = max(max_word, word_width)
		}
	}

	shaped.x0 = base_x
	shaped.max_word = max_word
	shaped.extent = extent
	if last_vis >= 0 {
		shaped.trim_width = clusters[last_vis].x + clusters[last_vis].w - base_x
	} else {
		shaped.trim_width = 0
	}
	invariant(shaped.trim_width <= shaped.extent, "dui: trimmed width is wider than the paragraph extent")
	shaped.measured = true
}

@(private)
emit_line :: proc(
	lines: ^[dynamic]Line,
	para: string,
	para_start: int,
	shaped: ^Shaped,
	a, b: int,
	soft: bool,
) {
	clusters := shaped.clusters[:]
	invariant(a >= 0 && a < b && b <= len(clusters), "dui: line cluster range is out of bounds")
	start := int(clusters[a].offset)

	end := len(para)
	if b < len(clusters) {
		end = int(clusters[b].offset)
	}

	invariant(start <= end, "dui: a line ends before it starts")
	invariant(end <= len(para), "dui: a line ends past its paragraph")

	last := b - 1
	for last >= a && is_break_space(para[clusters[last].offset]) {
		last -= 1
	}

	width: f32 = 0
	if last >= a {
		width = clusters[last].x + clusters[last].w - clusters[a].x
	}
	invariant(width >= 0, "dui: a line has negative width")

	line := Line {
		start      = para_start + start,
		end        = para_start + end,
		para_start = para_start,
		shape      = shaped,
		x0         = clusters[a].x,
		width      = width,
		soft       = soft,
	}
	append(lines, line)
}

cluster_x :: proc(shaped: ^Shaped, rel: int) -> f32 {
	clusters := shaped.clusters[:]
	if shaped.rtl do return rtl_cluster_x(clusters, rel)

	// Left-to-right clusters come in offset order, so the first at or past rel is a binary search.
	lo := 0
	hi := len(clusters)
	for lo < hi {
		mid := (lo + hi) / 2
		if int(clusters[mid].offset) < rel {
			lo = mid + 1
		} else {
			hi = mid
		}
	}

	return cluster_x_at(clusters, rel, lo)
}

// The x of rel in left-to-right clusters, given lo, the first cluster at or past it.
@(private)
cluster_x_at :: #force_inline proc(clusters: []Cluster, rel: int, lo: int) -> f32 {
	if lo < len(clusters) {
		cluster := clusters[lo]
		if int(cluster.offset) == rel do return cluster.x
		if lo == 0 do return 0

		previous := clusters[lo - 1]
		span := int(cluster.offset - previous.offset)
		if span <= 0 do return previous.x

		return previous.x + previous.w * f32(rel - int(previous.offset)) / f32(span)
	}

	if len(clusters) == 0 do return 0

	last := clusters[len(clusters) - 1]
	return last.x + last.w
}

// offset_x for offsets that never go back, as when walking a line: cluster_idx keeps where the
// last one was, so a walk costs one pass over the clusters rather than a search each.
@(private)
offset_x_forward :: proc(line: Line, offset: int, cluster_idx: ^int) -> f32 {
	if is_bidi(line) || line.shape.rtl do return offset_x(line, offset)

	clusters := line.shape.clusters[:]
	rel := offset - line.para_start
	lo := cluster_idx^
	invariant(lo == 0 || int(clusters[lo - 1].offset) < rel, "dui: offset_x_forward went back")
	for lo < len(clusters) && int(clusters[lo].offset) < rel {
		lo += 1
	}
	cluster_idx^ = lo
	return line.x + cluster_x_at(clusters, rel, lo) - line.x0
}

@(private)
rtl_cluster_x :: proc(clusters: []Cluster, rel: int) -> f32 {
	for cluster, cluster_idx in clusters {
		if int(cluster.offset) == rel {
			return cluster.x + cluster.w
		}

		if int(cluster.offset) > rel {
			if cluster_idx == 0 do return cluster.x + cluster.w

			previous := clusters[cluster_idx - 1]
			span := int(cluster.offset - previous.offset)
			if span <= 0 do return previous.x + previous.w

			return(
				previous.x +
				previous.w -
				previous.w * f32(rel - int(previous.offset)) / f32(span) \
			)
		}
	}

	if len(clusters) == 0 do return 0

	last := clusters[len(clusters) - 1]
	return last.x
}

@(private)
run_x :: proc(run: Bidi_Run, offset: int) -> f32 {
	return run.x + cluster_x(run.shape, offset - run.start)
}

@(private)
run_offset_at :: proc(run: Bidi_Run, x: f32) -> int {
	local := x - run.x
	rtl := run.shape.rtl
	for cluster in run.shape.clusters {
		middle := cluster.x + cluster.w / 2
		if (!rtl && local < middle) || (rtl && local > middle) {
			return run.start + int(cluster.offset)
		}
	}

	return run.end
}

@(private)
offset_x :: proc(line: Line, offset: int, after := false) -> f32 {
	if !is_bidi(line) {
		return line.x + cluster_x(line.shape, offset - line.para_start) - line.x0
	}

	target := offset
	if offset > line.start && !(after && offset < line.end) {
		target = offset - 1
	}

	for run in line.runs {
		if target >= run.start && target < run.end {
			return line.x + run_x(run, offset)
		}
	}

	if offset <= line.start {
		start_edge: f32 = 0
		if line.rtl do start_edge = line.width

		return line.x + start_edge
	}

	end_edge := line.width
	if line.rtl do end_edge = 0

	return line.x + end_edge
}

range_spans :: proc(
	text_layout: ^Text_Layout,
	line_idx: int,
	lo, hi: int,
	allocator := context.temp_allocator,
) -> [][2]f32 {
	line := line_at(text_layout, line_idx)
	start := max(lo, line.start)
	end := min(hi, line.end)
	if start >= end do return nil

	if !is_bidi(line) {
		spans := make([][2]f32, 1, allocator)
		spans[0] = {offset_x(line, start), offset_x(line, end)}
		return spans
	}

	spans := make([dynamic][2]f32, 0, len(line.runs), allocator)
	for run in line.runs {
		run_start := max(start, run.start)
		run_end := min(end, run.end)
		if run_start >= run_end do continue

		a := line.x + run_x(run, run_start)
		b := line.x + run_x(run, run_end)
		span := [2]f32{min(a, b), max(a, b)}
		span_count := len(spans)
		if span_count > 0 && abs(spans[span_count - 1][1] - span[0]) < 0.01 {
			spans[span_count - 1][1] = span[1]
		} else {
			append(&spans, span)
		}
	}

	return spans[:]
}

// The last line that starts at or before offset.
line_of :: proc(text_layout: ^Text_Layout, offset: int) -> int {
	if text_layout.kept != nil do return field_layout_row(text_layout.kept, offset)

	lo := 0
	hi := len(text_layout.lines)
	for lo < hi {
		mid := (lo + hi) / 2
		if text_layout.lines[mid].start <= offset {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return max(0, lo - 1)
}

@(private)
line_of_affine :: proc(text_layout: ^Text_Layout, offset: int, upstream: bool) -> int {
	line_idx := line_of(text_layout, offset)
	if upstream && line_idx > 0 && line_at(text_layout, line_idx).start == offset {
		previous := line_at(text_layout, line_idx - 1)
		if previous.soft && previous.end == offset {
			return line_idx - 1
		}
	}

	return line_idx
}

caret_pos :: proc(
	text_layout: ^Text_Layout,
	offset: int,
	upstream := false,
	after := false,
) -> Vec2 {
	if line_count(text_layout) == 0 do return {}

	line_idx := line_of_affine(text_layout, offset, upstream)
	line := line_at(text_layout, line_idx)
	return {offset_x(line, offset, after), line.y}
}

line_x :: proc(text_layout: ^Text_Layout, line_idx: int, offset: int) -> f32 {
	return offset_x(line_at(text_layout, line_idx), offset)
}

offset_at :: proc(text_layout: ^Text_Layout, pos: Vec2) -> int {
	offset, _ := offset_at_affine(text_layout, pos)
	return offset
}

@(private)
offset_at_affine :: proc(text_layout: ^Text_Layout, pos: Vec2) -> (int, bool) {
	if line_count(text_layout) == 0 do return 0, false

	line_idx := clamp(int(pos.y / text_layout.line_h), 0, line_count(text_layout) - 1)
	if pos.y < 0 do line_idx = 0

	return offset_in_line_affine(text_layout, line_idx, pos.x)
}

offset_in_line :: proc(text_layout: ^Text_Layout, line_idx: int, x: f32) -> int {
	offset, _ := offset_in_line_affine(text_layout, line_idx, x)
	return offset
}

@(private)
offset_in_line_affine :: proc(text_layout: ^Text_Layout, line_idx: int, x: f32) -> (int, bool) {
	line := line_at(text_layout, line_idx)
	if is_bidi(line) do return bidi_offset_in_line(text_layout, line, x)

	clusters := line.shape.clusters[:]
	rel_start := line.start - line.para_start
	rel_end := line.end - line.para_start
	shape_x := x - line.x + line.x0

	last := -1
	for cluster in clusters {
		cluster_offset := int(cluster.offset)
		if cluster_offset < rel_start || cluster_offset >= rel_end do continue

		if shape_x < cluster.x + cluster.w / 2 {
			return line.para_start + cluster_offset, false
		}
		last = cluster_offset
	}

	if line.soft && last >= 0 {
		if is_break_space(text_layout.text[line.para_start + last]) {
			return line.para_start + last, false
		}

		return line.end, true
	}

	return line.end, false
}

@(private)
bidi_offset_in_line :: proc(text_layout: ^Text_Layout, line: Line, x: f32) -> (int, bool) {
	if len(line.runs) == 0 do return line.start, false

	local := x - line.x
	offset := line.end
	for run, run_idx in line.runs {
		if local < run.x + run.w || run_idx == len(line.runs) - 1 {
			offset = run_offset_at(run, local)
			offset = edge_offset(line, run_idx, offset)
			break
		}
	}

	if offset == line.end && line.soft && line.end > line.start {
		if is_break_space(text_layout.text[line.end - 1]) {
			return line.end - 1, false
		}

		return line.end, true
	}

	return offset, false
}

visual_step :: proc(
	text_layout: ^Text_Layout,
	offset: int,
	upstream: bool,
	right: bool,
	after := false,
) -> (
	int,
	bool,
	bool,
) {
	if line_count(text_layout) == 0 do return offset, false, false

	line_idx := line_of_affine(text_layout, offset, upstream)
	line := line_at(text_layout, line_idx)
	if !is_bidi(line) do return offset, false, false

	text := text_layout.text
	here := offset_x(line, offset, after)
	best := -1
	best_after := false
	best_x: f32
	for at := line.start; at <= line.end; at = next_grapheme(text, at) {
		if at == line.end && line.soft do break

		before_x := offset_x(line, at)
		after_x := offset_x(line, at, true)
		for side in 0 ..< 2 {
			x := before_x
			if side == 1 do x = after_x

			if side == 1 && abs(after_x - before_x) < 0.01 do continue

			ahead := x < here - 0.01
			if right do ahead = x > here + 0.01

			if !ahead do continue

			nearer := x > best_x + 0.01
			if right do nearer = x < best_x - 0.01

			closer := best < 0 || nearer
			tie := best >= 0 && abs(x - best_x) <= 0.01 && abs(at - offset) < abs(best - offset)
			if closer || tie {
				best = at
				best_after = side == 1
				best_x = x
			}
		}

		if at >= line.end do break
	}

	if best >= 0 do return best, best_after, true

	target: int
	if right != line.rtl {
		target = next_grapheme(text, offset)
	} else {
		target = prev_grapheme(text, offset)
	}

	if target != offset && line_of(text_layout, target) != line_idx {
		return target, false, true
	}

	return offset, after, true
}

line_is_rtl :: proc(text_layout: ^Text_Layout, offset: int, upstream := false) -> bool {
	if line_count(text_layout) == 0 do return false

	line_idx := line_of_affine(text_layout, offset, upstream)
	return line_at(text_layout, line_idx).rtl
}

@(private)
edge_offset :: proc(line: Line, run_idx: int, offset: int) -> int {
	run := line.runs[run_idx]
	run_offset_x := run_x(run, offset)
	if abs(offset_x(line, offset) - line.x - run_offset_x) < 0.01 {
		return offset
	}

	neighbor := -1
	if abs(run_offset_x - run.x) < 0.01 && run_idx > 0 {
		neighbor = run_idx - 1
	} else if abs(run_offset_x - run.x - run.w) < 0.01 && run_idx + 1 < len(line.runs) {
		neighbor = run_idx + 1
	}
	if neighbor < 0 do return offset

	other := line.runs[neighbor]
	left_edge := neighbor > run_idx
	candidate := other.start
	if left_edge == (other.level & 1 == 1) do candidate = other.end

	if abs(offset_x(line, candidate) - line.x - run_offset_x) < 0.01 {
		return candidate
	}

	return offset
}
