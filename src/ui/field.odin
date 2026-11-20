package ui

import r "../render"
import "../theme"
import "core:math"
import "core:strings"
import "core:unicode/utf8"
import sdl "vendor:sdl3"

Field_Style :: enum u8 {
	Ghost,
	Boxed,
	Bare,
}

Field :: struct {
	name:         string,
	style:        Field_Style,
	prefix:       string,
	swatch:       Maybe(Color),
	fill:         Color,
	placeholder:  string,
	label:        string,
	weight:       Weight,
	variant:      Variant,
	pad:          f32,
	align_right:  bool,
	keep_on_blur: bool,
	width:        Size,
	height:       Size,
}

field_buf: [dynamic]u8

@(private)
fs: struct {
	caret, anchor: int,
	scroll:        f32,
	origin:        f32,
	drag:          bool,
	since:         u64,
}

field_text :: proc() -> string {
	return string(field_buf[:])
}

focus_field :: proc(name: string, value: string) {
	focus_id(id(name), value)
}

focus_id :: proc(fid: u64, value: string) {
	focus = fid
	clear(&field_buf)
	append(&field_buf, value)
	fs.anchor, fs.caret = 0, len(field_buf)
	fs.scroll, fs.drag = 0, false
	fs.since = frame_no
	caret_t = t
}

blur :: proc() {
	focus = 0
}

focused :: proc(name: string) -> bool {
	return focus != 0 && focus == id(name)
}

@(private)
Field_Paint :: struct {
	shown:       string,
	placeholder: string,
	style:       Text,
	align_right: bool,
	focused:     bool,
	pad:         f32,
}

field :: proc(value: string, f: Field = {}, loc := #caller_location) -> (string, bool) {
	pad := f.pad > 0 ? f.pad : 8
	tx := Text {
		variant = f.variant,
		weight  = f.weight,
	}
	width := f.width
	if width == {} do width = grow()
	height := f.height
	if height == {} do height = fixed(32)
	lead := f.align_right ? 0 : pad
	if f.prefix != "" do lead = 8
	if _, ok := f.swatch.?; ok do lead = 6

	fid := enter(
		{
			name = f.name,
			width = width,
			height = height,
			dir = .Row,
			align = .Center,
			padding = {left = lead, right = pad},
			gap = f.prefix != "" ? 8 : 6,
			radius = theme.RADIUS_MD,
			role = "field",
			label = f.label != "" ? f.label : f.placeholder != "" ? f.placeholder : value,
			cursor = .Text,
		},
		loc,
	)
	defer leave()

	is_focused := focus == fid
	if pressed() {
		if !is_focused {
			focus_id(fid, value)
			is_focused = true
		} else {
			at := field_hit(field_text(), plat.mouse.x - fs.origin, tx)
			switch {
			case plat.clicks >= 3:
				fs.anchor, fs.caret = 0, len(field_buf)
			case plat.clicks == 2:
				fs.anchor, fs.caret = word_left(field_text(), at), word_right(field_text(), at)
			case:
				if .Shift not_in plat.mods do fs.anchor = at
				fs.caret = at
				fs.drag = true
			}
			caret_t = t
		}
	}
	hot_now := is_hot()

	committed := false
	if is_focused {
		if fs.drag {
			if plat.down {
				fs.caret = field_hit(field_text(), plat.mouse.x - fs.origin, tx)
				caret_t = t
				want_cursor = .Text
			} else {
				fs.drag = false
			}
		}
		committed = field_keys(&is_focused)
		if is_focused && !committed && fs.since != frame_no && (plat.pressed || plat.rpressed) && !in_chain(fid) {
			if f.keep_on_blur {
				focus = 0
				is_focused = false
			} else {
				committed = true
			}
		}
	}

	switch f.style {
	case .Ghost:
		fill(is_focused ? theme.CANVAS : hot_now ? theme.SURFACE_RAISED : {})
		line(is_focused ? theme.ACCENT : hot_now ? theme.LINE : {})
	case .Boxed:
		fill(theme.CANVAS)
		line(is_focused ? theme.ACCENT : theme.LINE)
	case .Bare:
	}
	if f.fill.a > 0 do fill(f.fill)
	if f.prefix != "" {
		if open({width = fixed(12), justify = .Center, align = .Center}) {
			label(f.prefix, {variant = .Label, tone = .Muted})
		}
	}
	if c, ok := f.swatch.?; ok do paint({width = fixed(20), height = fixed(20)}, c, swatch_paint)

	shown := is_focused ? field_text() : value
	paint(
		{width = grow(), height = grow()},
		Field_Paint{shown, f.placeholder, tx, f.align_right, is_focused, pad},
		field_paint,
	)

	if committed {
		focus = 0
		return strings.clone(field_text(), frame_alloc()), true
	}
	return "", false
}

@(private)
field_keys :: proc(is_focused: ^bool) -> (committed: bool) {
	for &e in plat.events {
		if e.used do continue
		if e.kind == .Text {
			field_replace(e.text)
			e.used = true
			continue
		}

		k, m := e.key, e.mods
		shift := .Shift in m
		mv := m - {.Shift}
		used := true
		s := field_text()
		switch {
		case k == sdl.K_LEFT && (mv == {} || mv == {.Alt} || mv == {.Cmd}):
			lo, hi := field_sel()
			to :=
				mv == {.Cmd} ? 0 : mv == {.Alt} ? word_left(s, fs.caret) : (!shift && lo != hi ? lo : prev_rune(field_buf[:], fs.caret))
			field_move(to, shift)
		case k == sdl.K_RIGHT && (mv == {} || mv == {.Alt} || mv == {.Cmd}):
			lo, hi := field_sel()
			to :=
				mv == {.Cmd} ? len(field_buf) : mv == {.Alt} ? word_right(s, fs.caret) : (!shift && lo != hi ? hi : next_rune(field_buf[:], fs.caret))
			field_move(to, shift)
		case k == sdl.K_HOME:
			field_move(0, shift)
		case k == sdl.K_END:
			field_move(len(field_buf), shift)
		case k == sdl.K_BACKSPACE || k == sdl.K_DELETE:
			lo, hi := field_sel()
			if lo == hi {
				c := fs.caret
				switch {
				case k == sdl.K_BACKSPACE && mv == {.Cmd}:
					fs.anchor = 0
				case k == sdl.K_BACKSPACE && mv == {.Alt}:
					fs.anchor = word_left(s, c)
				case k == sdl.K_BACKSPACE:
					fs.anchor = prev_rune(field_buf[:], c)
				case mv == {.Alt}:
					fs.anchor = word_right(s, c)
				case:
					fs.anchor = next_rune(field_buf[:], c)
				}
			}
			field_replace("")
		case k == sdl.K_A && m == {.Cmd}:
			fs.anchor, fs.caret = 0, len(field_buf)
			caret_t = t
		case (k == sdl.K_C || k == sdl.K_X) && m == {.Cmd}:
			lo, hi := field_sel()
			if lo < hi {
				clipboard_set(string(field_buf[lo:hi]))
				if k == sdl.K_X do field_replace("")
			}
		case k == sdl.K_V && m == {.Cmd}:
			field_replace(clipboard_get(frame_alloc()))
		case k == sdl.K_RETURN || k == sdl.K_TAB:
			committed = true
		case k == sdl.K_ESCAPE:
			focus = 0
			is_focused^ = false
		case:
			used = m == {} || m == {.Shift}
		}
		e.used = used
	}
	return
}

@(private)
field_paint :: proc(a: Rect, p: ^Field_Paint) {
	st := resolve(p.style)
	saved := paint_clip
	paint_clip = intersect(saved, {a.x - 1, a.y, a.w + p.pad, a.h})
	defer paint_clip = saved

	tw := measure(p.shown, p.style)
	x := p.align_right ? a.x + a.w - tw : a.x
	cy := a.y + a.h / 2

	if p.focused {
		cx := measure(p.shown[:clamp(fs.caret, 0, len(p.shown))], p.style)
		if tw <= a.w || p.align_right {
			fs.scroll = 0
		} else {
			fs.scroll = clamp(fs.scroll, cx - a.w + 2, cx)
			fs.scroll = clamp(fs.scroll, 0, tw - a.w + 2)
		}
		x -= fs.scroll
		fs.origin = x

		lo, hi := field_sel()
		if lo < hi {
			sx := measure(p.shown[:lo], p.style)
			ex := measure(p.shown[:hi], p.style)
			paint_rect({x + sx - 1, cy - st.size * 0.7, ex - sx + 2, st.size * 1.4}, theme.ACCENT_SOFT, 2)
		}
		if lo == hi && math.mod(t - caret_t, 1.0) < 0.6 {
			paint_rect({x + cx, cy - st.size * 0.6, 1, st.size * 1.2}, theme.INK)
		}
		wake_in(0.3)
	}

	if p.shown == "" && p.placeholder != "" {
		ph := p.style
		ph.tone = .Muted
		ph.weight = .Regular
		paint_text(x, cy, p.placeholder, ph)
	}
	paint_text(x, cy, p.shown, p.style)
}

@(private)
field_sel :: proc() -> (lo, hi: int) {
	fs.caret = clamp(fs.caret, 0, len(field_buf))
	fs.anchor = clamp(fs.anchor, 0, len(field_buf))
	return min(fs.caret, fs.anchor), max(fs.caret, fs.anchor)
}

@(private)
field_move :: proc(to: int, extend: bool) {
	fs.caret = clamp(to, 0, len(field_buf))
	if !extend do fs.anchor = fs.caret
	caret_t = t
}

@(private)
field_replace :: proc(s: string) {
	lo, hi := field_sel()
	remove_range(&field_buf, lo, hi)
	inject_at(&field_buf, lo, ..transmute([]u8)s)
	fs.caret = lo + len(s)
	fs.anchor = fs.caret
	caret_t = t
}

field_hit :: proc(s: string, x: f32, tx: Text) -> int {
	if x <= 0 do return 0
	prev_w: f32
	i := 0
	for i < len(s) {
		_, n := utf8.decode_rune_in_string(s[i:])
		next := i + max(n, 1)
		w := measure(s[:next], tx)
		if x < (prev_w + w) / 2 do return i
		prev_w = w
		i = next
	}
	return len(s)
}

swatch_paint :: proc(a: Rect, c: ^Color) {
	checker(a)
	paint_rect(a, c^, theme.RADIUS_SM)
	paint_stroke(a, theme.LINE, theme.RADIUS_SM)
}

checker :: proc(a: Rect, cell: f32 = 5) {
	paint_rect(a, theme.CANVAS, theme.RADIUS_SM)
	nx, ny := int(a.w / cell + 0.5), int(a.h / cell + 0.5)
	d := dpr()
	c := intersect(a, paint_clip)
	clip := [4]f32{c.x * d, c.y * d, c.w * d, c.h * d}
	for i in 0 ..< nx do for j in 0 ..< ny do if (i + j) % 2 == 0 {
		cr := Rect{a.x + f32(i) * cell, a.y + f32(j) * cell, cell, cell}
		r.batch_push(&r.st.batch, r.Instance{rect = {cr.x * d, cr.y * d, cr.w * d, cr.h * d}, clip = clip, clip_radii = theme.RADIUS_SM * d, color0 = theme.CHECKER, params = {1, 0, 0, 1}, meta = {u8(r.Instance_Kind.Rect), u8(r.Instance_Fill.Solid), 0, 0}})
	}
}
