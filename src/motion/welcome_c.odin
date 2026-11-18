package motion

import "core:math"

@(private = "file")
SPOTS := [?][2]f32 {
	{205, 150},
	{742, 128},
	{838, 300},
	{150, 318},
	{300, 470},
	{668, 470},
	{468, 92},
	{330, 236},
	{628, 216},
	{575, 388},
	{215, 402},
	{835, 192},
}

@(private = "file")
HOME :: [2]f32{480, 280}

@(private = "file")
WORD :: "Designobo"

welcome_c :: proc(t: f32) {
	b: Beats
	pieces_in := beat(&b, "pieces.in", 0.15)
	pieces_stagger := tune("pieces.stagger", 0.05)
	fly_at := beat(&b, "fly.after", 1.35)
	fly_stagger := tune("fly.stagger", 0.04)
	fly_duration := tune("fly.duration", 0.62)
	swirl := tune("fly.swirl", 60)
	mark_at := fly_at + tune("mark.after", 0.3)
	mark_bounce := tune("mark.bounce", 0.35)
	b.t = fly_at + f32(len(SPOTS) - 1) * fly_stagger + fly_duration
	ring_at := b.t
	lock_at := beat(&b, "lockup.after", 0.55)
	lock_duration := tune("lockup.duration", 0.8)
	tag_at := beat(&b, "tagline.after", 0.5)

	grown := spring(t, mark_at, 0.7, mark_bounce)
	backdrop(960, 600, 0.4 + 0.8 * clamp01(grown))

	for spot, i in SPOTS {
		appear := spring(t, pieces_in + f32(i) * pieces_stagger, 0.6, 0.2)
		if appear <= 0 do continue
		start := fly_at + f32(i) * fly_stagger
		k := ease(t, start, fly_duration, Bezier{0.45, -0.3, 0.8, 0.35})
		if k >= 1 do continue
		fi := f32(i)
		bob := [2]f32{math.sin(t * 1.3 + fi * 1.7) * 6, math.cos(t * 1.1 + fi * 2.3) * 6}
		from := spot + bob
		dir := HOME - from
		perp := [2]f32{-dir.y, dir.x} / max(math.sqrt(dir.x * dir.x + dir.y * dir.y), 1)
		p := from + dir * k + perp * math.sin(math.PI * clamp01(k)) * swirl
		scale := lerp(lerp(0.8, 1, appear), 0.2, clamp01(k))
		push_alpha(clamp01(appear * 1.5) * (1 - smooth((k - 0.7) / 0.3)))
		push_offset(p.x - spot.x, p.y - spot.y)
		push_camera(spot.x, spot.y, scale)
		piece(i, spot.x, spot.y)
		pop_camera()
		pop_camera()
		pop_alpha()
	}

	word_size: f32 = 58
	ww := measure(WORD, word_size, .Display, .Semibold)
	l := ease(t, lock_at, lock_duration, EASE_IN_OUT)
	size := lerp(96, 84, l)
	total := 84 + 22 + ww
	cx := lerp(HOME.x, 480 - total / 2 + 42, l)

	ring := progress(t, ring_at, 0.9)
	if ring > 0 && ring < 1 {
		e := bezier(EASE_OUT, ring)
		r := lerp(50, 210, e)
		stroke({cx - r, HOME.y - r, r * 2, r * 2}, r, 2, rgb(BRAND_LIGHT, 0.55 * (1 - ring)))
		glow(cx, HOME.y, 160, 160, 120, rgb(BRAND_LIGHT, 0.35 * pulse(t, ring_at, 0.5)))
	}

	if grown > 0 {
		kick: f32
		for i in 0 ..< len(SPOTS) do kick += 0.05 * pulse(t, fly_at + f32(i) * fly_stagger + fly_duration - 0.04, 0.22)
		push_alpha(grown * 2)
		push_camera(cx, HOME.y, max(grown, 0) + kick)
		mark(cx, HOME.y, size, spring(t, ring_at, 0.5, 0.1))
		pop_camera()
		pop_alpha()
	}

	reveal := ease(t, lock_at + 0.18, 0.75, EASE_OUT)
	if reveal > 0 {
		x0 := cx + 42 + 22
		push_clip({x0 - 4, 0, (ww + 12) * reveal, 600})
		text(x0 - 24 * (1 - reveal), HOME.y + 20, WORD, word_size, rgb(INK), .Display, .Semibold)
		pop_clip()
	}

	welcome_title(t, tag_at, 480, 334, false)
}

@(private = "file")
piece :: proc(i: int, cx, cy: f32) {
	switch i {
	case 0:
		b := Rect{cx - 56, cy - 19, 112, 38}
		shadow(b, 19, {0, 6}, 18, rgb(BLUE, 0.35))
		rrect(b, 19, rgb(BLUE))
		text_mid(cx, cy + 5, "Publish", 13, rgb(WHITE), .Sans, .Semibold)
	case 1:
		b := Rect{cx - 27, cy - 15, 54, 30}
		rrect(b, 15, rgb(0x34c759))
		circle(cx + 12, cy, 12, rgb(WHITE))
	case 2:
		colors := [3]u32{0xf2b84b, 0x7c9cff, 0xd36cf0}
		for c, j in colors {
			x := cx - 26 + f32(j) * 24
			circle(x, cy, 18, rgb(BG))
			circle(x, cy, 16, rgb(c))
		}
	case 3:
		b := Rect{cx - 80, cy - 34, 160, 68}
		rrect(b, 12, rgb(RAISED))
		stroke(b, 12, 1, rgb(LINE))
		text(b.x + 14, b.y + 26, "Make it yours", 14, rgb(INK), .Display, .Semibold)
		bar(b.x + 14, b.y + 38, 120, 6, rgb(WHITE, 0.16))
		bar(b.x + 14, b.y + 50, 84, 6, rgb(WHITE, 0.16))
	case 4:
		colors := [5]u32{0xef4444, 0xf59e0b, 0x22c55e, 0x0d99ff, 0x9333ea}
		b := Rect{cx - 70, cy - 16, 140, 32}
		rrect(b, 16, rgb(RAISED))
		for c, j in colors do circle(b.x + 18 + f32(j) * 26, cy, 9, rgb(c))
	case 5:
		bar(cx - 75, cy - 3, 150, 6, rgb(WHITE, 0.14))
		bar(cx - 75, cy - 3, 96, 6, rgb(BRAND_LIGHT))
		circle(cx + 21, cy, 10, rgb(WHITE))
	case 6:
		rrect({cx - 70, cy - 10, 20, 20}, 6, rgb(BLUE))
		text_mid(cx - 60, cy + 5, "✓", 13, rgb(WHITE), .Sans, .Bold)
		text(cx - 40, cy + 5, "Remember me", 13, rgb(INK))
	case 7:
		b := Rect{cx - 56, cy - 42, 112, 84}
		gradient(b, 12, 150, rgb(0xffd6a5), rgb(0xff8fab))
		circle(b.x + 30, b.y + 28, 10, rgb(WHITE, 0.85))
		rrect({b.x + 12, b.y + 56, 88, 16}, 8, rgb(WHITE, 0.45))
	case 8:
		b := Rect{cx - 36, cy - 36, 72, 72}
		rrect(b, 14, rgb(0xf5f3ee))
		text_mid(cx, cy + 12, "Aa", 30, rgb(DARK), .Display, .Semibold)
	case 9:
		b := Rect{cx - 64, cy - 20, 128, 40}
		rrect(b, 20, rgb(WHITE))
		circle(b.x + 20, cy, 11, rgb(AGENT))
		text(b.x + 38, cy + 5, "Love this", 13, rgb(DARK), .Sans, .Medium)
	case 10:
		b := Rect{cx - 82, cy - 17, 164, 34}
		rrect(b, 10, rgb(PANEL))
		stroke(b, 10, 1, rgb(LINE))
		circle(b.x + 18, cy, 6, rgb(MUTED))
		circle(b.x + 18, cy, 4, rgb(PANEL))
		text(b.x + 32, cy + 5, "Search screens", 12, rgb(FAINT))
	case 11:
		b := Rect{cx - 52, cy - 15, 104, 30}
		rrect(b, 15, rgb(RAISED))
		rrect({b.x + 4, b.y + 4, 48, 22}, 11, rgb(WHITE, 0.12))
		text_mid(b.x + 28, cy + 4, "Light", 11, rgb(INK), .Sans, .Medium)
		text_mid(b.x + 78, cy + 4, "Dark", 11, rgb(MUTED), .Sans, .Medium)
	}
}
