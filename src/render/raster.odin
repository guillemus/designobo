package renderer

import "core:c"
import "core:math"
import ft "libs:dui/libs/freetype"
import hb "libs:dui/libs/harfbuzz"

// Glyph rasterisation: FreeType loads the outline unhinted in font units (one load serves the
// bitmaps and the vector store) and its gray rasteriser computes exact area coverage straight
// into an atlas page's pixels. The atlas is keyed by (font, glyph id, size).

// Browsers shear upright faces by this much for `italic` when the family has no italic.
SYNTHETIC_SKEW :: 0.25

// The glyph slot's outline in font units, y up; valid until the font's next glyph load.
Outline :: struct {
	outline: ^ft.FT_Outline,
}

Cell_Box :: struct {
	x0, y0, x1, y1: i32, // px relative to the pen at the baseline, y down
}

@(private = "file")
scratch: struct {
	points:   [dynamic]ft.FT_Vector,
	tags:     [dynamic]u8,
	contours: [dynamic]u16,
}

glyph_outline :: proc(font: ^Font, glyph: u32) -> (Outline, bool) {
	freetype_only()

	load_flags: i32 =
		ft.FT_LOAD_NO_SCALE |
		ft.FT_LOAD_NO_HINTING |
		ft.FT_LOAD_NO_BITMAP |
		ft.FT_LOAD_IGNORE_TRANSFORM
	load_error := ft.FT_Load_Glyph(font.face, c.uint(glyph), load_flags)
	if load_error != 0 do return {}, false

	slot := font.face.glyph
	is_outline := slot.format == hb.hb_tag("outl")
	is_empty := slot.outline.n_points == 0 || slot.outline.n_contours == 0
	if !is_outline || is_empty do return {}, false

	outline := Outline {
		outline = &slot.outline,
	}
	if font.synth_italic {
		skew := ft.FT_Matrix{1 << 16, c.long(SYNTHETIC_SKEW * (1 << 16)), 0, 1 << 16}
		ft.FT_Outline_Transform(outline.outline, &skew)
	}

	return outline, true
}

// Pixel box covering the outline at `scale` px per font unit, with a margin for antialiasing.
outline_box :: proc(glyph: Outline, scale, shift_x: f32) -> Cell_Box {
	lo := [2]f32{max(f32), max(f32)}
	hi := [2]f32{min(f32), min(f32)}

	points := glyph.outline.points[:glyph.outline.n_points]
	for point in points {
		lo = {min(lo.x, f32(point.x)), min(lo.y, f32(point.y))}
		hi = {max(hi.x, f32(point.x)), max(hi.y, f32(point.y))}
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
raster_outline :: proc(
	page: ^Shelf_Page,
	glyph: Outline,
	scale, shift_x: f32,
	x0, y0, x, y, w, h: i32,
) {
	freetype_only()

	source := glyph.outline
	point_count := int(source.n_points)
	if scratch.points.allocator.procedure == nil {
		scratch.points.allocator = state.allocator
		scratch.tags.allocator = state.allocator
		scratch.contours.allocator = state.allocator
	}

	resize(&scratch.points, point_count)
	resize(&scratch.tags, point_count)
	resize(&scratch.contours, int(source.n_contours))

	// 26.6 px with the cell's bottom-left at the origin: FreeType's bitmaps are y up from there.
	offset_x := (shift_x - f32(x0)) * 64
	offset_y := f32(y0 + h) * 64
	scale_26_6 := scale * 64

	for i in 0 ..< point_count {
		point := source.points[i]
		scaled_x := c.long(math.round(f32(point.x) * scale_26_6 + offset_x))
		scaled_y := c.long(math.round(f32(point.y) * scale_26_6 + offset_y))
		scratch.points[i] = {scaled_x, scaled_y}
	}

	copy(scratch.tags[:], source.tags[:point_count])
	copy(scratch.contours[:], source.contours[:source.n_contours])

	outline := ft.FT_Outline {
		n_contours = source.n_contours,
		n_points   = source.n_points,
		points     = raw_data(scratch.points),
		tags       = raw_data(scratch.tags),
		contours   = raw_data(scratch.contours),
	}

	// The rasteriser only writes covered spans: the recycled cell is cleared first.
	for row in y ..< y + h {
		row_start := int(row * page.size + x)
		for &pixel in page.data[row_start:][:w] {
			pixel = 0
		}
	}

	cell_start := int(y * page.size + x)
	target := ft.FT_Bitmap {
		rows       = c.uint(h),
		width      = c.uint(w),
		pitch      = c.int(page.size),
		buffer     = raw_data(page.data[cell_start:]),
		num_grays  = 256,
		pixel_mode = ft.FT_PIXEL_MODE_GRAY,
	}

	params := ft.FT_Raster_Params {
		target = &target,
		source = &outline,
		flags  = ft.FT_RASTER_FLAG_AA,
	}

	_ = ft.FT_Outline_Render(state.freetype, &outline, &params)
	page.dirty_y0 = min(page.dirty_y0, y)
	page.dirty_y1 = max(page.dirty_y1, y + h)
}
