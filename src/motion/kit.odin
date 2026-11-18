package motion

import r "../render"
import "../theme"
import "core:math"

BG :: theme.SURFACE
PANEL :: theme.CANVAS
RAISED :: theme.SURFACE_RAISED
LINE :: theme.LINE
INK :: theme.INK
MUTED :: theme.MUTED
FAINT :: theme.FAINT
BLUE :: theme.ACCENT
SKY :: theme.CHIP_INK
CORAL :: theme.BRAND
AMBER :: theme.AGENT_YELLOW
ROSE :: theme.AGENT_PINK
GREEN :: theme.AVATAR_GREEN
RED :: theme.PRESENCE_RED
MINT :: theme.SUCCESS
AGENT :: theme.AGENT_CLAUDE
DARK :: theme.CANVAS
WHITE :: theme.WHITE
BLACK :: theme.BLACK
LOGO_BG :: theme.LOGO_BG

backdrop :: proc(w, h: f32, aura: f32 = 1) {
	rrect({0, 0, w, h}, 0, BG)
	glow(w * 0.5, h * 0.46, w * 0.7, h * 0.5, 260, fade(WHITE, 0.035 * aura))
}

dots :: proc(x0, y0, x1, y1, gap: f32, color: Color, radius: f32 = 1) {
	sx := math.floor(x0 / gap) * gap
	sy := math.floor(y0 / gap) * gap
	for y := sy; y <= y1; y += gap {
		for x := sx; x <= x1; x += gap do rrect({x - radius, y - radius, radius * 2, radius * 2}, radius, color)
	}
}

logo :: proc(cx, cy, size: f32, alpha: f32 = 1) {
	opacity := clamp01(alpha) * view.alpha
	if opacity <= 0 do return
	id := r.svg_intern(theme.LOGO_SVG, theme.LOGO_INK)
	r.st.svgs[id].pinned = true
	p, k := dev(cx - size / 2, cy - size / 2), unit()
	cur := r.Clip_Frame {
		clip    = view.clip,
		radii   = view.round,
		opacity = 1,
	}
	r.draw_svg_id(id, {p.x, p.y, size * k, size * k}, &cur, opacity)
}

MARK_ROUND :: f32(0.225)
MARK_LOGO :: f32(0.82)

mark :: proc(cx, cy, size: f32) {
	mark_tile(cx, cy, size)
	logo(cx, cy, size * MARK_LOGO)
}

mark_tile :: proc(cx, cy, size: f32) {
	radius := size * MARK_ROUND
	b := Rect{cx - size / 2, cy - size / 2, size, size}
	shadow(b, radius, {0, size * 0.1}, size * 0.36, fade(BLACK, 0.4))
	rrect(b, radius, LOGO_BG)
	stroke(b, radius, 1, fade(WHITE, 0.14))
}

TAGLINE :: "Describe a screen. Then make it yours."
BUTTON_W :: f32(160)
BUTTON_H :: f32(44)
BUTTON_R :: f32(8)

welcome_title :: proc(t, at, cx, y: f32) {
	dy, a := rise(t, at + 0.12, 16, 0.7, 0.1)
	push_alpha(a)
	text_mid(cx, y + 40 + dy, TAGLINE, 18, MUTED)
	pop_alpha()
	button(t, at + 0.24, cx, y + 78)
}

button_at: f32
button_box: Rect

button :: proc(t, at, cx, y: f32) {
	b := Rect{cx - BUTTON_W / 2, y, BUTTON_W, BUTTON_H}
	button_at = at
	button_box = b
	k := spring(t, at, 0.6, 0.25)
	if k <= 0 do return
	push_alpha(k * 1.4)
	push_camera(cx, y + BUTTON_H / 2, lerp(0.9, 1, k))
	shadow(b, BUTTON_R, {0, 8}, 24, fade(BLACK, 0.3))
	rrect(b, BUTTON_R, INK)
	text_mid(cx, b.y + 28, "Get started", 15, PANEL, weight = .Semibold)
	pop_camera()
	pop_alpha()
}

cursor :: proc(x, y: f32, label: string, color: Color, alpha: f32 = 1) {
	if alpha <= 0 do return
	push_alpha(alpha)
	glow(x, y + 2, 16, 16, 10, fade(BLACK, 0.4))
	circle(x, y, 8, WHITE)
	circle(x, y, 6, color)
	if label != "" {
		w := measure(label, 12, weight = .Semibold) + 18
		b := Rect{x + 9, y + 9, w, 23}
		shadow(b, 11.5, {0, 3}, 8, fade(BLACK, 0.3))
		rrect(b, 11.5, color)
		text(b.x + 9, b.y + 16, label, 12, WHITE, weight = .Semibold)
	}
	pop_alpha()
}

bar :: proc(x, y, w, h: f32, color: Color) {
	rrect({x, y, w, h}, h / 2, color)
}
