package renderer

import "core:hash"
import "core:math"
import "core:mem"
import "core:strconv"
import "core:strings"

parse_color :: proc(text: string) -> (color: Color, ok: bool) {
	text := strings.trim_space(text)
	switch text {
	case "transparent":
		return {0, 0, 0, 0}, true
	case "white":
		return {255, 255, 255, 255}, true
	case "black":
		return {0, 0, 0, 255}, true
	}

	if strings.has_prefix(text, "#") {
		return parse_hex(text[1:])
	}

	if strings.has_prefix(text, "rgb") {
		open := strings.index_byte(text, '(')
		close := strings.last_index_byte(text, ')')
		if open < 0 || close < open {
			return {}, false
		}

		parts: [4]f64 = {0, 0, 0, 1}
		part_count := 0
		rest := text[open + 1:close]

		for part in strings.split_iterator(&rest, ",") {
			if part_count == 4 {
				return {}, false
			}

			number := strings.trim_space(part)
			is_percent := strings.has_suffix(number, "%")
			if is_percent {
				number = number[:len(number) - 1]
			}

			value := strconv.parse_f64(number) or_return
			if is_percent {
				percent_scale: f64 = 1
				if part_count < 3 {
					percent_scale = 255
				}
				value = value / 100 * percent_scale
			}

			parts[part_count] = value
			part_count += 1
		}

		if part_count < 3 {
			return {}, false
		}

		parsed := Color {
			u8(math.clamp(parts[0], 0, 255)),
			u8(math.clamp(parts[1], 0, 255)),
			u8(math.clamp(parts[2], 0, 255)),
			u8(math.clamp(parts[3], 0, 1) * 255 + 0.5),
		}
		return parsed, true
	}

	return {}, false
}

parse_hex :: proc(hex: string) -> (color: Color, ok: bool) {
	nibble :: proc(digit: u8) -> (u8, bool) {
		switch digit {
		case '0' ..= '9':
			return digit - '0', true
		case 'a' ..= 'f':
			return digit - 'a' + 10, true
		case 'A' ..= 'F':
			return digit - 'A' + 10, true
		}
		return 0, false
	}

	color = {0, 0, 0, 255}

	switch len(hex) {
	case 3, 4:
		for i in 0 ..< len(hex) {
			value := nibble(hex[i]) or_return
			color[i] = value * 17
		}

	case 6, 8:
		for i in 0 ..< len(hex) / 2 {
			high := nibble(hex[i * 2]) or_return
			low := nibble(hex[i * 2 + 1]) or_return
			color[i] = high * 16 + low
		}
	case:
		return color, false
	}

	return color, true
}

with_alpha :: #force_inline proc(color: Color, opacity: f32) -> Color {
	alpha := u8(f32(color.a) * opacity + 0.5)
	return {color.r, color.g, color.b, alpha}
}

RAMP_WIDTH :: 256
RAMP_ROWS :: 1024

// Gradients are baked into rows of one RGBA texture so any number of stops costs one sample.
Ramps :: struct {
	texture: u32,
	rows:    map[u64]u16,
	next:    int,
	pixels:  [RAMP_WIDTH * 4]u8,
}

ramps_init :: proc(ramps: ^Ramps, allocator: mem.Allocator) {
	ramps.texture = gpu_create_texture(RAMP_WIDTH, RAMP_ROWS, TEX_RGBA8)
	ramps.rows = make(map[u64]u16, 64, allocator)
}

ramps_reset :: proc(ramps: ^Ramps) {
	clear(&ramps.rows)
	ramps.next = 0
	state.base_gen += 1
	resources_changed()
}

ramp_row :: proc(ramps: ^Ramps, gradient: ^Gradient) -> u16 {
	used_stops := gradient.stops[:gradient.count]
	key := hash.fnv64a(mem.slice_to_bytes(used_stops))
	if row, ok := ramps.rows[key]; ok {
		return row
	}

	if ramps.next == RAMP_ROWS {
		// Instances already batched this frame point at rows that are about to be overwritten:
		// draw them first.
		frame_flush()
		ramps_reset(ramps)
	}

	row := u16(ramps.next)
	ramps.next += 1
	ramps.rows[key] = row

	// Interpolate in premultiplied space, like CSS gradients.
	stops := gradient.stops[:gradient.count]
	for x in 0 ..< RAMP_WIDTH {
		t := f32(x) / (RAMP_WIDTH - 1)
		from_stop := stops[0]
		to_stop := stops[len(stops) - 1]

		for i in 0 ..< len(stops) - 1 {
			if t >= stops[i].pos && t <= stops[i + 1].pos {
				from_stop = stops[i]
				to_stop = stops[i + 1]
				break
			}
		}

		progress: f32 = 0
		if to_stop.pos > from_stop.pos {
			progress = math.clamp((t - from_stop.pos) / (to_stop.pos - from_stop.pos), 0, 1)
		} else if t > from_stop.pos {
			progress = 1
		}

		from_color := premultiplied(from_stop.color)
		to_color := premultiplied(to_stop.color)

		for channel in 0 ..< 4 {
			mixed := math.lerp(from_color[channel], to_color[channel], progress)
			ramps.pixels[x * 4 + channel] = u8(mixed * 255 + 0.5)
		}
	}

	gpu_texture_upload(ramps.texture, 0, i32(row), RAMP_WIDTH, 1, TEX_RGBA8, &ramps.pixels[0], len(ramps.pixels))
	return row
}

premultiplied :: proc(color: Color) -> [4]f32 {
	alpha := f32(color.a) / 255
	return {f32(color.r) / 255 * alpha, f32(color.g) / 255 * alpha, f32(color.b) / 255 * alpha, alpha}
}

// Gradient line for a CSS angle across a w*h box, as start and end points relative to the box.
gradient_line :: proc(angle_deg, w, h: f32) -> [4]f32 {
	angle := angle_deg * math.PI / 180
	dx := math.sin(angle)
	dy := -math.cos(angle)
	half := (abs(w * dx) + abs(h * dy)) * 0.5
	cx := w * 0.5
	cy := h * 0.5
	return {cx - dx * half, cy - dy * half, cx + dx * half, cy + dy * half}
}
