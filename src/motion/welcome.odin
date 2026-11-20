package motion

import "core:math"
import "core:math/linalg"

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
	{924, 561},
	{50, 566},
	{917, 37},
	{32, 65},
	{907, 432},
	{212, 30},
	{483, 524},
	{40, 179},
	{405, 364},
	{768, 570},
	{615, 568},
	{347, 565},
	{38, 461},
	{792, 33},
	{492, 193},
	{627, 59},
	{193, 563},
	{769, 388},
	{317, 34},
	{112, 49},
	{138, 484},
	{896, 113},
	{609, 311},
	{136, 228},
	{330, 121},
	{712, 314},
	{810, 493},
	{434, 450},
	{638, 124},
	{520, 461},
	{703, 54},
	{725, 213},
	{315, 332},
	{408, 30},
	{522, 29},
	{892, 367},
	{856, 558},
	{908, 495},
	{99, 113},
	{690, 410},
	{195, 85},
	{61, 398},
	{422, 148},
	{819, 107},
	{418, 507},
	{731, 521},
	{572, 521},
	{537, 141},
	{226, 220},
	{811, 439},
	{433, 206},
	{48, 236},
}

@(private = "file")
TINTS := [?]Color{AMBER, SKY, CORAL, GREEN, ROSE, BLUE, RED, MINT}

@(private = "file")
HERO_TINTS := [12]Color{BLUE, GREEN, CORAL, INK, AMBER, BLUE, BLUE, ROSE, INK, AGENT, SKY, INK}

@(private = "file")
HOME :: [2]f32{480, 300}

@(private = "file")
SPIRAL_SQUASH :: 1.4

@(private = "file")
SPIRAL_REACH :: 660

@(private = "file")
SPIRAL_ARM_TURNS :: 3

@(private = "file")
WORD :: "Designobo"

@(private = "file")
LOCK_MARK :: f32(44)

@(private = "file")
LOCK_GAP :: f32(12)

@(private = "file")
HERO_HALF := [12][2]f32 {
	{56, 19},
	{27, 15},
	{44, 18},
	{80, 34},
	{70, 16},
	{75, 10},
	{70, 10},
	{56, 42},
	{36, 36},
	{64, 20},
	{82, 17},
	{52, 15},
}

@(private = "file")
SMALL_HALF := [12][2]f32 {
	{14, 14},
	{23, 11},
	{13, 13},
	{10, 10},
	{30, 13},
	{28, 8},
	{17, 10},
	{11, 11},
	{22, 17},
	{24, 8},
	{32, 7},
	{42, 13},
}

@(private = "file")
DESIGN :: [2]f32{960, 600}
TAP_AT :: f32(1.8)
HOVER_S :: f32(0.55)
WELCOME_LENGTH :: f32(8.1)
ORB_REACH :: f32(72)

@(private = "file")
FLIGHT :: Bezier{0.3, 0.06, 0.8, 0.8}

@(private = "file")
Flight :: struct {
	p:                  [2]f32,
	scale, alpha, melt: f32,
	visible:            bool,
}

@(private = "file")
Page :: struct {
	size, home: [2]f32,
	reach:      f32,
	spots:      [len(SPOTS)][2]f32,
	round:      bool,
	zoom:       f32,
}

@(private = "file")
pg: Page

Absorb :: enum {
	Goo,
	Tuck,
	Light,
	Bead,
}

welcome_c :: proc(t: f32) {welcome(t, .Goo)}
welcome_d :: proc(t: f32) {welcome(t, .Tuck)}
welcome_e :: proc(t: f32) {welcome(t, .Light)}
welcome_f :: proc(t: f32) {welcome(t, .Bead)}
welcome_g :: proc(t: f32) {
	at := tune("tap.at", TAP_AT)
	welcome(t - at, .Bead, true, t, clamp01((t - at + 0.8) / HOVER_S))
}

welcome_tap :: proc(since, clock, hover: f32) {
	welcome(since, .Bead, true, clock, hover)
}

welcome_orb_hit :: proc(x, y: f32) -> bool {
	if pg.zoom <= 0 do return false
	d := [2]f32{x, y} / pg.zoom - pg.home
	return d.x * d.x + d.y * d.y <= ORB_REACH * ORB_REACH
}

Lockup :: struct {
	mark:      [2]f32,
	mark_size: f32,
	word:      [2]f32,
	word_size: f32,
}

welcome_lockup :: proc() -> Lockup {
	zoom := page_layout(tune("page.zoom", 1.2))
	ww := measure(WORD, TEXT_HEADING, weight = HEADING_WEIGHT)
	cx := pg.size.x / 2 - (LOCK_MARK + LOCK_GAP + ww) / 2 + LOCK_MARK / 2
	return {
		mark = [2]f32{cx, pg.home.y} * zoom,
		mark_size = LOCK_MARK * zoom,
		word = [2]f32{cx + LOCK_MARK / 2 + LOCK_GAP, pg.home.y + 10} * zoom,
		word_size = TEXT_HEADING * zoom,
	}
}

welcome :: proc(t: f32, style: Absorb, tapped := false, clock: f32 = 0, hover: f32 = 0) {
	b: Beats
	pieces_in := beat(&b, "pieces.in", 0.15)
	pieces_stagger := tune("pieces.stagger", 0.014)
	fly_at := beat(&b, "fly.after", 1.35)
	fly_spread := tune("fly.spread", 2.4)
	fly_duration := tune("fly.duration", 2)
	fly_last := tune("fly.duration.last", 1.6)
	turns := tune("fly.turns", 2.25)
	grow_from := tune("absorb.grow.from", 0.3)
	grow_peak := tune("absorb.grow.peak", 1.35)
	gulp_kick := tune("absorb.gulp.kick", 0.2)
	gulp_time := tune("absorb.gulp.time", 0.36)
	mark_at := fly_at + tune("mark.after", 1.1)
	mark_bounce := tune("mark.bounce", 0.35)
	b.t = fly_at + fly_spread + fly_last
	ring_at := b.t
	lock_at := beat(&b, "lockup.after", 0.55)
	lock_duration := tune("lockup.duration", 0.8)
	wave := tune("tap.wave", 1.1)

	push_camera(0, 0, page_layout(tune("page.zoom", 1.2)))
	defer pop_camera()
	pg.round = style == .Bead
	home := pg.home
	mid := pg.size.x / 2

	waves := spiral_waves()
	starts, arrivals: [len(SPOTS)]f32
	eaten, mass: f32
	first := max(f32)
	for _, i in SPOTS {
		starts[i] = fly_at + waves[i] * fly_spread
		arrivals[i] = starts[i] + lerp(fly_duration, fly_last, waves[i])
		first = min(first, arrivals[i])
		mass += piece_mass(i)
		eaten += piece_mass(i) * spring(t, arrivals[i], 0.42, 0.4)
	}

	grown := spring(t, mark_at, 0.7, mark_bounce)
	if tapped {
		grown = spring(t, first - 0.02, 0.4, mark_bounce)
		grow_from = tune("tap.grow.from", 0.14)
	}
	backdrop(pg.size.x, pg.size.y, 0.4 + 0.8 * clamp01(grown) + (tapped ? 0.6 * pulse(t, 0, 1.2) : 0))

	reach: f32
	for spot in pg.spots do reach = max(reach, linalg.length(spot - home))
	reach *= 1.05
	if tapped do seed(t, clock, hover, wave, reach)

	full := lerp(grow_from, grow_peak, eaten / mass)
	mark_scale := max(grown, 0) * lerp(full, 1, spring(t, ring_at, 0.6, 0.25))
	mark_half := 48 * mark_scale
	rim := style == .Goo ? 0 : mark_half

	flights: [len(SPOTS)]Flight
	for _, i in SPOTS {
		appear_at := pieces_in + f32(i) * pieces_stagger
		if tapped do appear_at = wave * (1 - math.sqrt(1 - linalg.length(pg.spots[i] - home) / reach))
		appear := spring(t, appear_at, 0.6, 0.2)
		if appear <= 0 do continue
		k := ease(t, starts[i], arrivals[i] - starts[i], FLIGHT)
		if k >= 1 do continue
		flights[i] = Flight {
			p       = flight_at(i, t, k, rim, turns),
			scale   = lerp(lerp(0.8, 1, appear), end_scale(i, style, mark_half), k),
			alpha   = clamp01(appear * 1.5),
			visible = true,
		}
	}

	kick, flash: f32
	switch style {
	case .Goo:
		kick = goo_pieces(flights[:], mark_half, grown, tune("absorb.reach", 45))
	case .Tuck:
		tuck_pieces(t, flights[:], arrivals[:], mark_half, turns, tune("absorb.tuck", 0.22))
	case .Light:
		light_pieces(t, flights[:], starts[:], arrivals[:], rim, turns, tune("absorb.lead", 0.45))
	case .Bead:
		bead_pieces(t, flights[:], arrivals[:], rim, turns, tune("absorb.lead", 0.4))
	}
	for arrive, i in arrivals {
		since := t - arrive
		if since < 0 || since > gulp_time do continue
		bite := piece_bite(i) * smooth(since / 0.05) * (1 - smooth(since / gulp_time))
		kick += gulp_kick * bite
		flash += bite
	}
	kick = min(kick, 0.32)
	flash = clamp01(flash)

	stretch, shift: [2]f32
	if style == .Bead {
		wobble := tune("bead.wobble", 0.3)
		for arrive, i in arrivals {
			e := t - arrive
			if e < 0 || e > 0.6 do continue
			w := -math.exp(-8 * e) * math.sin(28 * e) * wobble * lerp(0.45, 1, math.sqrt(piece_bite(i)))
			dir, _ := flight_dir(i, t, 1, turns)
			d := norm(dir)
			stretch += [2]f32{d.x * d.x - 0.5 * d.y * d.y, d.y * d.y - 0.5 * d.x * d.x} * w
			shift += d * w * 0.4
		}
		stretch = {clamp(stretch.x, -0.12, 0.2), clamp(stretch.y, -0.12, 0.2)}
	}

	ww := measure(WORD, TEXT_HEADING, weight = HEADING_WEIGHT)
	l := ease(t, lock_at, lock_duration, EASE_IN_OUT)
	size := lerp(96, LOCK_MARK, l)
	total := LOCK_MARK + LOCK_GAP + ww
	cx := lerp(mid, mid - total / 2 + LOCK_MARK / 2, l)

	ring := progress(t, ring_at, 0.9)
	if ring > 0 && ring < 1 {
		e := bezier(EASE_OUT, ring)
		r := lerp(50, 210, e)
		stroke({cx - r, home.y - r, r * 2, r * 2}, corner(r, e), 1.5, fade(WHITE, 0.3 * (1 - ring)))
		glow(cx, home.y, 160, 160, 120, fade(WHITE, 0.14 * pulse(t, ring_at, 0.5)))
	}

	shown := size / 2 * (mark_scale + kick)
	c := [2]f32{cx, home.y} + shift * shown
	half := shown * (1 + stretch)
	if grown > 0 {
		push_alpha(clamp01(grown * 2))
		glow(cx, home.y, shown * 3, shown * 3, shown * 1.5, fade(WHITE, 0.14 * flash))
		if style == .Goo {
			push_camera(cx, home.y, mark_scale + kick)
			mark_tile(cx, home.y, size)
			pop_camera()
		} else {
			tile(c, half, mark_scale + kick)
		}
		pop_alpha()
	}

	if style == .Goo {
		for f, i in flights {
			if f.visible && f.melt > 0 do draw_absorbing(i, f, mark_half)
		}
	}

	if grown > 0 {
		push_alpha(clamp01(grown * 2))
		if style == .Goo {
			for arrive, i in arrivals {
				since := t - arrive
				if since >= 0 && since <= gulp_time do draw_gulp(i, since / gulp_time, shown, turns)
			}
		} else {
			impacts(t, arrivals[:], c, half, turns, gulp_time, tune("absorb.light", 1))
		}
		push_camera(c.x, c.y, mark_scale + kick)
		logo(c.x, c.y, size * MARK_LOGO)
		pop_camera()
		rrect(
			{c.x - half.x, c.y - half.y, half.x * 2, half.y * 2},
			min(half.x, half.y) * 2 * MARK_ROUND,
			fade(WHITE, 0.08 * flash),
		)
		pop_alpha()
	}

	reveal := ease(t, lock_at + 0.18, 0.75, EASE_OUT)
	if reveal > 0 {
		x0 := cx + LOCK_MARK / 2 + LOCK_GAP
		push_clip({x0 - 4, 0, (ww + 12) * reveal, pg.size.y})
		text(x0 - 12 * (1 - reveal), home.y + 10, WORD, TEXT_HEADING, INK, weight = HEADING_WEIGHT)
		pop_clip()
	}
}

@(private = "file")
seed :: proc(t, clock, hover, wave, reach: f32) {
	PERIOD :: 3.0
	PULSE_AT :: 0.5
	R :: 10
	p := pg.home
	hover := smooth(hover)

	if t < 0.3 {
		idle := (1 - smooth(t / 0.15)) * (1 + 0.4 * hover)
		for k in 0 ..< 2 {
			ph := (clock - PULSE_AT) / PERIOD - f32(k) * 0.5
			if ph < 0 do continue
			u := ph - math.floor(ph)
			d := lerp(R * 2, R * 24, bezier(EASE_OUT, u))
			glow(p.x, p.y, d, d, d * 0.4, fade(BLUE, 0.26 * (1 - u) * (1 - u) * smooth(u / 0.1) * idle))
		}
	}

	if t >= 0 && t < wave {
		u := t / wave
		r := reach * (1 - (1 - u) * (1 - u))
		stroke({p.x - r, p.y - r, r * 2, r * 2}, r, 1.5, fade(BLUE, 0.4 * (1 - u)))
		g := lerp(40, 260, bezier(EASE_OUT, u))
		glow(p.x, p.y, g, g, g * 0.6, fade(BLUE, 0.22 * pulse(t, 0, 0.7)))
	}

	if t >= 0.2 do return
	breathe := 0.5 + 0.5 * math.sin(clock * math.TAU / PERIOD)
	press := t < 0 ? 1 + 0.05 * breathe : 1 + 0.5 * pulse(t, 0, 0.12) - smooth(t / 0.2)
	if press > 0 do orb(p, R * press * lerp(1, 1.4, hover), clock, clamp01(breathe + 0.6 * hover))
}

@(private = "file")
orb :: proc(p: [2]f32, r, t, breathe: f32) {
	light := mix(BLUE, WHITE, 0.55)
	glow(p.x, p.y, r * 7, r * 7, r * 3.2, fade(BLUE, lerp(0.3, 0.45, breathe)))
	glow(p.x, p.y, r * 3, r * 3, r * 1.2, fade(light, lerp(0.2, 0.32, breathe)))
	circle(p.x, p.y, r, mix(BLUE, BLACK, 0.18))
	push_clip({p.x - r, p.y - r, r * 2, r * 2}, r)
	a := t * 0.8
	h := p + [2]f32{-0.3 + 0.08 * math.cos(a), -0.36 + 0.08 * math.sin(a)} * r
	glow(p.x + r * 0.1, p.y + r * 0.15, r * 2.4, r * 2.4, r * 0.9, fade(BLUE, 0.9))
	glow(h.x, h.y, r * 1.5, r * 1.5, r * 0.9, fade(light, 0.85))
	glow(p.x + r * 0.45, p.y + r * 0.55, r * 1.2, r * 1.2, r * 0.7, fade(mix(BLUE, WHITE, 0.3), 0.35))
	glow(h.x, h.y, r * 0.6, r * 0.6, r * 0.35, fade(WHITE, 0.75))
	pop_clip()
	stroke({p.x - r, p.y - r, r * 2, r * 2}, r, 0.75, fade(light, 0.35))
}

@(private = "file")
page_layout :: proc(zoom_max: f32) -> f32 {
	zoom := clamp(min(view.w / DESIGN.x, view.h / DESIGN.y), 0.1, max(zoom_max, 0.1))
	pg.size = [2]f32{view.w, view.h} / zoom
	stretch := pg.size / DESIGN
	center := pg.size / 2
	pg.home = center + (HOME - DESIGN / 2)
	pg.reach = SPIRAL_REACH * (stretch.x + stretch.y) / 2
	for s, i in SPOTS do pg.spots[i] = center + (s - DESIGN / 2) * stretch
	pg.zoom = zoom
	return zoom
}

@(private = "file")
norm :: proc(v: [2]f32) -> [2]f32 {
	n := math.sqrt(v.x * v.x + v.y * v.y)
	return n > 0 ? v / n : {}
}

@(private = "file")
flight_dir :: proc(i: int, t, k, turns: f32) -> (dir: [2]f32, from: f32) {
	fi := f32(i)
	bob := [2]f32{math.sin(t * 1.3 + fi * 1.7) * 6, math.cos(t * 1.1 + fi * 2.3) * 6}
	p := pg.spots[i] + bob
	d := [2]f32{p.x - pg.home.x, (p.y - pg.home.y) * SPIRAL_SQUASH}
	angle := math.atan2(d.y, d.x) + turns * math.TAU * math.pow(k, 1.55)
	squash := pg.round ? lerp(SPIRAL_SQUASH, 1, smooth(k)) : SPIRAL_SQUASH
	return {math.cos(angle), math.sin(angle) / squash}, math.sqrt(d.x * d.x + d.y * d.y)
}

@(private = "file")
flight_at :: proc(i: int, t, k, rim, turns: f32) -> [2]f32 {
	dir, from := flight_dir(i, t, k, turns)
	end := rim_at(dir, rim)
	return pg.home + dir * (end + (from - end) * math.pow(1 - k, 0.85))
}

@(private = "file")
contact :: proc(i: int, t, rim, turns: f32) -> (at, inward: [2]f32) {
	dir, _ := flight_dir(i, t, 1, turns)
	return pg.home + dir * rim_at(dir, rim), -norm(dir)
}

@(private = "file")
rim_at :: proc(dir: [2]f32, rim: f32) -> f32 {
	return pg.round ? rim : rim / max(abs(dir.x), abs(dir.y))
}

@(private = "file")
corner :: proc(r, k: f32) -> f32 {
	return pg.round ? lerp(r * 2 * MARK_ROUND, r, k) : r * 2 * MARK_ROUND
}

@(private = "file")
end_scale :: proc(i: int, style: Absorb, mark_half: f32) -> f32 {
	if style != .Tuck do return 0.2
	h := piece_half(i)
	return min(0.2, 0.8 * max(mark_half, 8) / max(h.x, h.y))
}

@(private = "file")
tile :: proc(c, half: [2]f32, zoom: f32) {
	radius := min(half.x, half.y) * 2 * MARK_ROUND
	b := Rect{c.x - half.x, c.y - half.y, half.x * 2, half.y * 2}
	size := half.x + half.y
	shadow(b, radius, {0, size * 0.1}, size * 0.36, fade(BLACK, 0.4))
	rrect(b, radius, LOGO_BG)
	stroke(b, radius, zoom, fade(WHITE, 0.14))
}

@(private = "file")
impacts :: proc(t: f32, arrivals: []f32, c, half: [2]f32, turns, ring_time, light: f32) {
	LIGHT_TIME :: 0.6
	box := Rect{c.x - half.x, c.y - half.y, half.x * 2, half.y * 2}
	radius := min(half.x, half.y) * 2 * MARK_ROUND
	push_clip(box, radius)
	for arrive, i in arrivals {
		e := t - arrive
		if e < 0 || e > LIGHT_TIME do continue
		u := e / LIGHT_TIME
		dir, _ := flight_dir(i, t, 1, turns)
		p := c + dir / max(abs(dir.x) / half.x, abs(dir.y) / half.y)
		s := math.sqrt(piece_bite(i))
		g := min(half.x, half.y) * lerp(0.6, 1.1, s)
		a := light * smooth(e / 0.04) * (1 - u) * (1 - u) * lerp(0.12, 0.35, s) * piece_glow(i)
		glow(p.x, p.y, g, g, g * 0.5, fade(piece_tint(i), a))
	}
	pop_clip()
	for arrive, i in arrivals {
		e := t - arrive
		if e < 0 || e > ring_time || piece_bite(i) < 0.6 do continue
		u := e / ring_time
		s := 38 * bezier(EASE_OUT, u)
		b := Rect{box.x - s, box.y - s, box.w + 2 * s, box.h + 2 * s}
		stroke(
			b,
			corner(min(half.x, half.y) + s, bezier(EASE_OUT, u)),
			1.2,
			fade(piece_tint(i), 0.4 * (1 - u) * piece_glow(i)),
		)
	}
}

@(private = "file")
goo_pieces :: proc(flights: []Flight, mark_half, grown, reach: f32) -> (kick: f32) {
	for &f, i in flights {
		if !f.visible do continue
		half := piece_half(i) * f.scale
		offset := f.p - pg.home
		gap := max(abs(offset.x) - half.x, abs(offset.y) - half.y) - mark_half
		f.melt = (1 - smooth((gap + 8) / reach)) * clamp01(grown * 2)
		f.p = pg.home + offset * (1 - 0.4 * f.melt)
		kick += 0.048 * f.melt * (1 - f.melt)
		if f.melt <= 0 do draw_flight(i, f, f.alpha)
	}
	return
}

@(private = "file")
tuck_pieces :: proc(t: f32, flights: []Flight, arrivals: []f32, mark_half, turns, tuck: f32) {
	for f, i in flights {
		if f.visible do draw_flight(i, f, f.alpha)
	}
	for arrive, i in arrivals {
		e := t - arrive
		if e < 0 || e >= tuck do continue
		at, inward := contact(i, t, mark_half, turns)
		scale := end_scale(i, .Tuck, mark_half)
		h := piece_half(i) * scale
		depth := (max(h.x, h.y) + 4) * bezier(EASE_IN, e / tuck)
		draw_flight(i, Flight{p = at + inward * depth, scale = scale * lerp(1, 0.7, e / tuck)}, 1)
	}
}

@(private = "file")
light_pieces :: proc(t: f32, flights: []Flight, starts, arrivals: []f32, rim, turns, lead: f32) {
	for f, i in flights {
		if !f.visible do continue
		m := smooth((t - arrivals[i] + lead) / lead)
		if m < 1 {
			g := f
			g.scale *= lerp(1, 0.5, m)
			draw_flight(i, g, f.alpha * (1 - smooth(m / 0.8)))
		}
		if m > 0 do mote(i, t, f.p, m, starts[i], arrivals[i], rim, turns)
	}
	FADE :: 0.2
	for arrive, i in arrivals {
		e := t - arrive
		if e < 0 || e > FADE do continue
		at, _ := contact(i, t, rim, turns)
		mote(i, t, at, 1 - e / FADE, starts[i], arrive, rim, turns)
	}
}

@(private = "file")
mote :: proc(i: int, t: f32, p: [2]f32, m, start, arrive, rim, turns: f32) {
	TRAIL :: 80
	tint := piece_tint(i)
	s := math.sqrt(piece_bite(i))
	core := lerp(1.8, 3.6, s)
	for j in 1 ..= TRAIL {
		tj := t - f32(j) * 0.0018
		if tj <= start || tj >= arrive do continue
		q := flight_at(i, tj, ease(tj, start, arrive - start, FLIGHT), rim, turns)
		fall := 1 - f32(j) / (TRAIL + 1)
		circle(q.x, q.y, core * lerp(0.15, 0.8, fall), fade(tint, 0.12 * m * fall))
	}
	g := lerp(10, 28, s) * m
	glow(p.x, p.y, g, g, g * 0.7, fade(tint, 0.45 * m * piece_glow(i)))
	circle(p.x, p.y, core * m, mix(tint, WHITE, 0.6))
}

@(private = "file")
bead_pieces :: proc(t: f32, flights: []Flight, arrivals: []f32, rim, turns, lead: f32) {
	for f, i in flights {
		if !f.visible do continue
		m := smooth((t - arrivals[i] + lead) / lead)
		if m < 1 {
			g := f
			g.scale *= 1 - 0.85 * m
			draw_flight(i, g, f.alpha * (1 - smooth((m - 0.2) / 0.5)))
		}
		if m > 0 do bead(i, f.p, smooth(m / 0.7) * f.alpha)
	}
	SINK :: 0.16
	for arrive, i in arrivals {
		e := t - arrive
		if e < 0 || e > SINK do continue
		at, inward := contact(i, t, rim, turns)
		bead(i, at + inward * bead_radius(i) * 2.5 * bezier(EASE_IN, e / SINK), 1)
	}
}

@(private = "file")
bead_radius :: proc(i: int) -> f32 {
	return lerp(3, 7.5, math.sqrt(piece_bite(i)))
}

@(private = "file")
bead :: proc(i: int, p: [2]f32, k: f32) {
	if k <= 0 do return
	tint := piece_tint(i)
	r := bead_radius(i) * k
	glow(p.x, p.y, r * 3, r * 3, r * 1.8, fade(tint, 0.3 * k * piece_glow(i)))
	circle(p.x, p.y, r, tint)
	circle(p.x - r * 0.3, p.y - r * 0.32, r * 0.38, fade(WHITE, 0.45))
}

@(private = "file")
piece_half :: proc(i: int) -> [2]f32 {
	return i < 12 ? HERO_HALF[i] : SMALL_HALF[(i - 12) % 12]
}

@(private = "file")
piece_mass :: proc(i: int) -> f32 {
	half := piece_half(i)
	return math.pow(half.x * half.y, 0.75)
}

@(private = "file")
piece_bite :: proc(i: int) -> f32 {
	return piece_mass(i) / piece_mass(3)
}

@(private = "file")
piece_tint :: proc(i: int) -> Color {
	return i < 12 ? HERO_TINTS[i] : TINTS[i % len(TINTS)]
}

@(private = "file")
piece_glow :: proc(i: int) -> f32 {
	return piece_tint(i) == INK ? 0.4 : 1
}

@(private = "file")
draw_gulp :: proc(i: int, u, shown, turns: f32) {
	spot := pg.spots[i]
	angle := math.atan2((spot.y - pg.home.y) * SPIRAL_SQUASH, spot.x - pg.home.x) + turns * math.TAU
	dir := [2]f32{math.cos(angle), math.sin(angle) / SPIRAL_SQUASH}
	edge := dir / max(abs(dir.x), abs(dir.y))
	p := pg.home + edge * shown * lerp(1, 0.62, bezier(EASE_IN_OUT, u))
	bite := piece_bite(i)
	r := shown * lerp(0.14, 0.4, bite)

	push_alpha(1 - smooth((u - 0.45) / 0.4))
	circle(p.x, p.y, r, LOGO_BG)
	pop_alpha()
	if bite < 0.45 do return

	tint := piece_tint(i)
	fading := (1 - u) * (1 - u)
	glow(p.x, p.y, r * 2.2, r * 2.2, r * 1.8, fade(tint, 0.55 * fading))
	circle(p.x, p.y, r * 0.3, fade(tint, 0.85 * fading))
	s := shown + 38 * bezier(EASE_OUT, u)
	stroke({pg.home.x - s, pg.home.y - s, s * 2, s * 2}, s * 2 * MARK_ROUND, 1.5, fade(tint, 0.5 * (1 - u)))
}

@(private = "file")
draw_flight :: proc(i: int, f: Flight, alpha: f32) {
	if alpha <= 0 do return
	push_alpha(alpha)
	push_camera(f.p.x, f.p.y, f.scale)
	piece(i, f.p.x, f.p.y)
	pop_camera()
	pop_alpha()
}

@(private = "file")
draw_absorbing :: proc(i: int, f: Flight, mark_half: f32) {
	m := f.melt
	solid := f.alpha * (1 - smooth((m - 0.2) / 0.4))
	if solid > 0 do draw_flight(i, f, solid)

	offset := f.p - pg.home
	box := max(abs(offset.x), abs(offset.y))
	edge := box - mark_half
	half := piece_half(i) * f.scale
	collapse := smooth((m - 0.45) / 0.55)
	blob := min(min(half.x, half.y), 11) * (1 - 0.5 * smooth((m - 0.7) / 0.3))
	w, h := lerp(half.x, blob, collapse), lerp(half.y, blob, collapse)
	push_alpha(f.alpha * smooth(m / 0.4) * smooth((edge + 6) / 10))

	neck := smooth((m - 0.5) / 0.3)
	reach := clamp01(1 - mark_half * 0.92 / max(box, 1))
	if neck > 0 && reach > 0 {
		for j in 1 ..= 22 {
			u := f32(j) / 22
			c := f.p - offset * (u * reach)
			taper := u < 0.6 ? lerp(1, 0.4, u / 0.6) : lerp(0.4, 0.85, (u - 0.6) / 0.4)
			circle(c.x, c.y, blob * taper * neck, LOGO_BG)
		}
	}
	rrect({f.p.x - w, f.p.y - h, w * 2, h * 2}, lerp(min(7, min(w, h)), min(w, h), collapse), LOGO_BG)
	pop_alpha()
}

@(private = "file")
spiral_waves :: proc() -> (waves: [len(SPOTS)]f32) {
	order: [len(SPOTS)]f32
	for spot, i in pg.spots {
		d := [2]f32{spot.x - pg.home.x, (spot.y - pg.home.y) * SPIRAL_SQUASH}
		reach := math.sqrt(d.x * d.x + d.y * d.y) / pg.reach
		phase := -math.atan2(d.y, d.x) / math.TAU - SPIRAL_ARM_TURNS * reach
		order[i] = reach + (phase - math.floor(phase)) / SPIRAL_ARM_TURNS
	}
	for value, i in order {
		rank: f32
		for other in order do if other < value do rank += 1
		waves[i] = math.pow(rank / f32(len(SPOTS) - 1), 0.75)
	}
	return
}

@(private = "file")
piece :: proc(i: int, cx, cy: f32) {
	if i >= 12 {
		small_piece(i, cx, cy)
		return
	}
	switch i {
	case 0:
		b := Rect{cx - 56, cy - 19, 112, 38}
		shadow(b, 19, {0, 6}, 18, fade(BLUE, 0.35))
		rrect(b, 19, BLUE)
		text_mid(cx, cy + 5, "Publish", 13, WHITE, weight = .Semibold)
	case 1:
		b := Rect{cx - 27, cy - 15, 54, 30}
		rrect(b, 15, GREEN)
		circle(cx + 12, cy, 12, WHITE)
	case 2:
		colors := [3]Color{AMBER, SKY, CORAL}
		for c, j in colors {
			x := cx - 26 + f32(j) * 24
			circle(x, cy, 18, BG)
			circle(x, cy, 16, c)
		}
	case 3:
		b := Rect{cx - 80, cy - 34, 160, 68}
		rrect(b, 12, RAISED)
		stroke(b, 12, 1, LINE)
		text(b.x + 14, b.y + 26, "Make it yours", 14, INK, weight = .Semibold)
		bar(b.x + 14, b.y + 38, 120, 6, fade(WHITE, 0.16))
		bar(b.x + 14, b.y + 50, 84, 6, fade(WHITE, 0.16))
	case 4:
		colors := [5]Color{RED, AMBER, GREEN, BLUE, ROSE}
		b := Rect{cx - 70, cy - 16, 140, 32}
		rrect(b, 16, RAISED)
		for c, j in colors do circle(b.x + 18 + f32(j) * 26, cy, 9, c)
	case 5:
		bar(cx - 75, cy - 3, 150, 6, fade(WHITE, 0.14))
		bar(cx - 75, cy - 3, 96, 6, BLUE)
		circle(cx + 21, cy, 10, WHITE)
	case 6:
		rrect({cx - 70, cy - 10, 20, 20}, 6, BLUE)
		check(cx - 60, cy, 6)
		text(cx - 40, cy + 5, "Remember me", 13, INK)
	case 7:
		b := Rect{cx - 56, cy - 42, 112, 84}
		gradient(b, 12, 150, AMBER, CORAL)
		circle(b.x + 30, b.y + 28, 10, fade(WHITE, 0.85))
		rrect({b.x + 12, b.y + 56, 88, 16}, 8, fade(WHITE, 0.45))
	case 8:
		b := Rect{cx - 36, cy - 36, 72, 72}
		rrect(b, 14, INK)
		text_mid(cx, cy + 12, "Aa", 30, DARK, weight = .Semibold)
	case 9:
		b := Rect{cx - 64, cy - 20, 128, 40}
		rrect(b, 20, WHITE)
		circle(b.x + 20, cy, 11, AGENT)
		text(b.x + 38, cy + 5, "Love this", 13, DARK, weight = .Medium)
	case 10:
		b := Rect{cx - 82, cy - 17, 164, 34}
		rrect(b, 10, PANEL)
		stroke(b, 10, 1, LINE)
		circle(b.x + 18, cy, 6, MUTED)
		circle(b.x + 18, cy, 4, PANEL)
		text(b.x + 32, cy + 5, "Search screens", 12, FAINT)
	case 11:
		b := Rect{cx - 52, cy - 15, 104, 30}
		rrect(b, 15, RAISED)
		rrect({b.x + 4, b.y + 4, 48, 22}, 11, fade(WHITE, 0.12))
		text_mid(b.x + 28, cy + 4, "Light", 11, INK, weight = .Medium)
		text_mid(b.x + 78, cy + 4, "Dark", 11, MUTED, weight = .Medium)
	}
}

@(private = "file")
small_piece :: proc(i: int, cx, cy: f32) {
	tint := TINTS[i % len(TINTS)]
	switch (i - 12) % 12 {
	case 0:
		circle(cx, cy, 14, RAISED)
		circle(cx, cy, 12, tint)
		circle(cx, cy - 3, 4, fade(WHITE, 0.9))
		rrect({cx - 6, cy + 3, 12, 5}, 2.5, fade(WHITE, 0.9))
	case 1:
		rrect({cx - 23, cy - 11, 46, 22}, 11, fade(tint, 0.2))
		text_mid(cx, cy + 4, "New", 11, tint, weight = .Semibold)
	case 2:
		rrect({cx - 13, cy - 13, 26, 26}, 7, tint)
	case 3:
		circle(cx, cy, 10, tint)
		circle(cx, cy, 8, BG)
		circle(cx, cy, 5, tint)
	case 4:
		b := Rect{cx - 30, cy - 13, 60, 26}
		rrect(b, 8, RAISED)
		stroke(b, 8, 1, LINE)
		text_mid(cx, cy + 4, "Share", 11, INK, weight = .Medium)
	case 5:
		bar(cx - 28, cy - 7, 56, 5, fade(WHITE, 0.2))
		bar(cx - 28, cy + 2, 36, 5, fade(WHITE, 0.12))
	case 6:
		rrect({cx - 17, cy - 10, 34, 20}, 10, LINE)
		circle(cx - 7, cy, 7.5, MUTED)
	case 7:
		circle(cx, cy, 11, tint)
		text_mid(cx, cy + 4, "3", 11, WHITE, weight = .Bold)
	case 8:
		b := Rect{cx - 22, cy - 17, 44, 34}
		gradient(b, 7, 150, tint, fade(tint, 0.45))
		circle(b.x + 12, b.y + 11, 4, fade(WHITE, 0.85))
	case 9:
		rrect({cx - 24, cy - 8, 16, 16}, 4, tint)
		check(cx - 16, cy, 5)
		bar(cx - 2, cy - 2.5, 26, 5, fade(WHITE, 0.18))
	case 10:
		bar(cx - 32, cy - 2, 64, 4, fade(WHITE, 0.14))
		bar(cx - 32, cy - 2, 38, 4, tint)
		circle(cx + 6, cy, 6.5, WHITE)
	case 11:
		b := Rect{cx - 42, cy - 13, 84, 26}
		rrect(b, 7, PANEL)
		stroke(b, 7, 1, LINE)
		text(b.x + 10, cy + 4, "Email", 11, FAINT)
	}
}

@(private = "file")
check :: proc(cx, cy, size: f32) {
	points := [3][2]f32 {
		{cx - size * 0.6, cy},
		{cx - size * 0.15, cy + size * 0.5},
		{cx + size * 0.65, cy - size * 0.5},
	}
	pen_line(points[:], 1.8, WHITE)
}
