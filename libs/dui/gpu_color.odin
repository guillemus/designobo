#+build !js
#+private
package dui

import "core:hash"
import "core:math"
import "core:mem"


RAMP_WIDTH :: 256
RAMP_ROWS :: 1024

Ramps :: struct {
	texture: u32,
	full:    proc(ramps: ^Ramps),
	rows:    map[u64]u16,
	next:    int,
	gen:     u64,
	pixels:  [RAMP_WIDTH * 4]u8,
}

ramps_init :: proc(
	renderer: ^Renderer,
	ramps: ^Ramps,
	full: proc(ramps: ^Ramps),
	allocator: mem.Allocator,
) {
	ramps.full = full
	ramps.rows = make(map[u64]u16, 0, allocator)
}

ramps_destroy :: proc(ramps: ^Ramps) {
	delete(ramps.rows)
}

ramps_reset :: proc(ramps: ^Ramps) {
	clear(&ramps.rows)
	ramps.next = 0
	ramps.gen += 1
}

ramp_row :: proc(renderer: ^Renderer, ramps: ^Ramps, gradient: ^Gradient) -> u16 {
	used_stops := gradient.stops[:gradient.count]
	key := hash.fnv64a(mem.slice_to_bytes(used_stops))
	if row, ok := ramps.rows[key]; ok {
		return row
	}

	if ramps.next == RAMP_ROWS {
		ramps.full(ramps)
	}

	row := u16(ramps.next)
	ramps.next += 1
	ramps.rows[key] = row

	stops := gradient.stops[:gradient.count]
	for x in 0 ..< RAMP_WIDTH {
		t := f32(x) / (RAMP_WIDTH - 1)
		from_stop := stops[0]
		to_stop := stops[len(stops) - 1]

		for stop_idx in 0 ..< len(stops) - 1 {
			if t >= stops[stop_idx].pos && t <= stops[stop_idx + 1].pos {
				from_stop = stops[stop_idx]
				to_stop = stops[stop_idx + 1]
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

	if ramps.texture == 0 {
		ramps.texture = gpu_create_texture(renderer, RAMP_WIDTH, RAMP_ROWS, TEX_RGBA8)
	}
	gpu_texture_upload(
		renderer,
		ramps.texture,
		0,
		i32(row),
		RAMP_WIDTH,
		1,
		TEX_RGBA8,
		&ramps.pixels[0],
	)
	return row
}

premultiplied :: proc(color: Color) -> [4]f32 {
	alpha := f32(color.a) / 255
	return {
		f32(color.r) / 255 * alpha,
		f32(color.g) / 255 * alpha,
		f32(color.b) / 255 * alpha,
		alpha,
	}
}

gradient_line :: proc(angle_deg, w, h: f32) -> [4]f32 {
	angle := angle_deg * math.PI / 180
	dx := math.sin(angle)
	dy := -math.cos(angle)
	half := (abs(w * dx) + abs(h * dy)) * 0.5
	cx := w * 0.5
	cy := h * 0.5
	return {cx - dx * half, cy - dy * half, cx + dx * half, cy + dy * half}
}
