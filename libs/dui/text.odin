package dui

import "core:unicode/utf8"

// Frames a shape is kept without being drawn. Typing makes a new paragraph each key and the old
// one is never drawn again, so keeping shapes longer grows the cache by the paragraph per key.
SHAPE_MAX_AGE :: 2

Shape_Entry :: struct {
	shaped: Shaped,
	frame:  u64,
}

shape :: proc(ui: ^UI, font: Font, size: f32, text: string, rtl := false) -> ^Shaped {
	font_size_hash := mix(u64(font) + 7, u64(transmute(u32)size))
	key := mix(font_size_hash, hash_string(text)) ~ u64(len(text))
	if rtl do key = mix(key, 0x7a1)

	if cached, ok := ui.shapes[key]; ok {
		if cached.shaped.pending && cached.frame != ui.frame && ui.host.shape != nil {
			clear(&cached.shaped.clusters)
			cached.shaped.width = 0
			cached.shaped.pending = false
			cached.shaped.measured = false
			ui.host.shape(ui.host.user, font, size, text, rtl, &cached.shaped)
			cached.shaped.rtl = rtl
		}

		cached.frame = ui.frame
		return &cached.shaped
	}

	zone(.Shape)
	count(.Shape_Misses)
	count(.Shaped_Bytes, len(text))

	entry := new(Shape_Entry, ui.allocator)
	entry.shaped.clusters = make([dynamic]Cluster, 0, len(text), ui.allocator)
	if ui.host.shape != nil {
		ui.host.shape(ui.host.user, font, size, text, rtl, &entry.shaped)
	} else {
		fallback_shape(size, text, &entry.shaped, rtl)
	}
	entry.shaped.rtl = rtl
	entry.shaped.bidi = has_rtl(text)

	entry.frame = ui.frame
	ui.shapes[key] = entry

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
	dead_keys := make([dynamic]u64, 0, 64, ui.temp)
	for key, entry in ui.shapes {
		if entry.frame + SHAPE_MAX_AGE < ui.frame {
			append(&dead_keys, key)
		}
	}

	for key in dead_keys {
		free_shape(ui, ui.shapes[key])
		delete_key(&ui.shapes, key)
	}
}

@(private)
shapes_clear :: proc(ui: ^UI) {
	for _, entry in ui.shapes {
		free_shape(ui, entry)
	}
	clear(&ui.shapes)
}

@(private)
free_shape :: proc(ui: ^UI, entry: ^Shape_Entry) {
	delete(entry.shaped.clusters)
	delete(entry.shaped.levels)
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

layout_text :: proc(
	ui: ^UI,
	text: string,
	style: Text_Style,
	max_w: f32,
	allocator := context.allocator,
) -> ^Text_Layout {
	text_layout := new(Text_Layout, allocator)
	text_layout.text = text
	text_layout.font = resolve_font(ui, style)
	text_layout.size = style.size
	text_layout.line_h = line_height_of(style)

	lines := make([dynamic]Line, 0, 4, allocator)
	para_start := 0
	any_bidi := false
	for {
		newline := -1
		for offset in para_start ..< len(text) {
			if text[offset] == '\n' {
				newline = offset
				break
			}
		}

		para_end := newline
		if newline < 0 do para_end = len(text)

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
			wrap_para(text_layout, &lines, para, para_start, bidi, max_w)
			for &line in lines[first:] {
				bidi_line(ui, text_layout, &line, para, bidi, allocator)
			}
		} else {
			wrap_para(text_layout, &lines, para, para_start, shaped, max_w)
		}

		if newline < 0 do break

		para_start = newline + 1
	}

	if text_layout.ascent == 0 {
		shaped := shape(ui, text_layout.font, text_layout.size, "")
		text_layout.ascent = shaped.ascent
		text_layout.descent = shaped.descent
	}

	for &line, line_idx in lines {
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

align_text :: proc(text_layout: ^Text_Layout, w: f32, align: Align) {
	for &line in text_layout.lines {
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
}

@(private)
is_bidi :: #force_inline proc(line: Line) -> bool {
	return line.rtl || len(line.runs) > 0
}

@(private)
wrap_para :: proc(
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

	line_start := 0
	break_at := -1
	cluster_idx := 0
	for cluster_idx < len(clusters) {
		cluster := clusters[cluster_idx]
		cluster_byte := para[cluster.offset]
		is_space := is_break_space(cluster_byte)

		if cluster_idx > line_start {
			previous := clusters[cluster_idx - 1]
			before, _ := utf8.decode_rune_in_string(para[previous.offset:])
			after, _ := utf8.decode_rune_in_string(para[cluster.offset:])
			if can_break_between(before, after) {
				break_at = cluster_idx - 1
			}
		}

		right := cluster.x + cluster.w - clusters[line_start].x
		overflows := max_w > 0 && !is_space && right > max_w + 0.01
		if overflows && cluster_idx > line_start {
			wrap_at := cluster_idx
			if break_at >= line_start do wrap_at = break_at + 1

			emit_line(lines, para, para_start, shaped, line_start, wrap_at, true)
			line_start = wrap_at
			break_at = -1
			cluster_idx = wrap_at
			continue
		}

		cluster_idx += 1
	}

	emit_line(lines, para, para_start, shaped, line_start, len(clusters), false)
}

// The shaped text's widest word and the width it takes on one line, kept with it in the shape
// cache: the same for every layout of it.
@(private)
measure_para :: proc(shaped: ^Shaped, para: string) {
	clusters := shaped.clusters[:]
	max_word, extent: f32
	word_start := 0
	for cluster_idx in 0 ..< len(clusters) {
		cluster := clusters[cluster_idx]
		if is_break_space(para[cluster.offset]) {
			word_width := cluster.x - clusters[word_start].x
			max_word = max(max_word, word_width)
			word_start = cluster_idx + 1
			continue
		}

		extent = max(extent, cluster.x + cluster.w - clusters[0].x)
		if cluster_idx > word_start {
			previous := clusters[cluster_idx - 1]
			before, _ := utf8.decode_rune_in_string(para[previous.offset:])
			after, _ := utf8.decode_rune_in_string(para[cluster.offset:])
			if can_break_between(before, after) {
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

	shaped.max_word = max_word
	shaped.extent = extent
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
	start := int(clusters[a].offset)

	end := len(para)
	if b < len(clusters) {
		end = int(clusters[b].offset)
	}

	last := b - 1
	for last >= a && is_break_space(para[clusters[last].offset]) {
		last -= 1
	}

	width: f32 = 0
	if last >= a {
		width = clusters[last].x + clusters[last].w - clusters[a].x
	}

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
	line := text_layout.lines[line_idx]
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

line_of :: proc(text_layout: ^Text_Layout, offset: int) -> int {
	line_count := len(text_layout.lines)
	for line_idx in 0 ..< line_count {
		has_next := line_idx + 1 < line_count
		if has_next && offset >= text_layout.lines[line_idx + 1].start do continue

		return line_idx
	}

	return max(0, line_count - 1)
}

@(private)
line_of_affine :: proc(text_layout: ^Text_Layout, offset: int, upstream: bool) -> int {
	line_idx := line_of(text_layout, offset)
	if upstream && line_idx > 0 && text_layout.lines[line_idx].start == offset {
		previous := text_layout.lines[line_idx - 1]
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
	if len(text_layout.lines) == 0 do return {}

	line_idx := line_of_affine(text_layout, offset, upstream)
	line := text_layout.lines[line_idx]
	return {offset_x(line, offset, after), line.y}
}

line_x :: proc(text_layout: ^Text_Layout, line_idx: int, offset: int) -> f32 {
	return offset_x(text_layout.lines[line_idx], offset)
}

offset_at :: proc(text_layout: ^Text_Layout, pos: Vec2) -> int {
	offset, _ := offset_at_affine(text_layout, pos)
	return offset
}

@(private)
offset_at_affine :: proc(text_layout: ^Text_Layout, pos: Vec2) -> (int, bool) {
	if len(text_layout.lines) == 0 do return 0, false

	line_idx := clamp(int(pos.y / text_layout.line_h), 0, len(text_layout.lines) - 1)
	if pos.y < 0 do line_idx = 0

	return offset_in_line_affine(text_layout, line_idx, pos.x)
}

offset_in_line :: proc(text_layout: ^Text_Layout, line_idx: int, x: f32) -> int {
	offset, _ := offset_in_line_affine(text_layout, line_idx, x)
	return offset
}

@(private)
offset_in_line_affine :: proc(text_layout: ^Text_Layout, line_idx: int, x: f32) -> (int, bool) {
	line := text_layout.lines[line_idx]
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
	if len(text_layout.lines) == 0 do return offset, false, false

	line_idx := line_of_affine(text_layout, offset, upstream)
	line := text_layout.lines[line_idx]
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
	if len(text_layout.lines) == 0 do return false

	line_idx := line_of_affine(text_layout, offset, upstream)
	return text_layout.lines[line_idx].rtl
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
