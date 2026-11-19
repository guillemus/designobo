package designobo

import "base:runtime"
import "core:hash"
import "core:math"
import "core:strings"
import "core:unicode/utf8"
import r "render"
import "theme"
import sdl "vendor:sdl3"

// Immediate-mode UI drawn through the renderer's batch, so the chrome shares its text and its
// GPU pass with the canvas. Everything here is in points; the batch takes device pixels.

Rect :: struct {
	x, y, w, h: f32,
}

Color :: r.Color

contains :: proc(a: Rect, p: [2]f32) -> bool {
	return p.x >= a.x && p.x < a.x + a.w && p.y >= a.y && p.y < a.y + a.h
}

inset :: proc(a: Rect, d: f32) -> Rect {
	return {a.x + d, a.y + d, a.w - 2 * d, a.h - 2 * d}
}

rgb :: proc(hex: u32, a: u8 = 255) -> Color {
	return {u8(hex >> 16), u8(hex >> 8), u8(hex), a}
}

shade :: proc(c: Color, a: u8) -> Color {
	return {c.r, c.g, c.b, a}
}

BG :: theme.SURFACE
PANEL :: theme.CANVAS
BACKDROP :: theme.BACKDROP
RAISED :: theme.SURFACE_RAISED
SURFACE_PRESSED :: theme.SURFACE_PRESSED
HUD :: theme.HUD
CHECKER :: theme.CHECKER
LINE :: theme.LINE
LINE_STRONG :: theme.LINE_STRONG
TEXT :: theme.INK
TEXT2 :: theme.INK_SECONDARY
MUTED :: theme.MUTED
FAINT :: theme.FAINT
HOVER :: theme.SURFACE_RAISED
FILL :: theme.FILL
FILL_STRONG :: theme.FILL_STRONG
ACCENT :: theme.ACCENT
ACCENT_HOVER :: theme.ACCENT_HOVER
ACCENT_SOFT :: theme.ACCENT_SOFT
COMPONENT :: theme.COMPONENT
AGENT :: theme.AGENT_CLAUDE
DANGER :: theme.DANGER
DANGER_FILL :: theme.DANGER_FILL
DANGER_FILL_HOVER :: theme.DANGER_FILL_HOVER
SUCCESS :: theme.SUCCESS
WARNING :: theme.WARNING
PRESENCE_RED :: theme.PRESENCE_RED
WHITE :: theme.WHITE
BLACK :: theme.BLACK

TITLE :: theme.TEXT_HEADING
BODY :: theme.TEXT_UI
SMALL :: theme.TEXT_LABEL

Weight :: enum {
	Regular  = theme.WEIGHT_REGULAR,
	Medium   = theme.WEIGHT_MEDIUM,
	Semibold = theme.WEIGHT_SEMIBOLD,
	Heading  = theme.WEIGHT_HEADING,
}

UI :: struct {
	hot, active:  u64,
	hot_next:     u64,
	focus:        u64, // the text field typed into
	field:        [dynamic]u8, // its text while focused
	field_caret:  int,
	field_anchor: int,
	field_scroll: f32,
	field_drag:   bool,
	menu_fresh:   bool,
	caret_t:      f64,
	field_done:   bool, // Enter or a click away committed it this frame
	sel:          u64,
	sel_text:     [dynamic]u8,
	sel_anchor:   int,
	sel_caret:    int,
	sel_drag:     bool,
	sel_live:     bool,
	clip:         [dynamic]Rect,
	busy:         bool, // something animates: draw again soon
	wake_at:      f64,
	t:            f64,
	dt:           f64, // since the frame before
	block:        [dynamic]Rect, // drawn on top this frame: what's under takes no hover
	block_last:   [dynamic]Rect,
	press_at:     [2]f32,
	menu:         u64, // the open menu
	menu_at:      [2]f32,
	tip:          string, // the hovered control's tooltip, drawn last
	tip_at:       Rect,
	tip_id:       u64,
	tip_since:    f64,
	tip_above:    bool,
	drags:        int,
	no_drags:     int,
	press_taken:  bool, // the canvas took this frame's press: chrome drawn after it doesn't
	// What can be clicked, named, so a script can aim at it the way a person reads the screen.
	targets:      [dynamic]Target,
	targets_last: [dynamic]Target,
	labels:       Swap,
}

Target :: struct {
	id:    u64,
	a:     Rect,
	role:  string,
	label: string,
	layer: int, // blocks pushed before it: later ones cover it
}

ui: UI

ui_begin :: proc() {
	if ui.block.allocator.procedure == nil {
		heap := runtime.heap_allocator()
		ui.block.allocator, ui.block_last.allocator = heap, heap
		ui.targets.allocator, ui.targets_last.allocator = heap, heap
		ui.clip.allocator, ui.field.allocator, ui.sel_text.allocator = heap, heap, heap
	}
	t := now()
	ui.dt = clamp(t - ui.t, 0, 0.1)
	ui.t = t

	ui.hot = ui.hot_next
	ui.hot_next = 0
	ui.busy = false
	ui.field_done = false
	ui.press_taken = false
	ui.sel_live = false

	ui.block_last, ui.block = ui.block, ui.block_last
	clear(&ui.block)
	ui.targets_last, ui.targets = ui.targets, ui.targets_last
	clear(&ui.targets)
	swap(&ui.labels)
	clear(&ui.clip)

	if plat.pressed do ui.press_at = plat.mouse
	plat.drag, plat.no_drag = {}, {}
	ui.drags, ui.no_drags = 0, 0
}

// Marks an empty title bar area: dragging it moves the window.
drag_area :: proc(a: Rect) {
	if ui.drags < len(plat.drag) {
		plat.drag[ui.drags] = a
		ui.drags += 1
	}
}

// A control lying in a drag area: it takes clicks.
no_drag :: proc(a: Rect) {
	if ui.no_drags < len(plat.no_drag) {
		plat.no_drag[ui.no_drags] = a
		ui.no_drags += 1
	}
}

// The mouse is on a control drawn last frame, such as a button floating over the canvas.
on_control :: proc() -> bool {
	for t in ui.targets_last do if contains(t.a, plat.mouse) do return true
	return false
}

ui_end :: proc() {
	draw_tip()
	if ui.hot_next != 0 && plat.cursor_want == .Default do set_cursor(.Pointer)
	if plat.released do ui.active = 0
	if !ui.sel_live do ui.sel = 0
	if plat.pressed && ui.hot_next == 0 && ui.focus != 0 {
		ui.field_done = true
	}
}

id_of :: proc(s: string, n: int = 0) -> u64 {
	h := hash.fnv64a(transmute([]u8)s)
	return h ~ (u64(n) * 0x9E3779B97F4A7C15) | 1
}

// Marks r as covering what is drawn before it: hover goes to whatever is on top.
block :: proc(a: Rect) {
	append(&ui.block, a)
}

// The mouse is over a and nothing drawn after it last frame covers it: blocks pushed so far this
// frame are beneath a, those from last frame past that count are above.
over :: proc(a: Rect) -> bool {
	if !contains(a, plat.mouse) do return false
	if len(ui.clip) > 0 && !contains(ui.clip[len(ui.clip) - 1], plat.mouse) do return false
	for b, i in ui.block_last {
		if i >= len(ui.block) && contains(b, plat.mouse) do return false
	}

	return true
}

// Notes a clickable area, named for scripts (script.odin's snapshot and @targets) when it has a role.
target :: proc(id: u64, a: Rect, role, label: string) {
	c := a

	if len(ui.clip) > 0 {
		p := ui.clip[len(ui.clip) - 1]
		x0, y0 := max(a.x, p.x), max(a.y, p.y)
		x1, y1 := min(a.x + a.w, p.x + p.w), min(a.y + a.h, p.y + p.h)
		c = {x0, y0, x1 - x0, y1 - y0}
	}

	if c.w < 1 || c.h < 1 do return
	append(&ui.targets, Target{id, c, role, strings.clone(label, swap_alloc(&ui.labels)), len(ui.block)})
}

// A button-like area: hot under the mouse, active while held, true on release over it.
clicked :: proc(id: u64, a: Rect, role := "", label := "") -> bool {
	target(id, a, role, label)
	if over(a) {
		ui.hot_next = id
		if plat.pressed && !ui.press_taken do ui.active = id
	}

	return plat.released && ui.active == id && contains(a, plat.mouse)
}

pressed :: proc(id: u64, a: Rect, role := "", label := "") -> bool {
	target(id, a, role, label)
	if over(a) {
		ui.hot_next = id
		if plat.pressed && !ui.press_taken {
			ui.active = id
			return true
		}
	}
	return false
}

is_hot :: proc(id: u64) -> bool {
	return ui.hot == id
}

// The next unhandled key press matching key and exactly mods.
key :: proc(k: sdl.Keycode, mods: Mods = {}) -> bool {
	for &e in plat.events {
		if e.kind == .Key && !e.used && e.key == k && e.mods == mods {
			e.used = true
			return true
		}
	}
	return false
}

wake_in :: proc(s: f64) {
	at := ui.t + s
	if ui.wake_at == 0 || at < ui.wake_at do ui.wake_at = at
}

// --- Drawing, in points.

dpr :: #force_inline proc() -> f32 {
	return r.st.dpr
}

clip_dev :: proc() -> [4]f32 {
	if len(ui.clip) == 0 do return r.NO_CLIP
	c := ui.clip[len(ui.clip) - 1]
	d := dpr()
	return {c.x * d, c.y * d, c.w * d, c.h * d}
}

push_clip :: proc(a: Rect) {
	c := a
	if len(ui.clip) > 0 {
		p := ui.clip[len(ui.clip) - 1]
		x0, y0 := max(a.x, p.x), max(a.y, p.y)
		x1, y1 := min(a.x + a.w, p.x + p.w), min(a.y + a.h, p.y + p.h)
		c = {x0, y0, max(x1 - x0, 0), max(y1 - y0, 0)}
	}

	append(&ui.clip, c)
}

pop_clip :: proc() {
	pop(&ui.clip)
}

rrect :: proc(a: Rect, radius: f32, color: Color) {
	d := dpr()
	r.batch_push(
		&r.st.batch,
		r.Instance {
			rect = {a.x * d, a.y * d, a.w * d, a.h * d},
			radii = radius * d,
			clip = clip_dev(),
			color0 = color,
			params = {1, 0, 0, 1},
			meta = {u8(r.Instance_Kind.Rect), u8(r.Instance_Fill.Solid), 0, 0},
		},
	)
}

rect :: proc(a: Rect, color: Color) {
	rrect(a, 0, color)
}

stroke :: proc(a: Rect, radius, width: f32, color: Color) {
	d := dpr()
	r.batch_push(
		&r.st.batch,
		r.Instance {
			rect = {a.x * d, a.y * d, a.w * d, a.h * d},
			radii = radius * d,
			clip = clip_dev(),
			color1 = color,
			params = {1, width * d, 0, 1},
			meta = {u8(r.Instance_Kind.Rect), u8(r.Instance_Fill.None), 0, u8(r.Stroke_Align.Inside)},
		},
	)
}

shadow :: proc(a: Rect, radius: f32, offset: [2]f32, blur: f32, color: Color) {
	d := dpr()
	sigma := blur * 0.5 * d
	box := [4]f32{a.x * d, a.y * d, a.w * d, a.h * d}
	r.batch_push(
		&r.st.batch,
		r.Instance {
			rect = {box.x + offset.x * d, box.y + offset.y * d, box.z, box.w},
			radii = radius * d,
			clip = clip_dev(),
			uv = box,
			color0 = color,
			params = {3 * sigma + 1, 0, sigma, 1},
			meta = {u8(r.Instance_Kind.Shadow), 0, 0, 0},
		},
	)
}

hline :: proc(x0, x1, y: f32, color: Color) {
	rect({x0, y, x1 - x0, 1 / dpr()}, color)
}

vline :: proc(x, y0, y1: f32, color: Color) {
	rect({x, y0, 1 / dpr(), y1 - y0}, color)
}

font :: proc(w: Weight) -> int {
	return r.font_intern(theme.FONT, i32(w), false)
}

measure :: proc(s: string, size: f32, w: Weight = .Regular) -> f32 {
	if s == "" do return 0
	f := font(w)
	width: f32
	for g in r.shaped_glyphs(r.shape_plain(f, s)) do width += g.adv * size
	return width
}

// Draws s with its baseline at y; returns the width.
text :: proc(x, y: f32, s: string, size: f32, color: Color, w: Weight = .Regular) -> f32 {
	if s == "" do return 0
	f := font(w)
	if !r.font_drawable(f) {
		ui.busy = true
		return measure(s, size, w)
	}

	d := dpr()
	px := size * d
	cur := r.Clip_Frame {
		clip    = clip_dev(),
		opacity = 1,
	}

	pen := math.round(x * d)
	base := math.round(y * d)

	for g in r.shaped_glyphs(r.shape_plain(f, s)) {
		if .Hidden not_in g.flags && .Space not_in g.flags {
			r.push_glyph(int(g.font), g.id, px, pen + g.ox * px, base - g.oy * px, color, &cur, 1)
		}
		pen += g.adv * px
	}

	return (pen - math.round(x * d)) / d
}

// Text centered on cy vertically.
mid_text :: proc(x, cy: f32, s: string, size: f32, color: Color, w: Weight = .Regular) -> f32 {
	return text(x, cy + size * 0.36, s, size, color, w)
}

// s cut with an ellipsis to fit in max_w.
fit :: proc(s: string, size: f32, max_w: f32, w: Weight = .Regular) -> string {
	if measure(s, size, w) <= max_w do return s

	ell := measure("…", size, w)
	n := len(s)

	for n > 0 {
		_, sz := utf8.decode_last_rune_in_string(s[:n])
		n -= sz
		if measure(s[:n], size, w) + ell <= max_w do break
	}

	return strings.concatenate({strings.trim_right_space(s[:n]), "…"}, frame_alloc())
}

// --- Icons, drawn from the web app's SVGs (icons.odin) through the renderer's svg cache.

icon :: proc(ic: Icon, a: Rect, color: Color) {
	if ic == .None do return
	id := r.svg_intern(ICON_SVG[ic], color)
	r.st.svgs[id].pinned = true

	d := dpr()
	cur := r.Clip_Frame {
		clip    = clip_dev(),
		opacity = 1,
	}
	r.draw_svg_id(id, {a.x * d, a.y * d, a.w * d, a.h * d}, &cur, 1)
}

// A 16pt icon centered in a.
icon_in :: proc(ic: Icon, a: Rect, color: Color, size: f32 = 16) {
	icon(ic, {a.x + (a.w - size) / 2, a.y + (a.h - size) / 2, size, size}, color)
}

// --- Widgets.

// Shows tip under a after the mouse rests on control id a moment.
tooltip :: proc(id: u64, a: Rect, tip: string, above := false) {
	if !is_hot(id) || tip == "" do return
	if ui.tip_id != id {
		ui.tip_id = id
		ui.tip_since = ui.t
	}

	ui.tip = tip
	ui.tip_at = a
	ui.tip_above = above
}

@(private = "file")
draw_tip :: proc() {
	if ui.tip == "" {
		ui.tip_id = 0
		return
	}

	defer ui.tip = ""
	wait := 0.45 - (ui.t - ui.tip_since)
	if wait > 0 {
		wake_in(wait + 0.01)
		return
	}

	w := measure(ui.tip, SMALL) + 16
	a := ui.tip_at
	x := clamp(a.x + a.w / 2 - w / 2, 6, plat.w - w - 6)
	y := ui.tip_above ? a.y - 32 : a.y + a.h + 6
	b := Rect{x, y, w, 26}

	shadow(b, 6, {0, 4}, 12, shade(BLACK, 90))
	rrect(b, 6, BACKDROP)
	mid_text(b.x + 8, b.y + 13, ui.tip, SMALL, TEXT)
}

Button_Kind :: enum {
	Secondary, // surface with a line
	Primary, // accent
	Inverse, // light on dark, like New project
}

// The web app's Medium button: 36pt tall, 14pt semibold, an optional icon before the label or a
// trailing chevron.
button :: proc(
	id: u64,
	a: Rect,
	label: string,
	kind := Button_Kind.Secondary,
	ic: Icon = .None,
	chevron := false,
	press := false,
) -> bool {
	hit := press ? pressed(id, a, "button", label) : clicked(id, a, "button", label)
	hot := is_hot(id)
	bg, fg: Color
	switch kind {
	case .Secondary:
		bg, fg = hot ? HOVER : BG, TEXT
	case .Primary:
		bg, fg = hot ? ACCENT_HOVER : ACCENT, WHITE
	case .Inverse:
		bg, fg = hot ? WHITE : TEXT, PANEL
	}

	rrect(a, 6, bg)
	if kind == .Secondary do stroke(a, 6, 1, LINE)

	tw := measure(label, BODY, .Semibold)
	iw: f32 = ic == .None ? 0 : 24
	cw: f32 = chevron ? 24 : 0
	x := a.x + (a.w - tw - iw - cw) / 2

	icon_in(ic, {x, a.y, 16, a.h}, fg)
	mid_text(x + iw, a.y + a.h / 2, label, BODY, fg, .Semibold)
	if chevron do icon_in(.Chevron_Down, {x + iw + tw + 8, a.y, 16, a.h}, fg)

	if hot do set_cursor(.Pointer)
	return hit
}

Icon_Style :: enum {
	Ghost, // muted until hovered or pressed
	Secondary, // surface with a line, for controls floating over the canvas
	Raised, // ghost on a raised layer (toolbars, popovers), where hover is a lighter fill
}

// A 32pt square button showing an icon; on draws it pressed.
icon_button :: proc(
	id: u64,
	a: Rect,
	ic: Icon,
	tip := "",
	on := false,
	enabled := true,
	tip_above := false,
	style := Icon_Style.Ghost,
	press := false,
) -> bool {
	name := tip
	if k := strings.index(tip, "  "); k >= 0 do name = tip[:k]

	hit := enabled && (press ? pressed(id, a, "button", name) : clicked(id, a, "button", name))
	hot := enabled && is_hot(id)
	fg := enabled ? MUTED : FAINT

	switch style {
	case .Secondary:
		rrect(a, 6, on ? SURFACE_PRESSED : hot ? HOVER : BG)
		stroke(a, 6, 1, LINE)
		fg = enabled ? TEXT : FAINT
	case .Ghost:
		if on || hot do rrect(a, 6, HOVER)
	case .Raised:
		if on || hot do rrect(a, 6, FILL_STRONG)
	}

	if on || hot do fg = TEXT
	icon_in(ic, a, fg)
	if hot do set_cursor(.Pointer)
	tooltip(id, a, tip, tip_above)

	return hit
}

// A rounded dashed outline; the shader dashes along the curve so the corners close up.
dashed :: proc(a: Rect, color: Color, radius: f32 = 8, width: f32 = 1.5) {
	d := dpr()
	r.batch_push(
		&r.st.batch,
		r.Instance {
			rect = {a.x * d, a.y * d, a.w * d, a.h * d},
			radii = radius * d,
			clip = clip_dev(),
			color1 = color,
			params = {1, width * d, 0, 1},
			meta = {u8(r.Instance_Kind.Rect), u8(r.Instance_Fill.None), 0, u8(r.Stroke_Align.Inside)},
			extra = {0, u16(r.Stroke_Style.Dashed) | r.STROKE_THIN},
		},
	)
}

// A one-line text field: click to focus (selecting everything), Enter or a click elsewhere
// commits, Escape cancels. Returns true with the text when committed.
// Its text sits pad from the left edge, so a field swapped in for a label at a.x + pad doesn't move it.
field :: proc(
	id: u64,
	a: Rect,
	value: string,
	size: f32 = BODY,
	align_right := false,
	placeholder := "",
	blur_commits := true,
	weight := Weight.Regular,
	pad: f32 = 8,
	frame := true,
	label := "",
) -> (
	string,
	bool,
) {
	focused := ui.focus == id
	x0 := align_right ? a.x : a.x + pad

	if pressed(id, a, "field", label != "" ? label : placeholder != "" ? placeholder : value) {
		if !focused {
			field_focus(id, value)
			focused = true
		} else {
			at := text_hit(string(ui.field[:]), plat.mouse.x - (x0 - ui.field_scroll), size, weight)
			if plat.clicks >= 3 {
				ui.field_anchor, ui.field_caret = 0, len(ui.field)
			} else if plat.clicks == 2 {
				ui.field_anchor, ui.field_caret =
					word_left(string(ui.field[:]), at), word_right(string(ui.field[:]), at)
			} else {
				if .Shift not_in plat.mods do ui.field_anchor = at
				ui.field_caret = at
				ui.field_drag = true
			}
			ui.caret_t = ui.t
		}
	}

	if is_hot(id) do set_cursor(.Text)
	committed := false

	if focused {
		if ui.field_drag {
			if plat.down {
				ui.field_caret = text_hit(string(ui.field[:]), plat.mouse.x - (x0 - ui.field_scroll), size, weight)
				ui.caret_t = ui.t
				set_cursor(.Text)
			} else {
				ui.field_drag = false
			}
		}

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
			switch {
			case k == sdl.K_LEFT && (mv == {} || mv == {.Alt} || mv == {.Cmd}):
				lo, hi := field_sel()
				to :=
					mv == {.Cmd} ? 0 : mv == {.Alt} ? word_left(string(ui.field[:]), ui.field_caret) : (!shift && lo != hi ? lo : field_prev(ui.field_caret))
				field_move(to, shift)

			case k == sdl.K_RIGHT && (mv == {} || mv == {.Alt} || mv == {.Cmd}):
				lo, hi := field_sel()
				to :=
					mv == {.Cmd} ? len(ui.field) : mv == {.Alt} ? word_right(string(ui.field[:]), ui.field_caret) : (!shift && lo != hi ? hi : field_next(ui.field_caret))
				field_move(to, shift)

			case k == sdl.K_HOME:
				field_move(0, shift)
			case k == sdl.K_END:
				field_move(len(ui.field), shift)

			case k == sdl.K_BACKSPACE || k == sdl.K_DELETE:
				lo, hi := field_sel()
				if lo == hi {
					c := ui.field_caret
					switch {
					case k == sdl.K_BACKSPACE && mv == {.Cmd}:
						ui.field_anchor = 0
					case k == sdl.K_BACKSPACE && mv == {.Alt}:
						ui.field_anchor = word_left(string(ui.field[:]), c)
					case k == sdl.K_BACKSPACE:
						ui.field_anchor = field_prev(c)
					case mv == {.Alt}:
						ui.field_anchor = word_right(string(ui.field[:]), c)
					case:
						ui.field_anchor = field_next(c)
					}
				}
				field_replace("")

			case k == sdl.K_A && m == {.Cmd}:
				ui.field_anchor, ui.field_caret = 0, len(ui.field)
				ui.caret_t = ui.t

			case (k == sdl.K_C || k == sdl.K_X) && m == {.Cmd}:
				lo, hi := field_sel()
				if lo < hi {
					clipboard_set(string(ui.field[lo:hi]))
					if k == sdl.K_X do field_replace("")
				}

			case k == sdl.K_V && m == {.Cmd}:
				field_replace(clipboard_get(frame_alloc()))
			case k == sdl.K_RETURN || k == sdl.K_TAB:
				committed = true
			case k == sdl.K_ESCAPE:
				ui.focus = 0
				focused = false
			case:
				used = m == {} || m == {.Shift}
			}

			e.used = used
		}

		if blur_commits && (plat.pressed || plat.rpressed) && !contains(a, plat.mouse) {
			committed = true
		} else if ui.field_done && !contains(a, plat.mouse) {
			if blur_commits do committed = true
			else do ui.focus = 0
		}
	}

	shown := focused ? string(ui.field[:]) : value

	if frame {
		rrect(a, 6, focused ? PANEL : (is_hot(id) ? HOVER : Color{0, 0, 0, 0}))
		stroke(a, 6, 1, focused ? ACCENT : (is_hot(id) ? LINE : Color{0, 0, 0, 0}))
	}

	push_clip(inset(a, 1))
	tw := measure(shown, size, weight)
	x := align_right ? a.x + a.w - pad - tw : a.x + pad

	if focused {
		avail := a.w - 2 * pad
		cx := measure(shown[:ui.field_caret], size, weight)

		if tw <= avail || align_right {
			ui.field_scroll = 0
		} else {
			ui.field_scroll = clamp(ui.field_scroll, cx - avail + 2, cx)
			ui.field_scroll = clamp(ui.field_scroll, 0, tw - avail + 2)
		}

		x -= ui.field_scroll
		lo, hi := field_sel()
		if lo < hi {
			sx := measure(shown[:lo], size, weight)
			ex := measure(shown[:hi], size, weight)
			rrect({x + sx - 1, a.y + a.h / 2 - size * 0.7, ex - sx + 2, size * 1.4}, 2, ACCENT_SOFT)
		}

		if lo == hi && math.mod(ui.t - ui.caret_t, 1.0) < 0.6 {
			rect({x + cx, a.y + a.h / 2 - size * 0.6, 1, size * 1.2}, TEXT)
		}

		wake_in(0.3)
	}

	if shown == "" && placeholder != "" do mid_text(x, a.y + a.h / 2, placeholder, size, MUTED)
	mid_text(x, a.y + a.h / 2, shown, size, TEXT, weight)
	pop_clip()

	if committed {
		ui.focus = 0
		return strings.clone(string(ui.field[:]), frame_alloc()), true
	}

	return "", false
}

field_sel :: proc() -> (lo, hi: int) {
	ui.field_caret = clamp(ui.field_caret, 0, len(ui.field))
	ui.field_anchor = clamp(ui.field_anchor, 0, len(ui.field))
	return min(ui.field_caret, ui.field_anchor), max(ui.field_caret, ui.field_anchor)
}

field_move :: proc(to: int, extend: bool) {
	ui.field_caret = clamp(to, 0, len(ui.field))
	if !extend do ui.field_anchor = ui.field_caret
	ui.caret_t = ui.t
}

field_replace :: proc(text: string) {
	lo, hi := field_sel()
	remove_range(&ui.field, lo, hi)
	inject_at(&ui.field, lo, ..transmute([]u8)text)
	ui.field_caret = lo + len(text)
	ui.field_anchor = ui.field_caret
	ui.caret_t = ui.t
}

field_prev :: proc(i: int) -> int {
	if i <= 0 do return 0
	_, n := utf8.decode_last_rune(ui.field[:i])
	return i - max(n, 1)
}

field_next :: proc(i: int) -> int {
	if i >= len(ui.field) do return len(ui.field)
	_, n := utf8.decode_rune(ui.field[i:])
	return i + max(n, 1)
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

text_hit :: proc(s: string, x: f32, size: f32, weight: Weight) -> int {
	if x <= 0 do return 0
	prev_w: f32 = 0
	i := 0

	for i < len(s) {
		_, n := utf8.decode_rune_in_string(s[i:])
		next := i + max(n, 1)
		w := measure(s[:next], size, weight)
		if x < (prev_w + w) / 2 do return i
		prev_w = w
		i = next
	}

	return len(s)
}

field_focus :: proc(id: u64, value: string) {
	ui.focus = id
	clear(&ui.field)
	append(&ui.field, value)
	ui.field_anchor, ui.field_caret = 0, len(ui.field)
	ui.field_scroll, ui.field_drag = 0, false
	ui.caret_t = ui.t
}

selectable_text :: proc(
	id: u64,
	a: Rect,
	s: string,
	lines: []string,
	line_h: f32,
	size: f32,
	color: Color,
	weight := Weight.Regular,
) {
	starts := make([]int, len(lines), frame_alloc())
	for line, i in lines do starts[i] = len(line) > 0 ? int(uintptr(raw_data(line)) - uintptr(raw_data(s))) : 0

	if ui.sel == id && string(ui.sel_text[:]) != s do ui.sel = 0

	if pressed(id, a, "text", s) {
		at := sel_hit(a, s, lines, starts, line_h, size, weight)
		if ui.sel != id {
			ui.sel = id
			clear(&ui.sel_text)
			append(&ui.sel_text, s)
			ui.sel_anchor, ui.sel_caret = at, at
		}
		switch {
		case plat.clicks >= 3:
			ui.sel_anchor, ui.sel_caret = 0, len(s)
		case plat.clicks == 2:
			ui.sel_anchor, ui.sel_caret = word_left(s, at), word_right(s, at)
		case:
			if .Shift not_in plat.mods do ui.sel_anchor = at
			ui.sel_caret = at
			ui.sel_drag = true
		}
	} else if ui.sel == id && (plat.pressed || plat.rpressed) {
		ui.sel = 0
	}

	if ui.sel == id {
		ui.sel_live = true
		if ui.sel_drag {
			if plat.down {
				ui.sel_caret = sel_hit(a, s, lines, starts, line_h, size, weight)
				set_cursor(.Text)
			} else {
				ui.sel_drag = false
			}
		}
	}
	if is_hot(id) do set_cursor(.Text)

	lo, hi := sel_range()
	if ui.sel != id do lo, hi = 0, 0
	for line, i in lines {
		y := a.y + f32(i) * line_h
		ls, le := starts[i], starts[i] + len(line)
		if lo < hi && hi > ls && lo <= le {
			sx := measure(line[:clamp(lo, ls, le) - ls], size, weight)
			ex := measure(line[:clamp(hi, ls, le) - ls], size, weight)
			if hi > le && i < len(lines) - 1 do ex += measure(" ", size, weight)
			if ex > sx do rect({a.x + sx, y, ex - sx, line_h}, ACCENT_SOFT)
		}
		mid_text(a.x, y + line_h / 2, line, size, color, weight)
	}
}

sel_hit :: proc(a: Rect, s: string, lines: []string, starts: []int, line_h, size: f32, weight: Weight) -> int {
	m := plat.mouse
	if len(lines) == 0 || m.y < a.y do return 0
	row := int((m.y - a.y) / line_h)
	if row >= len(lines) do return len(s)
	return starts[row] + text_hit(lines[row], m.x - a.x, size, weight)
}

sel_range :: proc() -> (lo, hi: int) {
	n := len(ui.sel_text)
	ui.sel_caret = clamp(ui.sel_caret, 0, n)
	ui.sel_anchor = clamp(ui.sel_anchor, 0, n)
	return min(ui.sel_caret, ui.sel_anchor), max(ui.sel_caret, ui.sel_anchor)
}

sel_keys :: proc() {
	if ui.sel == 0 || ui.focus != 0 do return
	for &e in plat.events {
		if e.used || e.kind != .Key do continue
		lo, hi := sel_range()
		switch {
		case e.key == sdl.K_C && e.mods == {.Cmd} && lo < hi:
			clipboard_set(string(ui.sel_text[lo:hi]))
			show_copied()
		case e.key == sdl.K_A && e.mods == {.Cmd}:
			ui.sel_anchor, ui.sel_caret = 0, len(ui.sel_text)
		case e.key == sdl.K_ESCAPE && e.mods == {}:
			ui.sel = 0
		case:
			continue
		}
		e.used = true
	}
}

// A vertical scroll area: returns the offset to draw its content at. A trackpad moves the content
// under the fingers; a mouse's notches, and moves made with scroll_to, glide to y.
Scroll :: struct {
	y, to, content: f32,
	grab:           f32, // where on the thumb the scrollbar was taken
	hover:          bool,
	moved:          f64, // when, to show the scrollbar a while after
}

// A mouse wheel notch arrives as 10 points; it scrolls 4 times that.
WHEEL_NOTCH :: 4

scroll_begin :: proc(s: ^Scroll, a: Rect) -> f32 {
	top := max(s.content - a.h, 0)

	// The scrollbar takes its presses before the content under it sees them.
	bid := u64(uintptr(s)) | 1
	track, thumb := scroll_bar(s, a)
	hit := Rect{track.x - 4, track.y, track.w + 7, track.h}
	s.hover = top > 0 && over(hit)

	if s.hover && plat.pressed && !ui.press_taken {
		ui.active = bid
		ui.press_taken = true
		s.grab = contains(thumb, plat.mouse) ? plat.mouse.y - thumb.y : thumb.h / 2
	}

	if ui.active == bid && plat.down && top > 0 {
		f := clamp((plat.mouse.y - s.grab - track.y) / max(track.h - thumb.h, 1), 0, 1)
		s.y, s.to = f * top, f * top
		s.moved = ui.t
	}

	if over(a) && plat.wheel.y != 0 && .Cmd not_in plat.wheel_mods {
		if plat.wheel_step {
			s.to -= plat.wheel.y * WHEEL_NOTCH
		} else {
			s.y -= plat.wheel.y
			s.to -= plat.wheel.y
		}
		plat.wheel = {}
		s.moved = ui.t
	}

	s.y = clamp(s.y, 0, top)
	s.to = clamp(s.to, 0, top)

	if s.y != s.to {
		s.y += (s.to - s.y) * f32(1 - math.exp(-34 * ui.dt))
		if abs(s.to - s.y) < 0.25 do s.y = s.to
		ui.busy = true
	}

	push_clip(a)
	d := dpr()
	return a.y - math.round(s.y * d) / d
}

scroll_end :: proc(s: ^Scroll, a: Rect, content: f32) {
	s.content = content
	pop_clip()
	if content <= a.h + 1 do return

	held := ui.active == u64(uintptr(s)) | 1
	since := ui.t - s.moved
	if !(s.hover || held || over(a) || since < 0.8) do return
	if !(s.hover || held || over(a)) do wake_in(0.8 - since + 0.01)

	_, thumb := scroll_bar(s, a)
	rrect(thumb, 3, shade(WHITE, s.hover || held ? 70 : 32))
}

@(private = "file")
scroll_bar :: proc(s: ^Scroll, a: Rect) -> (track, thumb: Rect) {
	track = {a.x + a.w - 9, a.y + 3, 6, a.h - 6}
	if s.content <= a.h do return track, {}
	th := max(track.h * a.h / s.content, 32)
	thumb = {track.x, track.y + (track.h - th) * s.y / (s.content - a.h), 6, th}
	return
}

// Glides the band from y0 to y1 (in content) into view.
scroll_to :: proc(s: ^Scroll, view_h, y0, y1: f32) {
	if y0 < s.to do s.to = y0
	else if y1 > s.to + view_h do s.to = y1 - view_h
}

Menu_Item :: struct {
	label:   string,
	icon:    Icon,
	danger:  bool,
	line:    bool, // a separator above
	checked: bool, // a radio item that is on
}

// A menu of items at a point; returns the index clicked, -1 for none. Clicking elsewhere or
// Escape closes it.
menu :: proc(id: u64, items: []Menu_Item, w: f32 = 200) -> int {
	if ui.menu != id do return -1

	h: f32 = 10
	for it in items do h += 32 + (it.line ? 9 : 0)

	a := Rect{ui.menu_at.x, ui.menu_at.y, w, h}
	a.x = min(a.x, plat.w - w - 8)
	a.y = min(a.y, plat.h - h - 8)

	shadow(a, 8, {0, 12}, 32, shade(BLACK, 77))
	rrect(a, 8, RAISED)
	stroke(a, 8, 1, LINE)
	block(a)

	chosen := -1
	y := a.y + 5
	for it, i in items {
		if it.line {
			hline(a.x + 1, a.x + a.w - 1, y + 4, LINE)
			y += 9
		}

		ir := Rect{a.x + 4, y, w - 8, 32}
		iid := id_of("menu-item", i) ~ id

		if clicked(iid, ir, "menuitem", it.label) do chosen = i
		if is_hot(iid) {
			rrect(ir, 6, FILL_STRONG)
			set_cursor(.Pointer)
		}

		c := it.danger ? DANGER : TEXT
		x := ir.x + 8
		if it.icon != .None {
			icon_in(it.icon, {x, ir.y, 16, ir.h}, it.danger ? DANGER : MUTED)
			x += 26
		}

		mid_text(x, ir.y + 16, it.label, BODY, c)
		if it.checked do icon_in(.Check, {ir.x + ir.w - 24, ir.y, 16, ir.h}, TEXT)
		y += 32
	}

	away := plat.pressed && !contains(a, plat.mouse) && !ui.menu_fresh
	ui.menu_fresh = false
	if chosen >= 0 || key(sdl.K_ESCAPE) || away {
		ui.menu = 0
		if away do plat.pressed = false
	}

	return chosen
}

open_menu :: proc(id: u64, at: [2]f32) {
	ui.menu = id
	ui.menu_at = at
	ui.menu_fresh = plat.pressed
}

toggle_menu :: proc(id: u64, at: [2]f32) {
	if ui.menu == id do ui.menu = 0
	else do open_menu(id, at)
}
