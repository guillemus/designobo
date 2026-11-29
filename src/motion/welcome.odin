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
HERO_COUNT :: 12

@(private = "file")
SMALL_KINDS :: 12

@(private = "file")
HERO_TINTS := [HERO_COUNT]Color {
	BLUE,
	GREEN,
	CORAL,
	INK,
	AMBER,
	BLUE,
	BLUE,
	ROSE,
	INK,
	AGENT,
	SKY,
	INK,
}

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
WORD_BASELINE :: f32(10)

@(private = "file")
PAGE_ZOOM :: 1.2

@(private = "file")
MARK_SIZE :: f32(96)

@(private = "file")
RING_SPREAD :: f32(38)

@(private = "file")
HERO_HALF := [HERO_COUNT][2]f32 {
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
SMALL_HALF := [SMALL_KINDS][2]f32 {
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
	position:           [2]f32,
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
page: Page

Absorb :: enum {
	Goo,
	Tuck,
	Light,
	Bead,
}

welcome_c :: proc(t: f32) {
	welcome(t, .Goo)
}

welcome_d :: proc(t: f32) {
	welcome(t, .Tuck)
}

welcome_e :: proc(t: f32) {
	welcome(t, .Light)
}

welcome_f :: proc(t: f32) {
	welcome(t, .Bead)
}

welcome_g :: proc(t: f32) {
	HOVER_LEAD :: 0.8

	tap_at := tune("tap.at", TAP_AT)
	since_tap := t - tap_at
	hover := clamp01((since_tap + HOVER_LEAD) / HOVER_S)
	welcome(since_tap, .Bead, true, t, hover)
}

welcome_tap :: proc(since, clock, hover: f32) {
	welcome(since, .Bead, true, clock, hover)
}

welcome_orb_hit :: proc(x, y: f32) -> bool {
	if page.zoom <= 0 {
		return false
	}

	offset := [2]f32{x, y} / page.zoom - page.home
	return offset.x * offset.x + offset.y * offset.y <= ORB_REACH * ORB_REACH
}

Lockup :: struct {
	mark:      [2]f32,
	mark_size: f32,
	word:      [2]f32,
	word_size: f32,
}

welcome_lockup :: proc() -> Lockup {
	zoom := page_layout(tune("page.zoom", PAGE_ZOOM))
	word_width := measure(WORD, TEXT_HEADING, weight = HEADING_WEIGHT)
	lockup_width := LOCK_MARK + LOCK_GAP + word_width
	mark_x := page.size.x / 2 - lockup_width / 2 + LOCK_MARK / 2
	word_x := mark_x + LOCK_MARK / 2 + LOCK_GAP

	lockup := Lockup {
		mark      = [2]f32{mark_x, page.home.y} * zoom,
		mark_size = LOCK_MARK * zoom,
		word      = [2]f32{word_x, page.home.y + WORD_BASELINE} * zoom,
		word_size = TEXT_HEADING * zoom,
	}
	return lockup
}

welcome :: proc(t: f32, style: Absorb, tapped := false, clock: f32 = 0, hover: f32 = 0) {
	beats: Beats
	pieces_in := beat(&beats, "pieces.in", 0.15)
	pieces_stagger := tune("pieces.stagger", 0.014)
	fly_at := beat(&beats, "fly.after", 1.35)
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
	beats.time = fly_at + fly_spread + fly_last
	ring_at := beats.time
	lock_at := beat(&beats, "lockup.after", 0.55)
	lock_duration := tune("lockup.duration", 0.8)
	wave := tune("tap.wave", 1.1)

	zoom := page_layout(tune("page.zoom", PAGE_ZOOM))
	push_camera(0, 0, zoom)
	defer pop_camera()

	page.round = style == .Bead
	home := page.home
	center_x := page.size.x / 2

	waves := spiral_waves()
	starts, arrivals: [len(SPOTS)]f32
	eaten_mass: f32
	total_mass: f32
	first_arrival := max(f32)
	for _, i in SPOTS {
		starts[i] = fly_at + waves[i] * fly_spread
		arrivals[i] = starts[i] + lerp(fly_duration, fly_last, waves[i])
		first_arrival = min(first_arrival, arrivals[i])

		mass := piece_mass(i)
		total_mass += mass
		eaten_mass += mass * spring(t, arrivals[i], 0.42, 0.4)
	}

	grown := spring(t, mark_at, 0.7, mark_bounce)
	if tapped {
		grown = spring(t, first_arrival - 0.02, 0.4, mark_bounce)
		grow_from = tune("tap.grow.from", 0.14)
	}

	tap_glow: f32 = 0
	if tapped {
		tap_glow = 0.6 * pulse(t, 0, 1.2)
	}
	aura := 0.4 + 0.8 * clamp01(grown) + tap_glow
	backdrop(page.size.x, page.size.y, aura)

	wave_reach: f32
	for spot in page.spots {
		wave_reach = max(wave_reach, linalg.length(spot - home))
	}
	wave_reach *= 1.05
	if tapped {
		seed(t, clock, hover, wave, wave_reach)
	}

	full_scale := lerp(grow_from, grow_peak, eaten_mass / total_mass)
	settle := spring(t, ring_at, 0.6, 0.25)
	mark_scale := max(grown, 0) * lerp(full_scale, 1, settle)
	mark_half := MARK_SIZE / 2 * mark_scale
	rim := mark_half
	if style == .Goo {
		rim = 0
	}

	flights: [len(SPOTS)]Flight
	for _, i in SPOTS {
		appear_at := pieces_in + f32(i) * pieces_stagger
		if tapped {
			distance := linalg.length(page.spots[i] - home)
			appear_at = wave * (1 - math.sqrt(1 - distance / wave_reach))
		}

		appear := spring(t, appear_at, 0.6, 0.2)
		if appear <= 0 {
			continue
		}

		flown := ease(t, starts[i], arrivals[i] - starts[i], FLIGHT)
		if flown >= 1 {
			continue
		}

		start_scale := lerp(0.8, 1, appear)
		flights[i] = Flight {
			position = flight_at(i, t, flown, rim, turns),
			scale    = lerp(start_scale, end_scale(i, style, mark_half), flown),
			alpha    = clamp01(appear * 1.5),
			visible  = true,
		}
	}

	kick: f32
	flash: f32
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

	for arrival, i in arrivals {
		since := t - arrival
		if since < 0 || since > gulp_time {
			continue
		}

		bite := piece_bite(i) * smooth(since / 0.05) * (1 - smooth(since / gulp_time))
		kick += gulp_kick * bite
		flash += bite
	}
	kick = min(kick, 0.32)
	flash = clamp01(flash)

	stretch: [2]f32
	shift: [2]f32
	if style == .Bead {
		wobble := tune("bead.wobble", 0.3)
		for arrival, i in arrivals {
			since := t - arrival
			if since < 0 || since > 0.6 {
				continue
			}

			size_weight := lerp(0.45, 1, math.sqrt(piece_bite(i)))
			jiggle := -math.exp(-8 * since) * math.sin(28 * since) * wobble * size_weight
			dir, _ := flight_dir(i, t, 1, turns)
			unit_dir := norm(dir)
			squash := [2]f32 {
				unit_dir.x * unit_dir.x - 0.5 * unit_dir.y * unit_dir.y,
				unit_dir.y * unit_dir.y - 0.5 * unit_dir.x * unit_dir.x,
			}
			stretch += squash * jiggle
			shift += unit_dir * jiggle * 0.4
		}
		stretch = {clamp(stretch.x, -0.12, 0.2), clamp(stretch.y, -0.12, 0.2)}
	}

	word_width := measure(WORD, TEXT_HEADING, weight = HEADING_WEIGHT)
	lock_progress := ease(t, lock_at, lock_duration, EASE_IN_OUT)
	mark_size := lerp(MARK_SIZE, LOCK_MARK, lock_progress)
	lockup_width := LOCK_MARK + LOCK_GAP + word_width
	mark_x := lerp(center_x, center_x - lockup_width / 2 + LOCK_MARK / 2, lock_progress)

	ring_progress := progress(t, ring_at, 0.9)
	if ring_progress > 0 && ring_progress < 1 {
		ring_ease := bezier(EASE_OUT, ring_progress)
		ring_radius := lerp(50, 210, ring_ease)
		ring_rect := Rect {
			mark_x - ring_radius,
			home.y - ring_radius,
			ring_radius * 2,
			ring_radius * 2,
		}
		stroke(
			ring_rect,
			corner(ring_radius, ring_ease),
			1.5,
			fade(WHITE, 0.3 * (1 - ring_progress)),
		)
		glow(mark_x, home.y, 160, 160, 120, fade(WHITE, 0.14 * pulse(t, ring_at, 0.5)))
	}

	mark_zoom := mark_scale + kick
	shown := mark_size / 2 * mark_zoom
	mark_center := [2]f32{mark_x, home.y} + shift * shown
	tile_half := shown * (1 + stretch)
	mark_alpha := clamp01(grown * 2)
	if grown > 0 {
		push_alpha(mark_alpha)
		glow(mark_x, home.y, shown * 3, shown * 3, shown * 1.5, fade(WHITE, 0.14 * flash))
		if style == .Goo {
			push_camera(mark_x, home.y, mark_zoom)
			mark_tile(mark_x, home.y, mark_size)
			pop_camera()
		} else {
			tile(mark_center, tile_half, mark_zoom)
		}
		pop_alpha()
	}

	if style == .Goo {
		for flight, i in flights {
			if flight.visible && flight.melt > 0 {
				draw_absorbing(i, flight, mark_half)
			}
		}
	}

	if grown > 0 {
		push_alpha(mark_alpha)
		if style == .Goo {
			for arrival, i in arrivals {
				since := t - arrival
				if since >= 0 && since <= gulp_time {
					draw_gulp(i, since / gulp_time, shown, turns)
				}
			}
		} else {
			light := tune("absorb.light", 1)
			impacts(t, arrivals[:], mark_center, tile_half, turns, gulp_time, light)
		}

		push_camera(mark_center.x, mark_center.y, mark_zoom)
		logo(mark_center.x, mark_center.y, mark_size * MARK_LOGO)
		pop_camera()

		tile_rect := Rect {
			mark_center.x - tile_half.x,
			mark_center.y - tile_half.y,
			tile_half.x * 2,
			tile_half.y * 2,
		}
		tile_radius := min(tile_half.x, tile_half.y) * 2 * MARK_ROUND
		rrect(tile_rect, tile_radius, fade(WHITE, 0.08 * flash))
		pop_alpha()
	}

	reveal := ease(t, lock_at + 0.18, 0.75, EASE_OUT)
	if reveal > 0 {
		word_x := mark_x + LOCK_MARK / 2 + LOCK_GAP
		push_clip({word_x - 4, 0, (word_width + 12) * reveal, page.size.y})
		text(
			word_x - 12 * (1 - reveal),
			home.y + WORD_BASELINE,
			WORD,
			TEXT_HEADING,
			INK,
			weight = HEADING_WEIGHT,
		)
		pop_clip()
	}
}

@(private = "file")
seed :: proc(t, clock, hover, wave, reach: f32) {
	PERIOD :: 3.0
	PULSE_AT :: 0.5
	ORB_RADIUS :: 10

	home := page.home
	hover := smooth(hover)

	if t < 0.3 {
		idle := (1 - smooth(t / 0.15)) * (1 + 0.4 * hover)
		for ring_index in 0 ..< 2 {
			phase := (clock - PULSE_AT) / PERIOD - f32(ring_index) * 0.5
			if phase < 0 {
				continue
			}

			cycle := phase - math.floor(phase)
			diameter := lerp(ORB_RADIUS * 2, ORB_RADIUS * 24, bezier(EASE_OUT, cycle))
			alpha := 0.26 * (1 - cycle) * (1 - cycle) * smooth(cycle / 0.1) * idle
			glow(home.x, home.y, diameter, diameter, diameter * 0.4, fade(BLUE, alpha))
		}
	}

	if t >= 0 && t < wave {
		wave_progress := t / wave
		ring_radius := reach * (1 - (1 - wave_progress) * (1 - wave_progress))
		ring_rect := Rect {
			home.x - ring_radius,
			home.y - ring_radius,
			ring_radius * 2,
			ring_radius * 2,
		}
		stroke(ring_rect, ring_radius, 1.5, fade(BLUE, 0.4 * (1 - wave_progress)))

		glow_size := lerp(40, 260, bezier(EASE_OUT, wave_progress))
		glow(
			home.x,
			home.y,
			glow_size,
			glow_size,
			glow_size * 0.6,
			fade(BLUE, 0.22 * pulse(t, 0, 0.7)),
		)
	}

	if t >= 0.2 {
		return
	}

	breathe := 0.5 + 0.5 * math.sin(clock * math.TAU / PERIOD)
	press := 1 + 0.5 * pulse(t, 0, 0.12) - smooth(t / 0.2)
	if t < 0 {
		press = 1 + 0.05 * breathe
	}

	if press > 0 {
		orb_radius := ORB_RADIUS * press * lerp(1, 1.4, hover)
		orb(home, orb_radius, clock, clamp01(breathe + 0.6 * hover))
	}
}

@(private = "file")
orb :: proc(center: [2]f32, r, t, breathe: f32) {
	light := color_mix(BLUE, WHITE, 0.55)
	glow(center.x, center.y, r * 7, r * 7, r * 3.2, fade(BLUE, lerp(0.3, 0.45, breathe)))
	glow(center.x, center.y, r * 3, r * 3, r * 1.2, fade(light, lerp(0.2, 0.32, breathe)))
	circle(center.x, center.y, r, color_mix(BLUE, BLACK, 0.18))

	push_clip({center.x - r, center.y - r, r * 2, r * 2}, r)
	spin := t * 0.8
	highlight := center + [2]f32{-0.3 + 0.08 * math.cos(spin), -0.36 + 0.08 * math.sin(spin)} * r
	glow(center.x + r * 0.1, center.y + r * 0.15, r * 2.4, r * 2.4, r * 0.9, fade(BLUE, 0.9))
	glow(highlight.x, highlight.y, r * 1.5, r * 1.5, r * 0.9, fade(light, 0.85))
	glow(
		center.x + r * 0.45,
		center.y + r * 0.55,
		r * 1.2,
		r * 1.2,
		r * 0.7,
		fade(color_mix(BLUE, WHITE, 0.3), 0.35),
	)
	glow(highlight.x, highlight.y, r * 0.6, r * 0.6, r * 0.35, fade(WHITE, 0.75))
	pop_clip()

	stroke({center.x - r, center.y - r, r * 2, r * 2}, r, 0.75, fade(light, 0.35))
}

@(private = "file")
page_layout :: proc(zoom_max: f32) -> f32 {
	MIN_ZOOM :: 0.1

	fit := min(view.w / DESIGN.x, view.h / DESIGN.y)
	zoom := clamp(fit, MIN_ZOOM, max(zoom_max, MIN_ZOOM))
	page.size = [2]f32{view.w, view.h} / zoom

	stretch := page.size / DESIGN
	center := page.size / 2
	page.home = center + (HOME - DESIGN / 2)
	page.reach = SPIRAL_REACH * (stretch.x + stretch.y) / 2
	for spot, i in SPOTS {
		page.spots[i] = center + (spot - DESIGN / 2) * stretch
	}
	page.zoom = zoom

	return zoom
}

@(private = "file")
norm :: proc(v: [2]f32) -> [2]f32 {
	length := math.sqrt(v.x * v.x + v.y * v.y)
	if length > 0 {
		return v / length
	}

	return {}
}

@(private = "file")
flight_dir :: proc(piece_index: int, t, flown, turns: f32) -> (direction: [2]f32, distance: f32) {
	wobble_seed := f32(piece_index)
	bob := [2]f32 {
		math.sin(t * 1.3 + wobble_seed * 1.7) * 6,
		math.cos(t * 1.1 + wobble_seed * 2.3) * 6,
	}
	spot := page.spots[piece_index] + bob
	offset := [2]f32{spot.x - page.home.x, (spot.y - page.home.y) * SPIRAL_SQUASH}
	angle := math.atan2(offset.y, offset.x) + turns * math.TAU * math.pow(flown, 1.55)

	squash: f32 = SPIRAL_SQUASH
	if page.round {
		squash = lerp(SPIRAL_SQUASH, 1, smooth(flown))
	}

	direction = {math.cos(angle), math.sin(angle) / squash}
	distance = math.sqrt(offset.x * offset.x + offset.y * offset.y)
	return direction, distance
}

@(private = "file")
flight_at :: proc(piece_index: int, t, flown, rim, turns: f32) -> [2]f32 {
	dir, distance := flight_dir(piece_index, t, flown, turns)
	end := rim_at(dir, rim)
	travel := end + (distance - end) * math.pow(1 - flown, 0.85)
	return page.home + dir * travel
}

@(private = "file")
contact :: proc(piece_index: int, t, rim, turns: f32) -> (at, inward: [2]f32) {
	dir, _ := flight_dir(piece_index, t, 1, turns)
	at = page.home + dir * rim_at(dir, rim)
	inward = -norm(dir)
	return at, inward
}

@(private = "file")
rim_at :: proc(dir: [2]f32, rim: f32) -> f32 {
	if page.round {
		return rim
	}

	return rim / max(abs(dir.x), abs(dir.y))
}

@(private = "file")
corner :: proc(radius, roundness: f32) -> f32 {
	square_corner := radius * 2 * MARK_ROUND
	if page.round {
		return lerp(square_corner, radius, roundness)
	}

	return square_corner
}

@(private = "file")
end_scale :: proc(piece_index: int, style: Absorb, mark_half: f32) -> f32 {
	MAX_END_SCALE :: 0.2

	if style != .Tuck {
		return MAX_END_SCALE
	}

	half := piece_half(piece_index)
	return min(MAX_END_SCALE, 0.8 * max(mark_half, 8) / max(half.x, half.y))
}

@(private = "file")
tile :: proc(center, half: [2]f32, zoom: f32) {
	radius := min(half.x, half.y) * 2 * MARK_ROUND
	tile_rect := Rect{center.x - half.x, center.y - half.y, half.x * 2, half.y * 2}
	size := half.x + half.y

	shadow(tile_rect, radius, {0, size * 0.1}, size * 0.36, fade(BLACK, 0.4))
	rrect(tile_rect, radius, LOGO_BG)
	stroke(tile_rect, radius, zoom, fade(WHITE, 0.14))
}

@(private = "file")
impacts :: proc(t: f32, arrivals: []f32, center, half: [2]f32, turns, ring_time, light: f32) {
	LIGHT_TIME :: 0.6

	box := Rect{center.x - half.x, center.y - half.y, half.x * 2, half.y * 2}
	radius := min(half.x, half.y) * 2 * MARK_ROUND

	push_clip(box, radius)
	for arrival, i in arrivals {
		since := t - arrival
		if since < 0 || since > LIGHT_TIME {
			continue
		}

		light_progress := since / LIGHT_TIME
		dir, _ := flight_dir(i, t, 1, turns)
		edge_scale := max(abs(dir.x) / half.x, abs(dir.y) / half.y)
		hit := center + dir / edge_scale
		bite_size := math.sqrt(piece_bite(i))
		glow_size := min(half.x, half.y) * lerp(0.6, 1.1, bite_size)
		alpha :=
			light *
			smooth(since / 0.04) *
			(1 - light_progress) *
			(1 - light_progress) *
			lerp(0.12, 0.35, bite_size) *
			piece_glow(i)
		glow(hit.x, hit.y, glow_size, glow_size, glow_size * 0.5, fade(piece_tint(i), alpha))
	}
	pop_clip()

	for arrival, i in arrivals {
		since := t - arrival
		if since < 0 || since > ring_time || piece_bite(i) < 0.6 {
			continue
		}

		ring_progress := since / ring_time
		ring_ease := bezier(EASE_OUT, ring_progress)
		spread := RING_SPREAD * ring_ease
		ring_rect := Rect{box.x - spread, box.y - spread, box.w + 2 * spread, box.h + 2 * spread}
		ring_corner := corner(min(half.x, half.y) + spread, ring_ease)
		ring_color := fade(piece_tint(i), 0.4 * (1 - ring_progress) * piece_glow(i))
		stroke(ring_rect, ring_corner, 1.2, ring_color)
	}
}

@(private = "file")
goo_pieces :: proc(flights: []Flight, mark_half, grown, reach: f32) -> f32 {
	kick: f32
	for &flight, i in flights {
		if !flight.visible {
			continue
		}

		half := piece_half(i) * flight.scale
		offset := flight.position - page.home
		gap := max(abs(offset.x) - half.x, abs(offset.y) - half.y) - mark_half
		flight.melt = (1 - smooth((gap + 8) / reach)) * clamp01(grown * 2)
		flight.position = page.home + offset * (1 - 0.4 * flight.melt)
		kick += 0.048 * flight.melt * (1 - flight.melt)

		if flight.melt <= 0 {
			draw_flight(i, flight, flight.alpha)
		}
	}

	return kick
}

@(private = "file")
tuck_pieces :: proc(t: f32, flights: []Flight, arrivals: []f32, mark_half, turns, tuck: f32) {
	for flight, i in flights {
		if flight.visible {
			draw_flight(i, flight, flight.alpha)
		}
	}

	for arrival, i in arrivals {
		since := t - arrival
		if since < 0 || since >= tuck {
			continue
		}

		at, inward := contact(i, t, mark_half, turns)
		scale := end_scale(i, .Tuck, mark_half)
		half := piece_half(i) * scale
		tuck_progress := since / tuck
		depth := (max(half.x, half.y) + 4) * bezier(EASE_IN, tuck_progress)

		tucked := Flight {
			position = at + inward * depth,
			scale    = scale * lerp(1, 0.7, tuck_progress),
		}
		draw_flight(i, tucked, 1)
	}
}

@(private = "file")
light_pieces :: proc(t: f32, flights: []Flight, starts, arrivals: []f32, rim, turns, lead: f32) {
	FADE :: 0.2

	for flight, i in flights {
		if !flight.visible {
			continue
		}

		lit := smooth((t - arrivals[i] + lead) / lead)
		if lit < 1 {
			shrunk := flight
			shrunk.scale *= lerp(1, 0.5, lit)
			draw_flight(i, shrunk, flight.alpha * (1 - smooth(lit / 0.8)))
		}
		if lit > 0 {
			mote(i, t, flight.position, lit, starts[i], arrivals[i], rim, turns)
		}
	}

	for arrival, i in arrivals {
		since := t - arrival
		if since < 0 || since > FADE {
			continue
		}

		at, _ := contact(i, t, rim, turns)
		mote(i, t, at, 1 - since / FADE, starts[i], arrival, rim, turns)
	}
}

@(private = "file")
mote :: proc(piece_index: int, t: f32, position: [2]f32, amount, start, arrive, rim, turns: f32) {
	TRAIL :: 80

	tint := piece_tint(piece_index)
	bite_size := math.sqrt(piece_bite(piece_index))
	core_radius := lerp(1.8, 3.6, bite_size)

	for step in 1 ..= TRAIL {
		trail_time := t - f32(step) * 0.0018
		if trail_time <= start || trail_time >= arrive {
			continue
		}

		trail_flown := ease(trail_time, start, arrive - start, FLIGHT)
		trail_point := flight_at(piece_index, trail_time, trail_flown, rim, turns)
		fall := 1 - f32(step) / (TRAIL + 1)
		circle(
			trail_point.x,
			trail_point.y,
			core_radius * lerp(0.15, 0.8, fall),
			fade(tint, 0.12 * amount * fall),
		)
	}

	glow_size := lerp(10, 28, bite_size) * amount
	glow_alpha := 0.45 * amount * piece_glow(piece_index)
	glow(position.x, position.y, glow_size, glow_size, glow_size * 0.7, fade(tint, glow_alpha))
	circle(position.x, position.y, core_radius * amount, color_mix(tint, WHITE, 0.6))
}

@(private = "file")
bead_pieces :: proc(t: f32, flights: []Flight, arrivals: []f32, rim, turns, lead: f32) {
	SINK :: 0.16

	for flight, i in flights {
		if !flight.visible {
			continue
		}

		beaded := smooth((t - arrivals[i] + lead) / lead)
		if beaded < 1 {
			shrunk := flight
			shrunk.scale *= 1 - 0.85 * beaded
			draw_flight(i, shrunk, flight.alpha * (1 - smooth((beaded - 0.2) / 0.5)))
		}
		if beaded > 0 {
			bead(i, flight.position, smooth(beaded / 0.7) * flight.alpha)
		}
	}

	for arrival, i in arrivals {
		since := t - arrival
		if since < 0 || since > SINK {
			continue
		}

		at, inward := contact(i, t, rim, turns)
		sunk := at + inward * bead_radius(i) * 2.5 * bezier(EASE_IN, since / SINK)
		bead(i, sunk, 1)
	}
}

@(private = "file")
bead_radius :: proc(piece_index: int) -> f32 {
	return lerp(3, 7.5, math.sqrt(piece_bite(piece_index)))
}

@(private = "file")
bead :: proc(piece_index: int, position: [2]f32, amount: f32) {
	if amount <= 0 {
		return
	}

	tint := piece_tint(piece_index)
	r := bead_radius(piece_index) * amount
	glow_alpha := 0.3 * amount * piece_glow(piece_index)
	glow(position.x, position.y, r * 3, r * 3, r * 1.8, fade(tint, glow_alpha))
	circle(position.x, position.y, r, tint)
	circle(position.x - r * 0.3, position.y - r * 0.32, r * 0.38, fade(WHITE, 0.45))
}

@(private = "file")
piece_half :: proc(piece_index: int) -> [2]f32 {
	if piece_index < HERO_COUNT {
		return HERO_HALF[piece_index]
	}

	return SMALL_HALF[(piece_index - HERO_COUNT) % SMALL_KINDS]
}

@(private = "file")
piece_mass :: proc(piece_index: int) -> f32 {
	half := piece_half(piece_index)
	return math.pow(half.x * half.y, 0.75)
}

@(private = "file")
piece_bite :: proc(piece_index: int) -> f32 {
	LARGEST_PIECE :: 3

	return piece_mass(piece_index) / piece_mass(LARGEST_PIECE)
}

@(private = "file")
piece_tint :: proc(piece_index: int) -> Color {
	if piece_index < HERO_COUNT {
		return HERO_TINTS[piece_index]
	}

	return TINTS[piece_index % len(TINTS)]
}

@(private = "file")
piece_glow :: proc(piece_index: int) -> f32 {
	if piece_tint(piece_index) == INK {
		return 0.4
	}

	return 1
}

@(private = "file")
draw_gulp :: proc(piece_index: int, gulped, shown, turns: f32) {
	spot := page.spots[piece_index]
	spot_angle := math.atan2((spot.y - page.home.y) * SPIRAL_SQUASH, spot.x - page.home.x)
	angle := spot_angle + turns * math.TAU
	dir := [2]f32{math.cos(angle), math.sin(angle) / SPIRAL_SQUASH}
	edge := dir / max(abs(dir.x), abs(dir.y))
	sink := lerp(1, 0.62, bezier(EASE_IN_OUT, gulped))
	bite_center := page.home + edge * shown * sink
	bite := piece_bite(piece_index)
	bite_radius := shown * lerp(0.14, 0.4, bite)

	push_alpha(1 - smooth((gulped - 0.45) / 0.4))
	circle(bite_center.x, bite_center.y, bite_radius, LOGO_BG)
	pop_alpha()

	if bite < 0.45 {
		return
	}

	tint := piece_tint(piece_index)
	fading := (1 - gulped) * (1 - gulped)
	glow_size := bite_radius * 2.2
	glow(
		bite_center.x,
		bite_center.y,
		glow_size,
		glow_size,
		bite_radius * 1.8,
		fade(tint, 0.55 * fading),
	)
	circle(bite_center.x, bite_center.y, bite_radius * 0.3, fade(tint, 0.85 * fading))

	ring_half := shown + RING_SPREAD * bezier(EASE_OUT, gulped)
	ring_rect := Rect {
		page.home.x - ring_half,
		page.home.y - ring_half,
		ring_half * 2,
		ring_half * 2,
	}
	stroke(ring_rect, ring_half * 2 * MARK_ROUND, 1.5, fade(tint, 0.5 * (1 - gulped)))
}

@(private = "file")
draw_flight :: proc(piece_index: int, flight: Flight, alpha: f32) {
	if alpha <= 0 {
		return
	}

	push_alpha(alpha)
	push_camera(flight.position.x, flight.position.y, flight.scale)
	piece(piece_index, flight.position.x, flight.position.y)
	pop_camera()
	pop_alpha()
}

@(private = "file")
draw_absorbing :: proc(piece_index: int, flight: Flight, mark_half: f32) {
	NECK_BEADS :: 22

	melt := flight.melt
	solid := flight.alpha * (1 - smooth((melt - 0.2) / 0.4))
	if solid > 0 {
		draw_flight(piece_index, flight, solid)
	}

	offset := flight.position - page.home
	box_distance := max(abs(offset.x), abs(offset.y))
	edge_gap := box_distance - mark_half
	piece_size_half := piece_half(piece_index) * flight.scale
	collapse := smooth((melt - 0.45) / 0.55)
	blob :=
		min(min(piece_size_half.x, piece_size_half.y), 11) * (1 - 0.5 * smooth((melt - 0.7) / 0.3))
	half_width := lerp(piece_size_half.x, blob, collapse)
	half_height := lerp(piece_size_half.y, blob, collapse)
	push_alpha(flight.alpha * smooth(melt / 0.4) * smooth((edge_gap + 6) / 10))

	neck := smooth((melt - 0.5) / 0.3)
	neck_reach := clamp01(1 - mark_half * 0.92 / max(box_distance, 1))
	if neck > 0 && neck_reach > 0 {
		for step in 1 ..= NECK_BEADS {
			along := f32(step) / NECK_BEADS
			bead_center := flight.position - offset * (along * neck_reach)
			taper := lerp(0.4, 0.85, (along - 0.6) / 0.4)
			if along < 0.6 {
				taper = lerp(1, 0.4, along / 0.6)
			}
			circle(bead_center.x, bead_center.y, blob * taper * neck, LOGO_BG)
		}
	}

	shape_rect := Rect {
		flight.position.x - half_width,
		flight.position.y - half_height,
		half_width * 2,
		half_height * 2,
	}
	smaller_half := min(half_width, half_height)
	shape_radius := lerp(min(7, smaller_half), smaller_half, collapse)
	rrect(shape_rect, shape_radius, LOGO_BG)
	pop_alpha()
}

@(private = "file")
spiral_waves :: proc() -> [len(SPOTS)]f32 {
	order: [len(SPOTS)]f32
	for spot, i in page.spots {
		offset := [2]f32{spot.x - page.home.x, (spot.y - page.home.y) * SPIRAL_SQUASH}
		distance := math.sqrt(offset.x * offset.x + offset.y * offset.y) / page.reach
		phase := -math.atan2(offset.y, offset.x) / math.TAU - SPIRAL_ARM_TURNS * distance
		order[i] = distance + (phase - math.floor(phase)) / SPIRAL_ARM_TURNS
	}

	waves: [len(SPOTS)]f32
	for value, i in order {
		rank: f32
		for other in order {
			if other < value {
				rank += 1
			}
		}
		waves[i] = math.pow(rank / f32(len(SPOTS) - 1), 0.75)
	}

	return waves
}

@(private = "file")
piece :: proc(piece_index: int, cx, cy: f32) {
	if piece_index >= HERO_COUNT {
		small_piece(piece_index, cx, cy)
		return
	}

	switch piece_index {
	case 0:
		button := Rect{cx - 56, cy - 19, 112, 38}
		shadow(button, 19, {0, 6}, 18, fade(BLUE, 0.35))
		rrect(button, 19, BLUE)
		text_mid(cx, cy + 5, "Publish", 13, WHITE, weight = .Semibold)
	case 1:
		toggle := Rect{cx - 27, cy - 15, 54, 30}
		rrect(toggle, 15, GREEN)
		circle(cx + 12, cy, 12, WHITE)
	case 2:
		colors := [3]Color{AMBER, SKY, CORAL}
		for color, slot in colors {
			x := cx - 26 + f32(slot) * 24
			circle(x, cy, 18, BG)
			circle(x, cy, 16, color)
		}
	case 3:
		card := Rect{cx - 80, cy - 34, 160, 68}
		rrect(card, 12, RAISED)
		stroke(card, 12, 1, LINE)
		text(card.x + 14, card.y + 26, "Make it yours", 14, INK, weight = .Semibold)
		bar(card.x + 14, card.y + 38, 120, 6, fade(WHITE, 0.16))
		bar(card.x + 14, card.y + 50, 84, 6, fade(WHITE, 0.16))
	case 4:
		colors := [5]Color{RED, AMBER, GREEN, BLUE, ROSE}
		palette := Rect{cx - 70, cy - 16, 140, 32}
		rrect(palette, 16, RAISED)
		for color, slot in colors {
			circle(palette.x + 18 + f32(slot) * 26, cy, 9, color)
		}
	case 5:
		bar(cx - 75, cy - 3, 150, 6, fade(WHITE, 0.14))
		bar(cx - 75, cy - 3, 96, 6, BLUE)
		circle(cx + 21, cy, 10, WHITE)
	case 6:
		rrect({cx - 70, cy - 10, 20, 20}, 6, BLUE)
		check(cx - 60, cy, 6)
		text(cx - 40, cy + 5, "Remember me", 13, INK)
	case 7:
		photo := Rect{cx - 56, cy - 42, 112, 84}
		gradient(photo, 12, 150, AMBER, CORAL)
		circle(photo.x + 30, photo.y + 28, 10, fade(WHITE, 0.85))
		rrect({photo.x + 12, photo.y + 56, 88, 16}, 8, fade(WHITE, 0.45))
	case 8:
		swatch := Rect{cx - 36, cy - 36, 72, 72}
		rrect(swatch, 14, INK)
		text_mid(cx, cy + 12, "Aa", 30, DARK, weight = .Semibold)
	case 9:
		comment := Rect{cx - 64, cy - 20, 128, 40}
		rrect(comment, 20, WHITE)
		circle(comment.x + 20, cy, 11, AGENT)
		text(comment.x + 38, cy + 5, "Love this", 13, DARK, weight = .Medium)
	case 10:
		search := Rect{cx - 82, cy - 17, 164, 34}
		rrect(search, 10, PANEL)
		stroke(search, 10, 1, LINE)
		circle(search.x + 18, cy, 6, MUTED)
		circle(search.x + 18, cy, 4, PANEL)
		text(search.x + 32, cy + 5, "Search screens", 12, FAINT)
	case 11:
		switcher := Rect{cx - 52, cy - 15, 104, 30}
		rrect(switcher, 15, RAISED)
		rrect({switcher.x + 4, switcher.y + 4, 48, 22}, 11, fade(WHITE, 0.12))
		text_mid(switcher.x + 28, cy + 4, "Light", 11, INK, weight = .Medium)
		text_mid(switcher.x + 78, cy + 4, "Dark", 11, MUTED, weight = .Medium)
	}
}

@(private = "file")
small_piece :: proc(piece_index: int, cx, cy: f32) {
	tint := TINTS[piece_index % len(TINTS)]
	kind := (piece_index - HERO_COUNT) % SMALL_KINDS
	switch kind {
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
		button := Rect{cx - 30, cy - 13, 60, 26}
		rrect(button, 8, RAISED)
		stroke(button, 8, 1, LINE)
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
		photo := Rect{cx - 22, cy - 17, 44, 34}
		gradient(photo, 7, 150, tint, fade(tint, 0.45))
		circle(photo.x + 12, photo.y + 11, 4, fade(WHITE, 0.85))
	case 9:
		rrect({cx - 24, cy - 8, 16, 16}, 4, tint)
		check(cx - 16, cy, 5)
		bar(cx - 2, cy - 2.5, 26, 5, fade(WHITE, 0.18))
	case 10:
		bar(cx - 32, cy - 2, 64, 4, fade(WHITE, 0.14))
		bar(cx - 32, cy - 2, 38, 4, tint)
		circle(cx + 6, cy, 6.5, WHITE)
	case 11:
		field := Rect{cx - 42, cy - 13, 84, 26}
		rrect(field, 7, PANEL)
		stroke(field, 7, 1, LINE)
		text(field.x + 10, cy + 4, "Email", 11, FAINT)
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
