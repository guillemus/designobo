package motion

import "app:render"
import "app:theme"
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
	glow(w * 0.5, h * 0.47, w * 1.1, h * 1.1, min(w, h) * 0.7, fade(WHITE, 0.03 * aura))
}

dots :: proc(x0, y0, x1, y1, gap: f32, color: Color, radius: f32 = 1) {
	start_x := math.floor(x0 / gap) * gap
	start_y := math.floor(y0 / gap) * gap
	for y := start_y; y <= y1; y += gap {
		for x := start_x; x <= x1; x += gap {
			dot := Rect{x - radius, y - radius, radius * 2, radius * 2}
			rrect(dot, radius, color)
		}
	}
}

logo :: proc(cx, cy, size: f32, alpha: f32 = 1) {
	opacity := clamp01(alpha) * view.alpha
	if opacity <= 0 {
		return
	}

	svg_id := render.svg_intern(theme.LOGO_SVG, theme.LOGO_INK)
	render.state.svgs[svg_id].pinned = true

	top_left := device_point(cx - size / 2, cy - size / 2)
	pixels_per_unit := unit()
	clip_frame := render.Clip_Frame {
		clip    = view.clip,
		radii   = view.round,
		opacity = 1,
	}
	logo_size := size * pixels_per_unit
	render.draw_svg_id(
		svg_id,
		{top_left.x, top_left.y, logo_size, logo_size},
		&clip_frame,
		opacity,
	)
}

MARK_ROUND :: f32(0.225)
MARK_LOGO :: f32(0.82)

mark :: proc(cx, cy, size: f32) {
	mark_tile(cx, cy, size)
	logo(cx, cy, size * MARK_LOGO)
}

mark_tile :: proc(cx, cy, size: f32) {
	radius := size * MARK_ROUND
	tile_rect := Rect{cx - size / 2, cy - size / 2, size, size}
	shadow(tile_rect, radius, {0, size * 0.1}, size * 0.36, fade(BLACK, 0.4))
	rrect(tile_rect, radius, LOGO_BG)
	stroke(tile_rect, radius, 1, fade(WHITE, 0.14))
}

TEXT_HEADING :: theme.TEXT_HEADING
HEADING_WEIGHT :: Weight(theme.WEIGHT_HEADING)

cursor :: proc(x, y: f32, label: string, color: Color, alpha: f32 = 1) {
	if alpha <= 0 {
		return
	}

	push_alpha(alpha)
	glow(x, y + 2, 16, 16, 10, fade(BLACK, 0.4))
	circle(x, y, 8, WHITE)
	circle(x, y, 6, color)

	if label != "" {
		label_width := measure(label, 12, weight = .Semibold) + 18
		pill := Rect{x + 9, y + 9, label_width, 23}
		shadow(pill, 11.5, {0, 3}, 8, fade(BLACK, 0.3))
		rrect(pill, 11.5, color)
		text(pill.x + 9, pill.y + 16, label, 12, WHITE, weight = .Semibold)
	}

	pop_alpha()
}

bar :: proc(x, y, w, h: f32, color: Color) {
	rrect({x, y, w, h}, h / 2, color)
}
