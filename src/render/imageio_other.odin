#+build !darwin
package renderer

import "../prof"
import "core:c"
import stbi "vendor:stb/image"

image_size :: proc(bytes: []u8) -> (w, h: int, density: int, ok: bool) {
	if len(bytes) == 0 {
		return 0, 0, 0, false
	}

	width, height, channels: c.int
	if stbi.info_from_memory(raw_data(bytes), c.int(len(bytes)), &width, &height, &channels) == 0 {
		return 0, 0, 0, false
	}

	if width <= 0 || height <= 0 {
		return 0, 0, 0, false
	}

	return int(width), int(height), 1, true
}

decode_image :: proc(bytes: []u8, max_px: int, allocator := context.allocator) -> (pixels: []u8, w, h: int, ok: bool) {
	prof.zone("decode image")
	if len(bytes) == 0 {
		return nil, 0, 0, false
	}

	width, height, channels: c.int
	loaded := stbi.load_from_memory(raw_data(bytes), c.int(len(bytes)), &width, &height, &channels, 4)
	if loaded == nil {
		return nil, 0, 0, false
	}
	defer stbi.image_free(loaded)

	if width <= 0 || height <= 0 {
		return nil, 0, 0, false
	}

	rgba := loaded[:width * height * 4]
	for i := 0; i < len(rgba); i += 4 {
		alpha := u32(rgba[i + 3])
		rgba[i] = u8((u32(rgba[i]) * alpha + 127) / 255)
		rgba[i + 1] = u8((u32(rgba[i + 1]) * alpha + 127) / 255)
		rgba[i + 2] = u8((u32(rgba[i + 2]) * alpha + 127) / 255)
	}

	w = int(width)
	h = int(height)
	if max_px > 0 && max(w, h) > max_px {
		scale := f64(max_px) / f64(max(w, h))
		scaled_w := max(int(f64(w) * scale + 0.5), 1)
		scaled_h := max(int(f64(h) * scale + 0.5), 1)
		pixels = make([]u8, scaled_w * scaled_h * 4, allocator)
		scale_rgba(rgba, w, h, pixels, scaled_w, scaled_h)
		return pixels, scaled_w, scaled_h, true
	}

	pixels = make([]u8, len(rgba), allocator)
	copy(pixels, rgba)
	return pixels, w, h, true
}

scale_rgba :: proc(src: []u8, src_w, src_h: int, dst: []u8, dst_w, dst_h: int) {
	stbi.resize_uint8_linear(
		raw_data(src),
		i64(src_w),
		i64(src_h),
		i64(src_w * 4),
		raw_data(dst),
		i64(dst_w),
		i64(dst_h),
		i64(dst_w * 4),
		.RGBA_PM,
	)
}
