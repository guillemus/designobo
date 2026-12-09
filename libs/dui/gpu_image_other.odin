#+build !darwin
#+build !js
#+private
package dui

import "core:image"
import _ "core:image/bmp"
import _ "core:image/jpeg"
import _ "core:image/png"
import _ "core:image/qoi"
import _ "core:image/tga"

// Image decoding with Odin's core:image (PNG, JPEG, BMP, QOI, TGA), where macOS uses ImageIO.
image_size :: proc(data: []u8) -> (w, h: int, density: int, ok: bool) {
	img, err := image.load_from_bytes(data, {.do_not_decompress_image})
	if err != nil do return 0, 0, 0, false
	defer image.destroy(img)

	if img.width <= 0 || img.height <= 0 do return 0, 0, 0, false
	return img.width, img.height, 1, true
}

// Premultiplied RGBA, scaled down to fit max_px when it is set.
decode_image :: proc(
	data: []u8,
	max_px: int,
	allocator := context.allocator,
) -> (
	pixels: []u8,
	w, h: int,
	ok: bool,
) {
	img, err := image.load_from_bytes(data, {.alpha_add_if_missing}, context.temp_allocator)
	if err != nil do return nil, 0, 0, false
	defer image.destroy(img, context.temp_allocator)

	w, h = img.width, img.height
	if w <= 0 || h <= 0 || img.channels != 4 do return nil, 0, 0, false

	src := img.pixels[:]
	rgba := make([]u8, w * h * 4, allocator)
	for px in 0 ..< w * h {
		for ch in 0 ..< 4 {
			// 16-bit samples are big-endian; the high byte is enough.
			rgba[px * 4 + ch] = img.depth == 16 ? src[(px * 4 + ch) * 2] : src[px * 4 + ch]
		}
		alpha := u32(rgba[px * 4 + 3])
		for ch in 0 ..< 3 {
			rgba[px * 4 + ch] = u8((u32(rgba[px * 4 + ch]) * alpha + 127) / 255)
		}
	}

	if max_px > 0 && max(w, h) > max_px {
		scale := f64(max_px) / f64(max(w, h))
		dw, dh := max(int(f64(w) * scale + 0.5), 1), max(int(f64(h) * scale + 0.5), 1)
		scaled := make([]u8, dw * dh * 4, allocator)
		scale_rgba(rgba, w, h, scaled, dw, dh)
		delete(rgba, allocator)
		return scaled, dw, dh, true
	}
	return rgba, w, h, true
}

// Averages the source pixels each destination pixel covers (box filter), or samples bilinearly
// when scaling up.
scale_rgba :: proc(src: []u8, sw, sh: int, dst: []u8, dw, dh: int) {
	x_ratio := f64(sw) / f64(dw)
	y_ratio := f64(sh) / f64(dh)
	for dy in 0 ..< dh {
		y0 := f64(dy) * y_ratio
		y1 := y0 + y_ratio
		for dx in 0 ..< dw {
			x0 := f64(dx) * x_ratio
			x1 := x0 + x_ratio
			sum: [4]f64
			total: f64
			for sy in int(y0) ..< min(int(y1 + 0.999), sh) {
				wy := min(f64(sy + 1), y1) - max(f64(sy), y0)
				if y_ratio < 1 do wy = 1
				for sx in int(x0) ..< min(int(x1 + 0.999), sw) {
					wx := min(f64(sx + 1), x1) - max(f64(sx), x0)
					if x_ratio < 1 do wx = 1
					weight := wx * wy
					if weight <= 0 do continue
					at := (sy * sw + sx) * 4
					for ch in 0 ..< 4 do sum[ch] += f64(src[at + ch]) * weight
					total += weight
				}
			}
			out := (dy * dw + dx) * 4
			for ch in 0 ..< 4 {
				dst[out + ch] = total > 0 ? u8(min(sum[ch] / total + 0.5, 255)) : 0
			}
		}
	}
}
