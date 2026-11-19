package renderer

import "core:c"
import "core:math"

// Glyph rasterisation: FreeType loads the outline unhinted in font units (one load serves the
// bitmaps and the vector store) and its gray rasteriser computes exact area coverage straight
// into an atlas page's pixels. The atlas is keyed by (font, glyph id, size).

// Browsers shear upright faces by this much for `italic` when the family has no italic.
SYNTHETIC_SKEW :: 0.25

// The glyph slot's outline in font units, y up; valid until the font's next glyph load.
Outline :: struct {
	ol: ^FT_Outline,
}

Cell_Box :: struct {
	x0, y0, x1, y1: i32, // px relative to the pen at the baseline, y down
}

@(private = "file")
scratch: struct {
	points:   [dynamic]FT_Vector,
	tags:     [dynamic]u8,
	contours: [dynamic]u16,
}

glyph_outline :: proc(f: ^Font, glyph: u32) -> (o: Outline, ok: bool) {
	if FT_Load_Glyph(
		   f.face,
		   c.uint(glyph),
		   FT_LOAD_NO_SCALE | FT_LOAD_NO_HINTING | FT_LOAD_NO_BITMAP | FT_LOAD_IGNORE_TRANSFORM,
	   ) !=
	   0 {
		return {}, false
	}

	slot := f.face.glyph
	if slot.format != hb_tag("outl") || slot.outline.n_points == 0 || slot.outline.n_contours == 0 {
		return {}, false
	}

	o.ol = &slot.outline
	if f.synth_italic {
		m := FT_Matrix{1 << 16, c.long(SYNTHETIC_SKEW * (1 << 16)), 0, 1 << 16}
		FT_Outline_Transform(o.ol, &m)
	}

	return o, true
}

// Pixel box covering the outline at `scale` px per font unit, with a margin for antialiasing.
outline_box :: proc(o: Outline, scale, shift_x: f32) -> Cell_Box {
	lo := [2]f32{max(f32), max(f32)}
	hi := [2]f32{min(f32), min(f32)}

	for p in o.ol.points[:o.ol.n_points] {
		lo = {min(lo.x, f32(p.x)), min(lo.y, f32(p.y))}
		hi = {max(hi.x, f32(p.x)), max(hi.y, f32(p.y))}
	}

	return {
		x0 = i32(math.floor(lo.x * scale + shift_x)) - 1,
		x1 = i32(math.ceil(hi.x * scale + shift_x)) + 2,
		y0 = i32(math.floor(-hi.y * scale)) - 1,
		y1 = i32(math.ceil(-lo.y * scale)) + 1,
	}
}

// Rasterises into the w*h cell at (x, y) of the page; (x0, y0) is the cell's top-left relative to
// the pen.
raster_outline :: proc(p: ^Shelf_Page, o: Outline, scale, shift_x: f32, x0, y0, x, y, w, h: i32) {
	src := o.ol
	n := int(src.n_points)
	if scratch.points.allocator.procedure == nil {
		scratch.points.allocator, scratch.tags.allocator, scratch.contours.allocator = st.alloc, st.alloc, st.alloc
	}
	resize(&scratch.points, n)
	resize(&scratch.tags, n)
	resize(&scratch.contours, int(src.n_contours))

	// 26.6 px with the cell's bottom-left at the origin: FreeType's bitmaps are y up from there.
	sx, sy := (shift_x - f32(x0)) * 64, f32(y0 + h) * 64
	s := scale * 64

	for i in 0 ..< n {
		v := src.points[i]
		scratch.points[i] = {c.long(math.round(f32(v.x) * s + sx)), c.long(math.round(f32(v.y) * s + sy))}
	}

	copy(scratch.tags[:], src.tags[:n])
	copy(scratch.contours[:], src.contours[:src.n_contours])

	outline := FT_Outline {
		n_contours = src.n_contours,
		n_points   = src.n_points,
		points     = raw_data(scratch.points),
		tags       = raw_data(scratch.tags),
		contours   = raw_data(scratch.contours),
	}

	// The rasteriser only writes covered spans: the recycled cell is cleared first.
	for row in y ..< y + h {
		start := int(row * p.size + x)
		for &b in p.data[start:][:w] {
			b = 0
		}
	}

	target := FT_Bitmap {
		rows       = c.uint(h),
		width      = c.uint(w),
		pitch      = c.int(p.size),
		buffer     = raw_data(p.data[int(y * p.size + x):]),
		num_grays  = 256,
		pixel_mode = FT_PIXEL_MODE_GRAY,
	}

	params := FT_Raster_Params {
		target = &target,
		source = &outline,
		flags  = FT_RASTER_FLAG_AA,
	}

	_ = FT_Outline_Render(st.ft, &outline, &params)
	p.dirty_y0 = min(p.dirty_y0, y)
	p.dirty_y1 = max(p.dirty_y1, y + h)
}
