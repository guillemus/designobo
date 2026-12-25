package renderer

import "core:hash"
import "core:math"
import "core:mem"

// CSS gradients draw from paint records in the glyph store's bands, which the shader's
// css_paint reads (dui gpu.wgsl): the layer's box, its tile and a COLR-style paint whose color
// line holds the stops. Records are in CSS px, so zooming reuses them.

PAINT_LINEAR :: 2
PAINT_RADIAL :: 3
PAINT_CONIC :: 4

// Stops a gradient mixing in another colour space gets in all, mixed in that space; at least 4
// per segment.
SPACE_STEPS :: 64

// The record for a gradient layer on a box of size, whose padding box is inset by border
// (top, right, bottom, left); its offset in the bands.
paint_record :: proc(layer: ^Fill_Layer, size: [2]f32, border: [4]f32) -> u32 {
	gradient := &layer.gradient
	origin := [2]f32{border[3], border[0]}
	area := [2]f32{max(size.x - border[1] - border[3], 0), max(size.y - border[0] - border[2], 0)}

	tile := area
	if layer.bg_sized {
		for axis in 0 ..< 2 {
			length := layer.bg_size[axis]
			if axis in layer.bg_size_pct do length *= area[axis]
			if length > 0 do tile[axis] = length
		}
	}
	tile = {max(tile.x, 0.01), max(tile.y, 0.01)}

	for axis in 0 ..< 2 {
		offset := gradient.tile_pos[axis]
		if axis in gradient.tile_pct do offset = (area[axis] - tile[axis]) * offset + gradient.tile_px[axis]
		// Chrome puts a tile that doesn't repeat on whole px.
		if axis not_in layer.bg_repeat do offset = math.round(offset)
		origin[axis] += offset
	}

	words: [dynamic]u32
	words.allocator = context.temp_allocator
	put :: proc(words: ^[dynamic]u32, values: ..f32) {
		for value in values do append(words, transmute(u32)value)
	}

	stops, extend := resolved_stops(gradient, tile)
	kind: u32
	affine := [6]f32{1, 0, 0, 1, 0, 0}
	geometry: [6]f32
	w, h := tile.x, tile.y
	center := [2]f32{gradient.at[0], gradient.at[1]}
	for axis in 0 ..< 2 {
		if axis in gradient.at_pct do center[axis] *= tile[axis]
	}

	switch gradient.kind {
	case .Linear:
		kind = PAINT_LINEAR
		angle := gradient.angle
		if gradient.corner != {} do angle = f32(corner_angle(gradient.corner, w, h))
		radians := angle * math.PI / 180
		dir := [2]f32{math.sin(radians), -math.cos(radians)}
		length := abs(w * dir.x) + abs(h * dir.y)
		length = max(length, 1e-3)
		start := [2]f32{w * 0.5, h * 0.5} - dir * length * 0.5
		geometry = {start.x, start.y, dir.x / length, dir.y / length, 0, 0}

	case .Radial:
		kind = PAINT_RADIAL
		radius := radial_radius(gradient, center, tile)
		rx := max(radius.x, 1e-3)
		ry := max(radius.y, 1e-3)
		// An ellipse is a circle of radius rx in a space squeezed along y.
		affine = {1, 0, 0, rx / ry, 0, center.y - center.y * rx / ry}
		geometry = {center.x, center.y, 0, center.x, center.y, rx}

	case .Conic:
		kind = PAINT_CONIC
		// Rotated so the from angle lies along +x, where the shader's sweep starts.
		turn := (90 - gradient.angle) * math.PI / 180
		c, s := math.cos(turn), math.sin(turn)
		affine = {
			c,
			s,
			-s,
			c,
			center.x - (c * center.x - s * center.y),
			center.y - (s * center.x + c * center.y),
		}
		geometry = {center.x, center.y, 0, 360, 0, 0}
	}

	repeat: u32
	if 0 in layer.bg_repeat do repeat |= 0x100
	if 1 in layer.bg_repeat do repeat |= 0x200
	append(&words, kind | extend << 4 | repeat | u32(len(stops)) << 16)
	put(&words, size.x, size.y, origin.x, origin.y, tile.x, tile.y)
	put(&words, ..affine[:])
	put(&words, ..geometry[:])
	for stop in stops {
		put(&words, stop.pos)
		c := stop.color
		append(&words, u32(c.r) | u32(c.g) << 8 | u32(c.b) << 16 | u32(c.a) << 24)
	}

	store := &state.glyph_store
	key := hash.fnv64a(mem.slice_to_bytes(words[:]))
	if at, ok := store.paints[key]; ok do return at

	at := u32(len(store.bands))
	append(&store.bands, ..words[:])
	store.paints[key] = at
	return at
}

// Where a radial gradient layer paints, in its node's px: the box round the ellipse past which
// every stop is transparent. False when it may paint anywhere in the box.
paint_reach :: proc(layer: ^Fill_Layer, size: [2]f32) -> (reach: [4]f32, ok: bool) {
	gradient := &layer.gradient
	// A tile smaller than the box, or moved, repeats into it.
	if gradient.kind != .Radial ||
	   gradient.repeating ||
	   layer.bg_sized ||
	   gradient.tile_pos != {} {
		return
	}

	stops, _ := resolved_stops(gradient, size)
	last_painted := -1
	for stop, index in stops {
		if stop.color.a > 0 do last_painted = index
	}
	if last_painted == len(stops) - 1 do return
	if last_painted < 0 do return {}, true

	center := [2]f32{gradient.at[0], gradient.at[1]}
	for axis in 0 ..< 2 {
		if axis in gradient.at_pct do center[axis] *= size[axis]
	}
	radius := radial_radius(gradient, center, size)
	end := stops[last_painted + 1].pos
	extent := [2]f32{max(radius.x, 1e-3), max(radius.y, 1e-3)} * max(end, 0)
	return {center.x - extent.x, center.y - extent.y, 2 * extent.x, 2 * extent.y}, true
}

// The radii of a radial gradient centred at center in a w*h tile, as CSS sizes its ending shape.
radial_radius :: proc(gradient: ^Gradient, center, tile: [2]f32) -> [2]f32 {
	sides := [2]f32{min(center.x, tile.x - center.x), min(center.y, tile.y - center.y)}
	far := [2]f32{max(center.x, tile.x - center.x), max(center.y, tile.y - center.y)}
	sides = {abs(sides.x), abs(sides.y)}

	switch gradient.extent {
	case 4:
		radius := gradient.radius
		for axis in 0 ..< 2 {
			if axis in gradient.radius_pct do radius[axis] *= tile[axis]
		}
		if gradient.circle do radius.y = radius.x
		return radius

	case 1:
		if gradient.circle do return max(far.x, far.y)
		return far

	case 3:
		if gradient.circle do return min(sides.x, sides.y)
		return sides

	case 2, 0:
		corners := [4][2]f32 {
			{center.x, center.y},
			{tile.x - center.x, center.y},
			{center.x, tile.y - center.y},
			{tile.x - center.x, tile.y - center.y},
		}
		pick := corners[0]
		for corner in corners[1:] {
			farther := math.hypot(corner.x, corner.y) > math.hypot(pick.x, pick.y)
			if farther == (gradient.extent == 0) do pick = corner
		}
		if gradient.circle do return math.hypot(pick.x, pick.y)

		// The ellipse keeps the aspect of its side extent and passes through the corner.
		ratio_sides := sides if gradient.extent == 2 else far
		if ratio_sides.y <= 0 do return {math.hypot(pick.x, pick.y), 0}

		ratio := ratio_sides.x / ratio_sides.y
		ry := math.sqrt(
			(pick.x / max(ratio, 1e-6)) * (pick.x / max(ratio, 1e-6)) + pick.y * pick.y,
		)
		return {ry * ratio, ry}
	}

	return far
}

Resolved_Stop :: struct {
	pos:   f32,
	color: Color,
}

// The stops at fractions of the line, ray or turn, as CSS fixes them up: missing ends at 0 and
// 1, missing ones spread evenly between their neighbours, none before the one before it.
resolved_stops :: proc(gradient: ^Gradient, tile: [2]f32) -> ([]Resolved_Stop, u32) {
	count := int(gradient.count)
	stops := make([]Resolved_Stop, count, context.temp_allocator)
	set := make([]bool, count, context.temp_allocator)

	length: f32 = 1
	switch gradient.kind {
	case .Linear:
		angle := gradient.angle
		if gradient.corner != {} do angle = f32(corner_angle(gradient.corner, tile.x, tile.y))
		radians := angle * math.PI / 180
		length = abs(tile.x * math.sin(radians)) + abs(tile.y * math.cos(radians))
	case .Radial:
		center := [2]f32{gradient.at[0], gradient.at[1]}
		for axis in 0 ..< 2 {
			if axis in gradient.at_pct do center[axis] *= tile[axis]
		}
		length = radial_radius(gradient, center, tile).x
	case .Conic:
	}
	length = max(length, 1e-3)

	for stop, i in gradient.stops[:count] {
		stops[i] = {stop.pos, stop.color}
		set[i] = stop.set
		if stop.px do stops[i].pos = stop.pos / length
	}

	if count > 0 && !set[0] {
		stops[0].pos = 0
		set[0] = true
	}
	if count > 1 && !set[count - 1] {
		stops[count - 1].pos = 1
		set[count - 1] = true
	}

	highest := min(f32)
	for &stop, i in stops {
		if !set[i] do continue
		stop.pos = max(stop.pos, highest)
		highest = stop.pos
	}

	for i := 0; i < count; {
		if set[i] {
			i += 1
			continue
		}
		run_end := i
		for !set[run_end] do run_end += 1
		from := stops[i - 1].pos
		to := stops[run_end].pos
		gaps := f32(run_end - i + 1)
		for k in i ..< run_end {
			stops[k].pos = from + (to - from) * f32(k - i + 1) / gaps
		}
		i = run_end
	}

	stops = stops_hints_mixed(gradient, stops)
	count = len(stops)

	extend: u32
	if gradient.repeating && count > 1 && stops[count - 1].pos > stops[0].pos {
		extend = 1
	}

	if gradient.space == 0 || count < 2 do return stops, extend

	steps := max(SPACE_STEPS / (count - 1), 4)
	mixed := make([dynamic]Resolved_Stop, 0, (count - 1) * steps + 1, context.temp_allocator)
	for i in 0 ..< count - 1 {
		from, to := stops[i], stops[i + 1]
		for step in 0 ..< steps {
			t := f32(step) / f32(steps)
			color := mix_in_space(from.color, to.color, t, gradient.space)
			append(&mixed, Resolved_Stop{math.lerp(from.pos, to.pos, t), color})
		}
	}
	append(&mixed, stops[count - 1])
	return mixed[:], extend
}

// The stops with a color hint's place taken by nine stops along its curve, as Chrome draws it.
stops_hints_mixed :: proc(gradient: ^Gradient, stops: []Resolved_Stop) -> []Resolved_Stop {
	HINT_STOPS :: 9
	hints := 0
	for stop in gradient.stops[:len(stops)] {
		if stop.hint do hints += 1
	}
	if hints == 0 do return stops

	mixed := make(
		[dynamic]Resolved_Stop,
		0,
		len(stops) + hints * HINT_STOPS,
		context.temp_allocator,
	)
	for stop, i in stops {
		if !gradient.stops[i].hint {
			append(&mixed, stop)
			continue
		}

		left := stops[i - 1]
		right := stops[i + 1]
		before := stop.pos - left.pos
		after := right.pos - stop.pos
		if before <= 0 {
			append(&mixed, Resolved_Stop{stop.pos, right.color})
			continue
		}
		if after <= 0 {
			append(&mixed, Resolved_Stop{stop.pos, left.color})
			continue
		}

		positions: [HINT_STOPS]f32
		if before > after {
			for k in 0 ..< 7 {
				positions[k] = left.pos + before * f32(7 + k) / 13
			}
			positions[7] = stop.pos + after / 3
			positions[8] = stop.pos + after * 2 / 3
		} else {
			positions[0] = left.pos + before / 3
			positions[1] = left.pos + before * 2 / 3
			for k in 0 ..< 7 {
				positions[2 + k] = stop.pos + after * f32(k) / 13
			}
		}

		exponent := math.ln(f32(0.5)) / math.ln(before / (before + after))
		for position in positions {
			t := math.pow((position - left.pos) / (before + after), exponent)
			append(
				&mixed,
				Resolved_Stop{position, mix_in_space(left.color, right.color, t, gradient.space)},
			)
		}
	}

	return mixed[:]
}

// The CSS angle of a gradient toward corner across a w*h box (design.corner_angle).
corner_angle :: proc(corner: [2]i8, w, h: f32) -> f32 {
	toward: f32 = 45
	if w > 0 && h > 0 do toward = math.atan2(h, w) * 180 / math.PI

	switch corner {
	case {1, -1}:
		return toward
	case {1, 1}:
		return 180 - toward
	case {-1, 1}:
		return 180 + toward
	}

	return 360 - toward
}

// Mixes two sRGB colours at t in a colour space (design.Color_Space: 1 linear sRGB, 2 Oklab, 3
// Oklch, 0 sRGB as it is), premultiplied as CSS mixes them.
mix_in_space :: proc(a, b: Color, t: f32, space: u8) -> Color {
	alpha_a := f32(a.a) / 255
	alpha_b := f32(b.a) / 255
	alpha := math.lerp(alpha_a, alpha_b, t)
	if alpha <= 0 do return {}

	if space == 0 {
		mixed := math.lerp(premultiplied(a), premultiplied(b), t) / alpha
		channels := mixed * 255 + 0.5
		return {u8(channels.r), u8(channels.g), u8(channels.b), u8(alpha * 255 + 0.5)}
	}

	ca := color_in_space(a, space)
	cb := color_in_space(b, space)
	if space == 3 {
		// Hue is not premultiplied; a grey's missing hue takes the other's.
		if ca.y < 1e-4 do ca.z = cb.z
		if cb.y < 1e-4 do cb.z = ca.z
		delta := cb.z - ca.z
		if delta > 180 do cb.z -= 360
		if delta < -180 do cb.z += 360
		mixed := [3]f32 {
			math.lerp(ca.x * alpha_a, cb.x * alpha_b, t) / alpha,
			math.lerp(ca.y * alpha_a, cb.y * alpha_b, t) / alpha,
			math.lerp(ca.z, cb.z, t),
		}
		return color_from_space(mixed, space, alpha)
	}

	mixed := (ca * alpha_a * (1 - t) + cb * alpha_b * t) / alpha
	return color_from_space(mixed, space, alpha)
}

@(private = "file")
to_linear :: proc(channel: f32) -> f32 {
	if channel <= 0.04045 do return channel / 12.92
	return math.pow((channel + 0.055) / 1.055, 2.4)
}

@(private = "file")
from_linear :: proc(channel: f32) -> f32 {
	if channel <= 0.0031308 do return channel * 12.92
	return 1.055 * math.pow(channel, 1 / 2.4) - 0.055
}

@(private = "file")
color_in_space :: proc(color: Color, space: u8) -> [3]f32 {
	rgb := [3]f32 {
		to_linear(f32(color.r) / 255),
		to_linear(f32(color.g) / 255),
		to_linear(f32(color.b) / 255),
	}
	if space == 1 do return rgb

	l := math.cbrt(0.4122214708 * rgb.r + 0.5363325363 * rgb.g + 0.0514459929 * rgb.b)
	m := math.cbrt(0.2119034982 * rgb.r + 0.6806995451 * rgb.g + 0.1073969566 * rgb.b)
	s := math.cbrt(0.0883024619 * rgb.r + 0.2817188376 * rgb.g + 0.6299787005 * rgb.b)
	lab := [3]f32 {
		0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
		1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
		0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s,
	}
	if space == 2 do return lab

	hue := math.atan2(lab.z, lab.y) * 180 / math.PI
	if hue < 0 do hue += 360
	return {lab.x, math.hypot(lab.y, lab.z), hue}
}

@(private = "file")
color_from_space :: proc(value: [3]f32, space: u8, alpha: f32) -> Color {
	rgb := value
	if space >= 2 {
		lab := value
		if space == 3 {
			radians := value.z * math.PI / 180
			lab = {value.x, value.y * math.cos(radians), value.y * math.sin(radians)}
		}
		l := lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z
		m := lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z
		s := lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z
		l, m, s = l * l * l, m * m * m, s * s * s
		rgb = {
			4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
			-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
			-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s,
		}
	}

	channel :: proc(linear: f32) -> u8 {
		return u8(math.clamp(from_linear(math.clamp(linear, 0, 1)), 0, 1) * 255 + 0.5)
	}
	return {channel(rgb.r), channel(rgb.g), channel(rgb.b), u8(alpha * 255 + 0.5)}
}
