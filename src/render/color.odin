package renderer

import "core:hash"
import "core:math"
import "core:mem"
import "core:strconv"
import "core:strings"

parse_color :: proc(s: string) -> (c: Color, ok: bool) {
	s := strings.trim_space(s)
	switch s {
	case "transparent":
		return {0, 0, 0, 0}, true
	case "white":
		return {255, 255, 255, 255}, true
	case "black":
		return {0, 0, 0, 255}, true
	}
	if strings.has_prefix(s, "#") {
		return parse_hex(s[1:])
	}
	if strings.has_prefix(s, "rgb") {
		open := strings.index_byte(s, '(')
		close := strings.last_index_byte(s, ')')
		if open < 0 || close < open {
			return
		}
		parts: [4]f64 = {0, 0, 0, 1}
		n := 0
		rest := s[open + 1:close]
		for part in strings.split_iterator(&rest, ",") {
			if n == 4 {
				return
			}
			p := strings.trim_space(part)
			pct := strings.has_suffix(p, "%")
			if pct {
				p = p[:len(p) - 1]
			}
			v := strconv.parse_f64(p) or_return
			if pct {
				v = v / 100 * (n < 3 ? 255 : 1)
			}
			parts[n] = v
			n += 1
		}
		if n < 3 {
			return
		}
		return {
				u8(math.clamp(parts[0], 0, 255)),
				u8(math.clamp(parts[1], 0, 255)),
				u8(math.clamp(parts[2], 0, 255)),
				u8(math.clamp(parts[3], 0, 1) * 255 + 0.5),
			},
			true
	}
	return
}

parse_hex :: proc(h: string) -> (c: Color, ok: bool) {
	nib :: proc(b: u8) -> (u8, bool) {
		switch b {
		case '0' ..= '9':
			return b - '0', true
		case 'a' ..= 'f':
			return b - 'a' + 10, true
		case 'A' ..= 'F':
			return b - 'A' + 10, true
		}
		return 0, false
	}
	c = {0, 0, 0, 255}
	switch len(h) {
	case 3, 4:
		for i in 0 ..< len(h) {
			v := nib(h[i]) or_return
			c[i] = v * 17
		}
	case 6, 8:
		for i in 0 ..< len(h) / 2 {
			hi := nib(h[i * 2]) or_return
			lo := nib(h[i * 2 + 1]) or_return
			c[i] = hi * 16 + lo
		}
	case:
		return
	}
	return c, true
}

with_alpha :: #force_inline proc(c: Color, opacity: f32) -> Color {
	return {c.r, c.g, c.b, u8(f32(c.a) * opacity + 0.5)}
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

ramps_init :: proc(r: ^Ramps, allocator: mem.Allocator) {
	r.texture = gpu_create_texture(RAMP_WIDTH, RAMP_ROWS, TEX_RGBA8)
	r.rows = make(map[u64]u16, 64, allocator)
}

// After a lost GPU device: a new texture, every row re-baked on demand.
ramps_restore :: proc(r: ^Ramps) {
	r.texture = gpu_create_texture(RAMP_WIDTH, RAMP_ROWS, TEX_RGBA8)
	ramps_reset(r)
}

ramps_reset :: proc(r: ^Ramps) {
	clear(&r.rows)
	r.next = 0
}

ramp_row :: proc(r: ^Ramps, g: ^Gradient) -> u16 {
	key := hash.fnv64a(mem.slice_to_bytes(g.stops[:g.count]))
	if row, ok := r.rows[key]; ok {
		return row
	}
	if r.next == RAMP_ROWS {
		// Instances already batched this frame point at rows that are about to be overwritten:
		// draw them first.
		frame_flush()
		ramps_reset(r)
	}
	row := u16(r.next)
	r.next += 1
	r.rows[key] = row

	// Interpolate in premultiplied space, like CSS gradients.
	stops := g.stops[:g.count]
	for x in 0 ..< RAMP_WIDTH {
		t := f32(x) / (RAMP_WIDTH - 1)
		a, b := stops[0], stops[len(stops) - 1]
		for i in 0 ..< len(stops) - 1 {
			if t >= stops[i].pos && t <= stops[i + 1].pos {
				a, b = stops[i], stops[i + 1]
				break
			}
		}
		f: f32 = 0
		if b.pos > a.pos {
			f = math.clamp((t - a.pos) / (b.pos - a.pos), 0, 1)
		} else if t > a.pos {
			f = 1
		}
		pa := premultiplied(a.color)
		pb := premultiplied(b.color)
		for k in 0 ..< 4 {
			r.pixels[x * 4 + k] = u8(math.lerp(pa[k], pb[k], f) * 255 + 0.5)
		}
	}
	gpu_texture_upload(r.texture, 0, i32(row), RAMP_WIDTH, 1, TEX_RGBA8, &r.pixels[0], len(r.pixels))
	return row
}

premultiplied :: proc(c: Color) -> [4]f32 {
	a := f32(c.a) / 255
	return {f32(c.r) / 255 * a, f32(c.g) / 255 * a, f32(c.b) / 255 * a, a}
}

// Gradient line for a CSS angle across a w*h box, as start and end points relative to the box.
gradient_line :: proc(angle_deg, w, h: f32) -> [4]f32 {
	a := angle_deg * math.PI / 180
	dx, dy := math.sin(a), -math.cos(a)
	half := (abs(w * dx) + abs(h * dy)) * 0.5
	cx, cy := w * 0.5, h * 0.5
	return {cx - dx * half, cy - dy * half, cx + dx * half, cy + dy * half}
}
