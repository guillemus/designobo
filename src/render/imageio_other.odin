#+build !darwin
package renderer

import "../prof"
import "core:c"
import stbi "vendor:stb/image"

image_size :: proc(bytes: []u8) -> (w, h: int, density: int, ok: bool) {
	if len(bytes) == 0 do return
	x, y, n: c.int
	if stbi.info_from_memory(raw_data(bytes), c.int(len(bytes)), &x, &y, &n) == 0 do return
	if x <= 0 || y <= 0 do return
	return int(x), int(y), 1, true
}

decode_image :: proc(bytes: []u8, max_px: int, allocator := context.allocator) -> (pixels: []u8, w, h: int, ok: bool) {
	prof.zone("decode image")
	if len(bytes) == 0 do return

	x, y, n: c.int
	p := stbi.load_from_memory(raw_data(bytes), c.int(len(bytes)), &x, &y, &n, 4)
	if p == nil do return
	defer stbi.image_free(p)
	if x <= 0 || y <= 0 do return

	src := p[:x * y * 4]
	for i := 0; i < len(src); i += 4 {
		a := u32(src[i + 3])
		src[i] = u8((u32(src[i]) * a + 127) / 255)
		src[i + 1] = u8((u32(src[i + 1]) * a + 127) / 255)
		src[i + 2] = u8((u32(src[i + 2]) * a + 127) / 255)
	}

	w, h = int(x), int(y)
	if max_px > 0 && max(w, h) > max_px {
		s := f64(max_px) / f64(max(w, h))
		dw, dh := max(int(f64(w) * s + 0.5), 1), max(int(f64(h) * s + 0.5), 1)
		pixels = make([]u8, dw * dh * 4, allocator)
		scale_rgba(src, w, h, pixels, dw, dh)
		return pixels, dw, dh, true
	}

	pixels = make([]u8, len(src), allocator)
	copy(pixels, src)
	return pixels, w, h, true
}

scale_rgba :: proc(src: []u8, sw, sh: int, dst: []u8, dw, dh: int) {
	stbi.resize_uint8_linear(
		raw_data(src),
		i64(sw),
		i64(sh),
		i64(sw * 4),
		raw_data(dst),
		i64(dw),
		i64(dh),
		i64(dw * 4),
		.RGBA_PM,
	)
}
