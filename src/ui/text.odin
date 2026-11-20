package ui

import "../platform"
import r "../render"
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

tone_color :: proc(t: Tone) -> Color {
	switch t {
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

resolve :: proc(t: Text) -> Style {
	ty := TYPE[t.variant]
	s := Style{ty.size, ty.line, t.weight, t.color.a > 0 ? t.color : tone_color(t.tone)}
	if t.size > 0 {
		s.line = t.size * ty.line / ty.size
		s.size = t.size
	}
	return s
}

font_of :: proc(w: Weight) -> int {
	return r.font_intern(theme.FONT, WEIGHTS[w], false)
}

measure :: proc(s: string, t := Text{}) -> f32 {
	if s == "" do return 0
	st := resolve(t)
	width: f32
	for g in r.shaped_glyphs(r.shape_plain(font_of(st.weight), s)) do width += g.adv
	return width * st.size
}

Line :: struct {
	p0, p1: i32,
	g0, g1: i32,
	b0, b1: i32,
	w:      f32,
	ell:    bool,
}

@(private)
para_glyphs :: proc(font: int, s: string, p0, p1: i32) -> (r.Shaped, []r.Shaped_Glyph) {
	sh := r.shape_plain(font, s[p0:p1])
	return sh, r.shaped_glyphs(sh)
}

@(private)
text_fit :: proc(n: ^Node) {
	st := n.style
	font := font_of(st.weight)
	pref, word: f32
	paras := 0
	p0 := 0
	for {
		p1 := strings.index_byte(n.str[p0:], '\n')
		end := p1 < 0 ? len(n.str) : p0 + p1
		paras += 1
		_, gs := para_glyphs(font, n.str, i32(p0), i32(end))
		w, run: f32
		trailing: f32
		for g, i in gs {
			if i > 0 && .Break_Before in g.flags {
				word = max(word, run)
				run = 0
			}
			adv := g.adv * st.size
			if .Space in g.flags {
				trailing += adv
			} else {
				run += trailing + adv
				w += trailing + adv
				trailing = 0
			}
		}
		word = max(word, run)
		pref = max(pref, w)
		if p1 < 0 do break
		p0 = end + 1
	}

	n.pref = pref
	n.w = pref
	if n.wrap {
		n.min_w = min(word, pref)
	} else if n.ellipsis {
		n.min_w = min(measure("…", {weight = st.weight, size = st.size}), pref)
	} else {
		n.min_w = pref
	}
	lines := n.wrap ? paras : 1
	if n.max_lines > 0 do lines = min(lines, n.max_lines)
	n.h = f32(lines) * st.line
	n.min_h = n.h
}

@(private)
text_wrap :: proc(n: ^Node) {
	st := n.style
	font := font_of(st.weight)
	n.line_lo = i32(len(frame.lines))
	maxw := n.w + 0.01
	ell_w := measure("…", {weight = st.weight, size = st.size})
	limit := n.max_lines > 0 ? n.max_lines : (n.wrap ? 1 << 30 : 1)

	p0 := 0
	done := false
	for !done {
		p1 := strings.index_byte(n.str[p0:], '\n')
		end := p1 < 0 ? len(n.str) : p0 + p1
		if !n.wrap do end = len(n.str)
		_, gs := para_glyphs(font, n.str, i32(p0), i32(end))
		count := len(gs)
		start := 0
		for start < count || (start == 0 && count == 0) {
			if count == 0 {
				append(&frame.lines, Line{i32(p0), i32(end), 0, 0, i32(p0), i32(p0), 0, false})
				break
			}
			if int(i32(len(frame.lines)) - n.line_lo) == limit - 1 || !n.wrap {
				full: f32
				for g in gs[start:] do full += g.adv * st.size
				more := p1 >= 0 && n.wrap
				cut := count
				w := full
				ell := false
				if full > maxw || (more && int(i32(len(frame.lines)) - n.line_lo) == limit - 1) {
					ell = full > maxw || more
					if ell {
						w = 0
						cut = start
						for i in start ..< count {
							adv := gs[i].adv * st.size
							if w + adv + ell_w > maxw && i > start do break
							w += adv
							cut = i + 1
						}
						for cut > start && (.Space in gs[cut - 1].flags) {
							cut -= 1
							w -= gs[cut].adv * st.size
						}
						if w + ell_w > maxw && cut == start + 1 && full > maxw {
							cut = start
							w = 0
						}
					}
				}
				append(&frame.lines, make_line(gs, p0, end, start, cut, w, ell, st.size))
				if ell || !n.wrap do done = true
				break
			}

			w, at_break: f32
			brk := -1
			i := start
			cut := count
			for i < count {
				g := gs[i]
				if i > start && .Break_Before in g.flags {
					brk = i
					at_break = w
				}
				adv := g.adv * st.size
				if .Space not_in g.flags && w + adv > maxw && i > start {
					cut = brk > start ? brk : i
					break
				}
				w += adv
				i += 1
			}
			if cut == count {
				append(&frame.lines, make_line(gs, p0, end, start, count, w, false, st.size))
				start = count
			} else {
				lw := brk > start && cut == brk ? at_break : w
				append(&frame.lines, make_line(gs, p0, end, start, cut, lw, false, st.size))
				start = cut
			}
		}
		if done || p1 < 0 do break
		p0 = end + 1
	}

	n.line_n = i32(len(frame.lines)) - n.line_lo
	n.h = f32(max(n.line_n, 1)) * st.line
	if n.e.height.kind == .Fixed do n.h = n.e.height.value
}

@(private)
make_line :: proc(gs: []r.Shaped_Glyph, p0, p1, g0, g1: int, w: f32, ell: bool, size: f32) -> Line {
	w := w
	g1 := g1
	for g1 > g0 && (.Space in gs[g1 - 1].flags) {
		g1 -= 1
		w -= gs[g1].adv * size
	}
	b0 := g0 < len(gs) ? p0 + int(gs[g0].cluster) : p1
	b1 := g1 < len(gs) ? p0 + int(gs[g1].cluster) : p1
	if g1 <= g0 do b1 = b0
	return {i32(p0), i32(p1), i32(g0), i32(g1), i32(b0), i32(b1), max(w, 0), ell}
}

line_x :: proc(n: ^Node, l: Line) -> f32 {
	return line_x_with(n, l, l.ell ? measure("…", {weight = n.style.weight, size = n.style.size}) : 0)
}

@(private)
line_x_with :: proc(n: ^Node, l: Line, ell_w: f32) -> f32 {
	extra := max(n.w - l.w - ell_w, 0)
	switch n.align {
	case .Start:
	case .Center:
		return n.x + extra / 2
	case .End:
		return n.x + extra
	}
	return n.x
}

@(private)
text_draw :: proc(n: ^Node) {
	st := n.style
	font := font_of(st.weight)
	if !r.font_drawable(font) {
		busy = true
		return
	}

	lo, hi := -1, -1
	if sel.id == n.id && sel.id != 0 do lo, hi = sel_range()
	ell_w := measure("…", {weight = st.weight, size = st.size})
	space_w := measure(" ", {weight = st.weight, size = st.size})

	for i in 0 ..< n.line_n {
		l := frame.lines[n.line_lo + i]
		top := n.y + f32(i) * st.line
		if top > paint_clip.y + paint_clip.h || top + st.line < paint_clip.y do continue
		x := line_x_with(n, l, l.ell ? ell_w : 0)
		sh, gs := para_glyphs(font, n.str, l.p0, l.p1)
		if sh.pending do busy = true

		if lo < hi && hi > int(l.b0) && lo <= int(l.b1) {
			sx, ex, pen: f32
			for g in gs[l.g0:l.g1] {
				b := int(l.p0) + int(g.cluster)
				adv := g.adv * st.size
				if b < lo do sx = pen + adv
				if b < hi do ex = pen + adv
				pen += adv
			}
			if lo <= int(l.b0) do sx = 0
			if hi > int(l.b1) && i < n.line_n - 1 do ex = pen + space_w
			if ex > sx do paint_rect({x + sx, top, ex - sx, st.line}, theme.ACCENT_SOFT)
		}

		base := top + st.line / 2 + st.size * 0.36
		w := paint_glyphs(font, sh, int(l.g0), int(l.g1), x, base, st.size, st.color)
		if l.ell do paint_text(x + w, top + st.line / 2, "…", {weight = st.weight, size = st.size, color = st.color})
	}
}

text_hit :: proc(info: Text_Info, s: string, m: [2]f32) -> int {
	if len(info.lines) == 0 do return 0
	st := info.style
	row := int((m.y - info.rect.y) / st.line)
	if row < 0 do return 0
	if row >= len(info.lines) do return len(s)
	l := info.lines[row]
	font := font_of(st.weight)
	_, gs := para_glyphs(font, s, l.p0, l.p1)
	x := m.x - info.xs[row]
	if x <= 0 do return int(l.b0)
	pen: f32
	for g in gs[l.g0:l.g1] {
		adv := g.adv * st.size
		if .Grapheme_Start in g.flags && x < pen + adv / 2 do return int(l.p0) + int(g.cluster)
		pen += adv
	}
	return int(l.b1)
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

sel: Selection

sel_range :: proc() -> (lo, hi: int) {
	n := len(sel.text)
	sel.caret = clamp(sel.caret, 0, n)
	sel.anchor = clamp(sel.anchor, 0, n)
	return min(sel.caret, sel.anchor), max(sel.caret, sel.anchor)
}

text :: proc(s: string, t := Text{}, loc := #caller_location) {
	text_node(s, t, true, loc)
}

label :: proc(s: string, t := Text{}, loc := #caller_location) {
	t := t
	t.static = true
	t.nowrap = true
	text_node(s, t, false, loc)
}

@(private)
text_node :: proc(s: string, t: Text, wrap: bool, loc: runtime.Source_Code_Location) {
	s := strings.clone(s, platform.frame_alloc())
	e := Element {
		width = t.width,
		key   = t.key,
	}
	i := add_node(&e, loc, .Text)
	n := &frame.nodes[i]
	n.str = s
	n.style = resolve(t)
	n.wrap = wrap && !t.nowrap
	n.ellipsis = true
	n.max_lines = t.lines
	n.align = t.align
	text_fit(n)

	if !t.static && !inside_clickable() {
		n.flags += {.Selectable, .Capture}
		n.e.role = t.role != "" ? t.role : "text"
		n.e.label = s
		text_select(n)
	} else if t.role != "" {
		n.e.role = t.role
		n.e.label = s
	}
	close_leaf(i)
}

@(private)
text_info :: proc(n: ^Node) {
	a := platform.swap_alloc(&frame.text_mem)
	lines := make([]Line, n.line_n, a)
	xs := make([]f32, n.line_n, a)
	for k in 0 ..< int(n.line_n) {
		lines[k] = frame.lines[int(n.line_lo) + k]
		xs[k] = line_x(n, lines[k])
	}
	frame.text_cur[n.id] = {{n.x, n.y, n.w, n.h}, hash.fnv64a(transmute([]u8)n.str), n.style, lines, xs}
}

@(private)
text_select :: proc(n: ^Node) {
	id := n.id
	h := hash.fnv64a(transmute([]u8)n.str)
	info, known := frame.text_prev[id]
	known = known && info.hash == h
	if sel.id == id && string(sel.text[:]) != n.str do sel.id = 0

	if known && plat.pressed && hot_text == id {
		at := text_hit(info, n.str, plat.mouse)
		if sel.id != id {
			sel.id = id
			clear(&sel.text)
			append(&sel.text, n.str)
			sel.anchor, sel.caret = at, at
		}
		switch {
		case plat.clicks >= 3:
			sel.anchor, sel.caret = 0, len(n.str)
		case plat.clicks == 2:
			sel.anchor, sel.caret = word_left(n.str, at), word_right(n.str, at)
		case:
			if .Shift not_in plat.mods do sel.anchor = at
			sel.caret = at
			sel.drag = true
		}
	} else if sel.id == id && (plat.pressed || plat.rpressed) {
		sel.id = 0
	}

	if sel.id == id {
		sel.live = true
		if sel.drag {
			if plat.down {
				if known do sel.caret = text_hit(info, n.str, plat.mouse)
				want_cursor = .Text
			} else {
				sel.drag = false
			}
		}
	}
}

sel_keys :: proc() -> (copied: bool) {
	if sel.id == 0 || focus != 0 do return false
	for &e in plat.events {
		if e.used || e.kind != .Key do continue
		lo, hi := sel_range()
		switch {
		case e.key == sdl.K_C && e.mods == {.Cmd} && lo < hi:
			clipboard_set(string(sel.text[lo:hi]))
			copied = true
		case e.key == sdl.K_A && e.mods == {.Cmd}:
			sel.anchor, sel.caret = 0, len(sel.text)
		case e.key == sdl.K_ESCAPE && e.mods == {}:
			sel.id = 0
		case:
			continue
		}
		e.used = true
	}
	return
}

is_word :: proc(b: u8) -> bool {
	return b >= 0x80 || (b >= '0' && b <= '9') || (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') || b == '_'
}

word_left :: proc(s: string, i: int) -> int {
	i := clamp(i, 0, len(s))
	for i > 0 && !is_word(s[i - 1]) do i -= 1
	for i > 0 && is_word(s[i - 1]) do i -= 1
	return i
}

word_right :: proc(s: string, i: int) -> int {
	i := clamp(i, 0, len(s))
	for i < len(s) && !is_word(s[i]) do i += 1
	for i < len(s) && is_word(s[i]) do i += 1
	return i
}

prev_rune :: proc(s: []u8, i: int) -> int {
	if i <= 0 do return 0
	_, n := utf8.decode_last_rune(s[:i])
	return i - max(n, 1)
}

next_rune :: proc(s: []u8, i: int) -> int {
	if i >= len(s) do return len(s)
	_, n := utf8.decode_rune(s[i:])
	return i + max(n, 1)
}

fit_text :: proc(s: string, max_w: f32, t := Text{}) -> string {
	if measure(s, t) <= max_w do return s
	ell := measure("…", t)
	n := len(s)
	for n > 0 {
		_, sz := utf8.decode_last_rune_in_string(s[:n])
		n -= sz
		if measure(s[:n], t) + ell <= max_w do break
	}
	return strings.concatenate({strings.trim_right_space(s[:n]), "…"}, frame_alloc())
}
