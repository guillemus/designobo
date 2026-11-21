package ui

import "../platform"
import "../render"
import "../theme"
import "base:runtime"
import "core:hash"
import "core:strings"
import "core:unicode/utf8"
import sdl "vendor:sdl3"

Variant :: enum u8 {
	Body,
	Meta,
	Label,
	Compact,
	Emphasis,
	Title,
	Heading,
	Display,
}

Tone :: enum u8 {
	Ink,
	Secondary,
	Muted,
	Faint,
	Accent,
	Danger,
	Warning,
	On_Accent,
	Inverse,
}

Weight :: enum u8 {
	Regular,
	Medium,
	Semibold,
	Heading,
	Bold,
}

Text :: struct {
	variant: Variant,
	weight:  Weight,
	tone:    Tone,
	color:   Color,
	size:    f32,
	align:   Align,
	lines:   int,
	static:  bool,
	nowrap:  bool,
	width:   Size,
	key:     int,
	role:    string,
}

Style :: struct {
	size, line: f32,
	weight:     Weight,
	color:      Color,
}

TYPE := [Variant]theme.Type {
	.Body     = theme.TYPE_BODY,
	.Meta     = theme.TYPE_META,
	.Label    = theme.TYPE_LABEL,
	.Compact  = theme.TYPE_COMPACT,
	.Emphasis = theme.TYPE_EMPHASIS,
	.Title    = theme.TYPE_TITLE,
	.Heading  = theme.TYPE_HEADING,
	.Display  = theme.TYPE_DISPLAY,
}

WEIGHTS := [Weight]i32 {
	.Regular  = theme.WEIGHT_REGULAR,
	.Medium   = theme.WEIGHT_MEDIUM,
	.Semibold = theme.WEIGHT_SEMIBOLD,
	.Heading  = theme.WEIGHT_HEADING,
	.Bold     = theme.WEIGHT_BOLD,
}

@(private)
ELLIPSIS :: "…"

@(private)
UNLIMITED_LINES :: 1 << 30

tone_color :: proc(tone: Tone) -> Color {
	switch tone {
	case .Ink:
		return theme.INK
	case .Secondary:
		return theme.INK_SECONDARY
	case .Muted:
		return theme.MUTED
	case .Faint:
		return theme.FAINT
	case .Accent:
		return theme.ACCENT
	case .Danger:
		return theme.DANGER
	case .Warning:
		return theme.WARNING
	case .On_Accent:
		return theme.WHITE
	case .Inverse:
		return theme.CANVAS
	}
	return theme.INK
}

resolve :: proc(text_style: Text) -> Style {
	variant_type := TYPE[text_style.variant]
	color := tone_color(text_style.tone)
	if text_style.color.a > 0 {
		color = text_style.color
	}

	style := Style {
		size   = variant_type.size,
		line   = variant_type.line_height,
		weight = text_style.weight,
		color  = color,
	}
	if text_style.size > 0 {
		style.line = text_style.size * variant_type.line_height / variant_type.size
		style.size = text_style.size
	}

	return style
}

font_of :: proc(weight: Weight) -> int {
	return render.font_intern(theme.FONT, WEIGHTS[weight], false)
}

measure :: proc(content: string, text_style := Text{}) -> f32 {
	if content == "" {
		return 0
	}

	style := resolve(text_style)
	shaped := render.shape_plain(font_of(style.weight), content)
	width: f32
	for glyph in render.shaped_glyphs(shaped) {
		width += glyph.advance
	}

	return width * style.size
}

Line :: struct {
	para_start, para_end:   i32,
	glyph_start, glyph_end: i32,
	byte_start, byte_end:   i32,
	w:                      f32,
	ellipsis:               bool,
}

@(private)
para_glyphs :: proc(font: int, content: string, para_start, para_end: i32) -> (render.Shaped, []render.Shaped_Glyph) {
	shaped := render.shape_plain(font, content[para_start:para_end])
	return shaped, render.shaped_glyphs(shaped)
}

@(private)
text_fit :: proc(node: ^Node) {
	style := node.style
	font := font_of(style.weight)
	preferred_w, widest_word_w: f32
	para_count := 0
	para_start := 0
	for {
		newline := strings.index_byte(node.text[para_start:], '\n')
		para_end := len(node.text)
		if newline >= 0 {
			para_end = para_start + newline
		}
		para_count += 1

		_, glyphs := para_glyphs(font, node.text, i32(para_start), i32(para_end))
		para_w, word_w: f32
		trailing_space_w: f32
		for glyph, i in glyphs {
			if i > 0 && .Break_Before in glyph.flags {
				widest_word_w = max(widest_word_w, word_w)
				word_w = 0
			}

			advance := glyph.advance * style.size
			if .Space in glyph.flags {
				trailing_space_w += advance
			} else {
				word_w += trailing_space_w + advance
				para_w += trailing_space_w + advance
				trailing_space_w = 0
			}
		}
		widest_word_w = max(widest_word_w, word_w)
		preferred_w = max(preferred_w, para_w)

		if newline < 0 {
			break
		}
		para_start = para_end + 1
	}

	node.preferred_w = preferred_w
	node.w = preferred_w
	if node.wrap {
		node.min_w = min(widest_word_w, preferred_w)
	} else if node.ellipsis {
		ellipsis_w := measure(ELLIPSIS, {weight = style.weight, size = style.size})
		node.min_w = min(ellipsis_w, preferred_w)
	} else {
		node.min_w = preferred_w
	}

	line_count := 1
	if node.wrap {
		line_count = para_count
	}
	if node.max_lines > 0 {
		line_count = min(line_count, node.max_lines)
	}
	node.h = f32(line_count) * style.line
	node.min_h = node.h
}

@(private)
text_wrap :: proc(node: ^Node) {
	style := node.style
	font := font_of(style.weight)
	node.first_line = i32(len(tick.lines))
	max_w := node.w + SIZE_EPSILON
	ellipsis_w := measure(ELLIPSIS, {weight = style.weight, size = style.size})

	line_limit := 1
	if node.max_lines > 0 {
		line_limit = node.max_lines
	} else if node.wrap {
		line_limit = UNLIMITED_LINES
	}

	para_start := 0
	done := false
	for !done {
		newline := strings.index_byte(node.text[para_start:], '\n')
		para_end := len(node.text)
		if newline >= 0 {
			para_end = para_start + newline
		}
		if !node.wrap {
			para_end = len(node.text)
		}

		_, glyphs := para_glyphs(font, node.text, i32(para_start), i32(para_end))
		glyph_count := len(glyphs)
		line_start := 0
		for line_start < glyph_count || (line_start == 0 && glyph_count == 0) {
			if glyph_count == 0 {
				empty_line := Line {
					para_start = i32(para_start),
					para_end   = i32(para_end),
					byte_start = i32(para_start),
					byte_end   = i32(para_start),
				}
				append(&tick.lines, empty_line)
				break
			}

			lines_so_far := int(i32(len(tick.lines)) - node.first_line)
			is_last_allowed_line := lines_so_far == line_limit - 1
			if is_last_allowed_line || !node.wrap {
				full_w: f32
				for glyph in glyphs[line_start:] {
					full_w += glyph.advance * style.size
				}

				has_more_paras := newline >= 0 && node.wrap
				overflows := full_w > max_w
				cut := glyph_count
				line_w := full_w
				has_ellipsis := false
				if overflows || (has_more_paras && is_last_allowed_line) {
					has_ellipsis = overflows || has_more_paras
					if has_ellipsis {
						line_w = 0
						cut = line_start
						for i in line_start ..< glyph_count {
							advance := glyphs[i].advance * style.size
							if line_w + advance + ellipsis_w > max_w && i > line_start {
								break
							}
							line_w += advance
							cut = i + 1
						}

						for cut > line_start && (.Space in glyphs[cut - 1].flags) {
							cut -= 1
							line_w -= glyphs[cut].advance * style.size
						}

						if line_w + ellipsis_w > max_w && cut == line_start + 1 && overflows {
							cut = line_start
							line_w = 0
						}
					}
				}

				last_line := make_line(glyphs, para_start, para_end, line_start, cut, line_w, has_ellipsis, style.size)
				append(&tick.lines, last_line)
				if has_ellipsis || !node.wrap {
					done = true
				}
				break
			}

			line_w, w_at_break: f32
			break_at := -1
			glyph_index := line_start
			cut := glyph_count
			for glyph_index < glyph_count {
				glyph := glyphs[glyph_index]
				if glyph_index > line_start && .Break_Before in glyph.flags {
					break_at = glyph_index
					w_at_break = line_w
				}

				advance := glyph.advance * style.size
				too_wide := .Space not_in glyph.flags && line_w + advance > max_w && glyph_index > line_start
				if too_wide {
					cut = glyph_index
					if break_at > line_start {
						cut = break_at
					}
					break
				}

				line_w += advance
				glyph_index += 1
			}

			if cut == glyph_count {
				full_line := make_line(
					glyphs,
					para_start,
					para_end,
					line_start,
					glyph_count,
					line_w,
					false,
					style.size,
				)
				append(&tick.lines, full_line)
				line_start = glyph_count
			} else {
				wrapped_w := line_w
				if break_at > line_start && cut == break_at {
					wrapped_w = w_at_break
				}
				wrapped_line := make_line(glyphs, para_start, para_end, line_start, cut, wrapped_w, false, style.size)
				append(&tick.lines, wrapped_line)
				line_start = cut
			}
		}

		if done || newline < 0 {
			break
		}
		para_start = para_end + 1
	}

	node.line_count = i32(len(tick.lines)) - node.first_line
	node.h = f32(max(node.line_count, 1)) * style.line
	if node.el.height.kind == .Fixed {
		node.h = node.el.height.value
	}
}

@(private)
make_line :: proc(
	glyphs: []render.Shaped_Glyph,
	para_start, para_end, glyph_start, glyph_end: int,
	width: f32,
	has_ellipsis: bool,
	size: f32,
) -> Line {
	width := width
	glyph_end := glyph_end
	for glyph_end > glyph_start && (.Space in glyphs[glyph_end - 1].flags) {
		glyph_end -= 1
		width -= glyphs[glyph_end].advance * size
	}

	byte_start := para_end
	if glyph_start < len(glyphs) {
		byte_start = para_start + int(glyphs[glyph_start].cluster)
	}
	byte_end := para_end
	if glyph_end < len(glyphs) {
		byte_end = para_start + int(glyphs[glyph_end].cluster)
	}
	if glyph_end <= glyph_start {
		byte_end = byte_start
	}

	return Line {
		para_start = i32(para_start),
		para_end = i32(para_end),
		glyph_start = i32(glyph_start),
		glyph_end = i32(glyph_end),
		byte_start = i32(byte_start),
		byte_end = i32(byte_end),
		w = max(width, 0),
		ellipsis = has_ellipsis,
	}
}

line_x :: proc(node: ^Node, text_line: Line) -> f32 {
	ellipsis_w: f32
	if text_line.ellipsis {
		ellipsis_w = measure(ELLIPSIS, {weight = node.style.weight, size = node.style.size})
	}
	return line_x_with(node, text_line, ellipsis_w)
}

@(private)
line_x_with :: proc(node: ^Node, text_line: Line, ellipsis_w: f32) -> f32 {
	extra := max(node.w - text_line.w - ellipsis_w, 0)
	switch node.align {
	case .Start:
	case .Center:
		return node.x + extra / 2
	case .End:
		return node.x + extra
	}
	return node.x
}

@(private)
text_draw :: proc(node: ^Node) {
	style := node.style
	font := font_of(style.weight)
	if !render.font_drawable(font) {
		busy = true
		return
	}

	selection_start := -1
	selection_end := -1
	if selection.id == node.id && selection.id != 0 {
		selection_start, selection_end = selection_range()
	}
	ellipsis_w := measure(ELLIPSIS, {weight = style.weight, size = style.size})
	space_w := measure(" ", {weight = style.weight, size = style.size})

	for line_index in 0 ..< node.line_count {
		text_line := tick.lines[node.first_line + line_index]
		top := node.y + f32(line_index) * style.line
		below_clip := top > paint_clip.y + paint_clip.h
		above_clip := top + style.line < paint_clip.y
		if below_clip || above_clip {
			continue
		}

		line_ellipsis_w: f32
		if text_line.ellipsis {
			line_ellipsis_w = ellipsis_w
		}
		x := line_x_with(node, text_line, line_ellipsis_w)
		shaped, glyphs := para_glyphs(font, node.text, text_line.para_start, text_line.para_end)
		if shaped.pending {
			busy = true
		}

		has_selection := selection_start < selection_end
		selection_on_line := selection_end > int(text_line.byte_start) && selection_start <= int(text_line.byte_end)
		if has_selection && selection_on_line {
			start_x, end_x, pen: f32
			for glyph in glyphs[text_line.glyph_start:text_line.glyph_end] {
				glyph_byte := int(text_line.para_start) + int(glyph.cluster)
				advance := glyph.advance * style.size
				if glyph_byte < selection_start {
					start_x = pen + advance
				}
				if glyph_byte < selection_end {
					end_x = pen + advance
				}
				pen += advance
			}

			if selection_start <= int(text_line.byte_start) {
				start_x = 0
			}
			if selection_end > int(text_line.byte_end) && line_index < node.line_count - 1 {
				end_x = pen + space_w
			}
			if end_x > start_x {
				paint_rect({x + start_x, top, end_x - start_x, style.line}, theme.ACCENT_SOFT)
			}
		}

		baseline := top + style.line / 2 + style.size * BASELINE_OFFSET
		glyph_start := int(text_line.glyph_start)
		glyph_end := int(text_line.glyph_end)
		drawn_w := paint_glyphs(font, shaped, glyph_start, glyph_end, x, baseline, style.size, style.color)
		if text_line.ellipsis {
			ellipsis_style := Text {
				weight = style.weight,
				size   = style.size,
				color  = style.color,
			}
			paint_text(x + drawn_w, top + style.line / 2, ELLIPSIS, ellipsis_style)
		}
	}
}

text_hit :: proc(info: Text_Info, content: string, mouse: [2]f32) -> int {
	if len(info.lines) == 0 {
		return 0
	}

	style := info.style
	row := int((mouse.y - info.rect.y) / style.line)
	if row < 0 {
		return 0
	}
	if row >= len(info.lines) {
		return len(content)
	}

	text_line := info.lines[row]
	font := font_of(style.weight)
	_, glyphs := para_glyphs(font, content, text_line.para_start, text_line.para_end)
	x := mouse.x - info.xs[row]
	if x <= 0 {
		return int(text_line.byte_start)
	}

	pen: f32
	for glyph in glyphs[text_line.glyph_start:text_line.glyph_end] {
		advance := glyph.advance * style.size
		if .Grapheme_Start in glyph.flags && x < pen + advance / 2 {
			return int(text_line.para_start) + int(glyph.cluster)
		}
		pen += advance
	}

	return int(text_line.byte_end)
}

Text_Info :: struct {
	rect:  Rect,
	hash:  u64,
	style: Style,
	lines: []Line,
	xs:    []f32,
}

Selection :: struct {
	id:     u64,
	text:   [dynamic]u8,
	anchor: int,
	caret:  int,
	drag:   bool,
	live:   bool,
}

selection: Selection

selection_range :: proc() -> (selection_start, selection_end: int) {
	text_len := len(selection.text)
	selection.caret = clamp(selection.caret, 0, text_len)
	selection.anchor = clamp(selection.anchor, 0, text_len)
	return min(selection.caret, selection.anchor), max(selection.caret, selection.anchor)
}

text :: proc(content: string, text_style := Text{}, loc := #caller_location) {
	text_node(content, text_style, true, loc)
}

label :: proc(content: string, text_style := Text{}, loc := #caller_location) {
	text_style := text_style
	text_style.static = true
	text_style.nowrap = true
	text_node(content, text_style, false, loc)
}

@(private)
text_node :: proc(content: string, text_style: Text, wrap: bool, loc: runtime.Source_Code_Location) {
	content := strings.clone(content, platform.tick_alloc())
	text_box := Element {
		width = text_style.width,
		key   = text_style.key,
	}
	node_idx := add_node(&text_box, loc, .Text)

	node := &tick.nodes[node_idx]
	node.text = content
	node.style = resolve(text_style)
	node.wrap = wrap && !text_style.nowrap
	node.ellipsis = true
	node.max_lines = text_style.lines
	node.align = text_style.align
	text_fit(node)

	if !text_style.static && !inside_clickable() {
		node.flags += {.Selectable, .Capture}
		role := "text"
		if text_style.role != "" {
			role = text_style.role
		}
		node.el.role = role
		node.el.label = content
		text_select(node)
	} else if text_style.role != "" {
		node.el.role = text_style.role
		node.el.label = content
	}

	close_leaf(node_idx)
}

@(private)
text_info :: proc(node: ^Node) {
	allocator := platform.swap_alloc(&tick.text_mem)
	lines := make([]Line, node.line_count, allocator)
	line_xs := make([]f32, node.line_count, allocator)
	for i in 0 ..< int(node.line_count) {
		lines[i] = tick.lines[int(node.first_line) + i]
		line_xs[i] = line_x(node, lines[i])
	}

	text_hash := hash.fnv64a(transmute([]u8)node.text)
	info := Text_Info {
		rect  = {node.x, node.y, node.w, node.h},
		hash  = text_hash,
		style = node.style,
		lines = lines,
		xs    = line_xs,
	}
	tick.text_current[node.id] = info
}

@(private)
text_select :: proc(node: ^Node) {
	node_id := node.id
	text_hash := hash.fnv64a(transmute([]u8)node.text)
	prev_info, has_prev := tick.text_prev[node_id]
	layout_known := has_prev && prev_info.hash == text_hash
	if selection.id == node_id && string(selection.text[:]) != node.text {
		selection.id = 0
	}

	if layout_known && platform.state.pressed && hot_text == node_id {
		clicked_at := text_hit(prev_info, node.text, platform.state.mouse)
		if selection.id != node_id {
			selection.id = node_id
			clear(&selection.text)
			append(&selection.text, node.text)
			selection.anchor = clicked_at
			selection.caret = clicked_at
		}

		switch {
		case platform.state.clicks >= 3:
			selection.anchor = 0
			selection.caret = len(node.text)
		case platform.state.clicks == 2:
			selection.anchor = word_left(node.text, clicked_at)
			selection.caret = word_right(node.text, clicked_at)
		case:
			if .Shift not_in platform.state.mods {
				selection.anchor = clicked_at
			}
			selection.caret = clicked_at
			selection.drag = true
		}
	} else if selection.id == node_id && (platform.state.pressed || platform.state.right_pressed) {
		selection.id = 0
	}

	if selection.id == node_id {
		selection.live = true
		if selection.drag {
			if platform.state.down {
				if layout_known {
					selection.caret = text_hit(prev_info, node.text, platform.state.mouse)
				}
				want_cursor = .Text
			} else {
				selection.drag = false
			}
		}
	}
}

selection_keys :: proc() -> bool {
	if selection.id == 0 || focus != 0 {
		return false
	}

	copied := false
	for &event in platform.state.events {
		if event.used || event.kind != .Key {
			continue
		}

		selection_start, selection_end := selection_range()
		switch {
		case event.key == sdl.K_C && event.mods == {.Cmd} && selection_start < selection_end:
			clipboard_set(string(selection.text[selection_start:selection_end]))
			copied = true
		case event.key == sdl.K_A && event.mods == {.Cmd}:
			selection.anchor = 0
			selection.caret = len(selection.text)
		case event.key == sdl.K_ESCAPE && event.mods == {}:
			selection.id = 0
		case:
			continue
		}
		event.used = true
	}

	return copied
}

is_word :: proc(b: u8) -> bool {
	return b >= 0x80 || (b >= '0' && b <= '9') || (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') || b == '_'
}

word_left :: proc(content: string, index: int) -> int {
	index := clamp(index, 0, len(content))
	for index > 0 && !is_word(content[index - 1]) {
		index -= 1
	}
	for index > 0 && is_word(content[index - 1]) {
		index -= 1
	}
	return index
}

word_right :: proc(content: string, index: int) -> int {
	index := clamp(index, 0, len(content))
	for index < len(content) && !is_word(content[index]) {
		index += 1
	}
	for index < len(content) && is_word(content[index]) {
		index += 1
	}
	return index
}

prev_rune :: proc(bytes: []u8, index: int) -> int {
	if index <= 0 {
		return 0
	}

	_, rune_size := utf8.decode_last_rune(bytes[:index])
	return index - max(rune_size, 1)
}

next_rune :: proc(bytes: []u8, index: int) -> int {
	if index >= len(bytes) {
		return len(bytes)
	}

	_, rune_size := utf8.decode_rune(bytes[index:])
	return index + max(rune_size, 1)
}

fit_text :: proc(content: string, max_w: f32, text_style := Text{}) -> string {
	if measure(content, text_style) <= max_w {
		return content
	}

	ellipsis_w := measure(ELLIPSIS, text_style)
	kept := len(content)
	for kept > 0 {
		_, rune_size := utf8.decode_last_rune_in_string(content[:kept])
		kept -= rune_size
		if measure(content[:kept], text_style) + ellipsis_w <= max_w {
			break
		}
	}

	trimmed := strings.trim_right_space(content[:kept])
	return strings.concatenate({trimmed, ELLIPSIS}, tick_alloc())
}
