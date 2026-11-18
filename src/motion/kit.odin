package motion

import "core:math"

BG :: 0x0d0e11
CANVAS :: 0x17181c
PANEL :: 0x1b1c21
RAISED :: 0x25272d
LINE :: 0x2d3037
INK :: 0xeeece8
MUTED :: 0x8f939c
FAINT :: 0x5d616b
BLUE :: 0x0d99ff
AGENT :: 0xd97757
BRAND :: 0x9333ea
BRAND_LIGHT :: 0xb46cf7
BRAND_DEEP :: 0x6421c9
DARK :: 0x1d1e22
GREY :: 0xdcdee3
WHITE :: 0xffffff

Look :: struct {
	bg, ink, accent: u32,
}

LOOKS := [?]Look {
	{0xffffff, 0x1d1e22, 0x2f7cf6},
	{0x14161c, 0xe8e9ee, 0x7c9cff},
	{0xf6f1ea, 0x2b2420, 0xb4552d},
	{0xeef3ef, 0x1e2a22, 0x3f8f5b},
	{0x1b1a22, 0xf0eef8, 0xd36cf0},
	{0xfff7e8, 0x2a2416, 0xe0a425},
	{0xe9eefb, 0x1a2140, 0x3956d6},
	{0x101412, 0xe4f1e8, 0x45c27a},
}

backdrop :: proc(w, h: f32, aura: f32 = 1) {
	rrect({0, 0, w, h}, 0, rgb(BG))
	glow(w * 0.5, h * 0.46, w * 0.7, h * 0.5, 260, rgb(BRAND, 0.13 * aura))
	glow(w * 0.62, h * 0.62, w * 0.4, h * 0.3, 220, rgb(BLUE, 0.06 * aura))
}

dots :: proc(x0, y0, x1, y1, gap: f32, color: Color, radius: f32 = 1) {
	sx := math.floor(x0 / gap) * gap
	sy := math.floor(y0 / gap) * gap
	for y := sy; y <= y1; y += gap {
		for x := sx; x <= x1; x += gap do rrect({x - radius, y - radius, radius * 2, radius * 2}, radius, color)
	}
}

mark :: proc(cx, cy, size: f32, letter: f32 = 1) {
	b := Rect{cx - size / 2, cy - size / 2, size, size}
	radius := size * 0.24
	glow(cx, cy + size * 0.1, size * 1.2, size * 1.2, size * 0.9, rgb(BRAND, 0.35))
	shadow(b, radius, {0, size * 0.08}, size * 0.3, rgb(0x000000, 0.4))
	gradient(b, radius, 150, rgb(BRAND_LIGHT), rgb(BRAND_DEEP))
	gradient({b.x, b.y, b.w, b.h * 0.5}, radius, 180, rgb(WHITE, 0.16), rgb(WHITE, 0))
	if letter > 0 {
		push_alpha(letter)
		text_mid(cx, cy + size * 0.19, "D", size * 0.52, rgb(WHITE), .Sans, .Semibold)
		pop_alpha()
	}
}

TAGLINE :: "Describe a screen. Then make it yours."

welcome_title :: proc(t, at, cx, y: f32, with_title := true) {
	if with_title {
		dy, a := rise(t, at, 22, 0.7, 0.16)
		push_alpha(a)
		text_mid(cx, y + dy, "Welcome to Designobo", 46, rgb(INK), .Display, .Semibold)
		pop_alpha()
	}
	dy, a := rise(t, at + 0.12, 16, 0.7, 0.1)
	push_alpha(a)
	text_mid(cx, y + 40 + dy, TAGLINE, 18, rgb(MUTED))
	pop_alpha()
	button(t, at + 0.24, cx, y + 78)
}

button :: proc(t, at, cx, y: f32) {
	k := spring(t, at, 0.6, 0.25)
	if k <= 0 do return
	push_alpha(k * 1.4)
	push_camera(cx, y + 23, lerp(0.9, 1, k))
	b := Rect{cx - 84, y, 168, 46}
	shadow(b, 23, {0, 8}, 24, rgb(BRAND, 0.35))
	rrect(b, 23, rgb(WHITE))
	text_mid(cx, b.y + 29, "Get started", 15, rgb(BG), .Sans, .Semibold)
	pop_camera()
	pop_alpha()
}

cursor :: proc(x, y: f32, label: string, color: u32, alpha: f32 = 1) {
	if alpha <= 0 do return
	push_alpha(alpha)
	glow(x, y + 2, 16, 16, 10, rgb(0x000000, 0.4))
	circle(x, y, 8, rgb(WHITE))
	circle(x, y, 6, rgb(color))
	if label != "" {
		w := measure(label, 12, .Sans, .Semibold) + 18
		b := Rect{x + 9, y + 9, w, 23}
		shadow(b, 11.5, {0, 3}, 8, rgb(0x000000, 0.3))
		rrect(b, 11.5, rgb(color))
		text(b.x + 9, b.y + 16, label, 12, rgb(WHITE), .Sans, .Semibold)
	}
	pop_alpha()
}

bar :: proc(x, y, w, h: f32, color: Color) {
	rrect({x, y, w, h}, h / 2, color)
}

site :: proc(b: Rect, look: Look, style: int) {
	ink, soft, acc := rgb(look.ink), rgb(look.ink, 0.16), rgb(look.accent)
	u := b.w / 520
	shadow(b, 14 * u, {0, 12 * u}, 40 * u, rgb(0x000000, 0.35))
	rrect(b, 14 * u, rgb(look.bg))
	x, y := b.x, b.y
	rrect({x + 24 * u, y + 24 * u, 18 * u, 18 * u}, 5 * u, acc)
	for i in 0 ..< 3 do bar(x + b.w - 200 * u + f32(i) * 56 * u, y + 30 * u, 40 * u, 6 * u, soft)

	switch style % 4 {
	case 0:
		bar(x + 28 * u, y + 90 * u, 240 * u, 24 * u, ink)
		bar(x + 28 * u, y + 124 * u, 180 * u, 24 * u, ink)
		bar(x + 28 * u, y + 170 * u, 220 * u, 7 * u, soft)
		bar(x + 28 * u, y + 184 * u, 160 * u, 7 * u, soft)
		rrect({x + 28 * u, y + 214 * u, 120 * u, 36 * u}, 18 * u, acc)
		rrect({x + 300 * u, y + 70 * u, 192 * u, 236 * u}, 12 * u, rgb(look.accent, 0.25))
	case 1:
		bar(x + 28 * u, y + 84 * u, 300 * u, 22 * u, ink)
		for i in 0 ..< 3 {
			cx := x + 28 * u + f32(i) * 160 * u
			rrect({cx, y + 130 * u, 144 * u, 180 * u}, 10 * u, rgb(look.accent, 0.2))
			bar(cx + 14 * u, y + 250 * u, 90 * u, 7 * u, soft)
			bar(cx + 14 * u, y + 266 * u, 60 * u, 7 * u, soft)
		}
	case 2:
		cx := x + b.w / 2
		bar(cx - 150 * u, y + 110 * u, 300 * u, 26 * u, ink)
		bar(cx - 110 * u, y + 148 * u, 220 * u, 26 * u, ink)
		bar(cx - 120 * u, y + 196 * u, 240 * u, 7 * u, soft)
		rrect({cx - 70 * u, y + 230 * u, 140 * u, 40 * u}, 20 * u, acc)
	case 3:
		bar(x + 28 * u, y + 84 * u, 200 * u, 22 * u, ink)
		for i in 0 ..< 4 {
			ry := y + 130 * u + f32(i) * 48 * u
			circle(x + 46 * u, ry + 18 * u, 18 * u, rgb(look.accent, 0.35))
			bar(x + 78 * u, ry + 8 * u, 220 * u, 8 * u, soft)
			bar(x + 78 * u, ry + 22 * u, 140 * u, 7 * u, soft)
			rrect({x + b.w - 92 * u, ry + 6 * u, 64 * u, 24 * u}, 12 * u, rgb(look.accent, 0.25))
		}
	}
}
