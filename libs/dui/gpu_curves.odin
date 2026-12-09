#+build !js
#+private
package dui

import "base:runtime"
import "core:c"
import "core:math"
import "core:slice"
import freetype "libs/freetype"

VECTOR_MIN_EM :: 40
CURVE_BUDGET :: 1 << 20
BAND_BUDGET :: 4 << 20
MAX_BANDS :: 16
BAND_EPSILON :: 1.0 / 128
CUBIC_TOLERANCE :: 1e-4
MAX_CUBIC_SPLIT :: 8

NO_VECTOR :: max(u32)

Vector_Glyph :: struct {
	base:            u32,
	bbox:            [4]f32,
	uses_text_color: bool,
}

Glyph_Store :: struct {
	curves:      [dynamic][4]f32,
	bands:       [dynamic]u32,
	glyphs:      map[u64]Vector_Glyph,
	colors:      map[u64]Vector_Glyph,
	gen:         u64,
	curves_sent: int,
	bands_sent:  int,
	curves_cap:  int,
	bands_cap:   int,
}

STORE_CURVES :: 0
STORE_BANDS :: 1

@(private = "file")
Curve :: struct {
	at:         u32,
	p1, p2, p3: [2]f32,
}

@(private = "file")
Band_Entry :: struct {
	key: f32,
	at:  u32,
}

@(private = "file")
scratch: struct {
	curves: [dynamic]Curve,
	band:   [dynamic]Band_Entry,
}

glyph_store_init :: proc(store: ^Glyph_Store) {
	store.curves = make([dynamic][4]f32, 0, 1 << 14)
	store.bands = make([dynamic]u32, 0, 1 << 15)
	store.glyphs = make(map[u64]Vector_Glyph, 1024)
	store.colors = make(map[u64]Vector_Glyph, 64)
	if scratch.curves == nil {
		scratch.curves = make([dynamic]Curve, 0, 256)
	}
	if scratch.band == nil {
		scratch.band = make([dynamic]Band_Entry, 0, 256)
	}
}

glyph_store_destroy :: proc(store: ^Glyph_Store) {
	delete(store.curves)
	delete(store.bands)
	delete(store.glyphs)
	delete(store.colors)
	// The scratch is shared by every window's store; appends make it again if another still draws.
	delete(scratch.curves)
	delete(scratch.band)
	scratch = {}
	colr_scratch_destroy()
}

glyph_store_reset :: proc(store: ^Glyph_Store) {
	clear(&store.curves)
	clear(&store.bands)
	clear(&store.glyphs)
	clear(&store.colors)
	store.curves_sent = 0
	store.bands_sent = 0
	store.gen += 1
}

glyph_store_begin_frame :: proc(store: ^Glyph_Store) {
	if len(store.curves) > CURVE_BUDGET || len(store.bands) > BAND_BUDGET {
		glyph_store_reset(store)
	}
}

glyph_store_upload :: proc(renderer: ^Renderer, store: ^Glyph_Store) {
	upload :: proc(
		renderer: ^Renderer,
		which: i32,
		data: rawptr,
		elem_size, count: int,
		sent, buffer_cap: ^int,
	) {
		if count == sent^ do return

		if count > buffer_cap^ {
			buffer_cap^ = max(count + count / 2, 1 << 12)
			sent^ = 0
		}

		unsent_offset := sent^ * elem_size
		unsent_data := rawptr(uintptr(data) + uintptr(unsent_offset))
		unsent_bytes := (count - sent^) * elem_size
		gpu_storage_upload(
			renderer,
			&renderer.storage[which],
			unsent_offset,
			unsent_data,
			unsent_bytes,
			buffer_cap^ * elem_size,
		)
		sent^ = count
	}

	upload(
		renderer,
		STORE_CURVES,
		raw_data(store.curves),
		size_of([4]f32),
		len(store.curves),
		&store.curves_sent,
		&store.curves_cap,
	)
	upload(
		renderer,
		STORE_BANDS,
		raw_data(store.bands),
		size_of(u32),
		len(store.bands),
		&store.bands_sent,
		&store.bands_cap,
	)
}

vector_glyph :: proc(
	renderer: ^Renderer,
	font: int,
	glyph: u32,
) -> (
	vector: Vector_Glyph,
	ok, pending: bool,
) {
	store := &renderer.store
	key := u64(font) << 48 | u64(glyph)
	if cached, found := store.glyphs[key]; found {
		return cached, cached.base != NO_VECTOR, false
	}

	if raster_budget_spent(renderer) do return {}, false, true

	sched_unit_begin(&renderer.sched, UNIT_GLYPH)
	defer sched_unit_end(&renderer.sched)

	vector = vector_glyph_build(store, font, &renderer.fonts.faces[font], glyph)
	return vector, vector.base != NO_VECTOR, false
}

vector_glyph_build :: proc(
	store: ^Glyph_Store,
	font: int,
	face: ^Face,
	glyph: u32,
) -> Vector_Glyph {
	key := u64(font) << 48 | u64(glyph)
	if cached, found := store.glyphs[key]; found {
		return cached
	}

	vector := Vector_Glyph {
		base = NO_VECTOR,
	}
	if outline, has_outline := glyph_outline(face, glyph); has_outline {
		vector = build_vector(store, outline, face.em_per_unit)
	}

	store.glyphs[key] = vector
	return vector
}

@(private = "file")
Decompose :: struct {
	ctx:        runtime.Context,
	store:      ^Glyph_Store,
	scale:      f32,
	pen, start: [2]f32,
	open:       bool,
}

@(private = "file")
close_contour :: proc(decompose: ^Decompose) {
	if decompose.pen != decompose.start {
		emit(decompose.store, decompose.pen, decompose.start, decompose.start)
	}

	contour_end := [4]f32{decompose.start.x, decompose.start.y, 0, 0}
	append(&decompose.store.curves, contour_end)
}

@(private = "file")
OUTLINE_FUNCS := freetype.FT_Outline_Funcs {
	move_to = proc "c" (to: ^freetype.FT_Vector, user: rawptr) -> c.int {
		decompose := (^Decompose)(user)
		context = decompose.ctx

		if decompose.open do close_contour(decompose)

		point := [2]f32{f32(to.x), f32(to.y)} * decompose.scale
		decompose.start = point
		decompose.pen = point
		decompose.open = true

		return 0
	},
	line_to = proc "c" (to: ^freetype.FT_Vector, user: rawptr) -> c.int {
		decompose := (^Decompose)(user)
		context = decompose.ctx

		point := [2]f32{f32(to.x), f32(to.y)} * decompose.scale
		emit(decompose.store, decompose.pen, point, point)
		decompose.pen = point

		return 0
	},
	conic_to = proc "c" (control, to: ^freetype.FT_Vector, user: rawptr) -> c.int {
		decompose := (^Decompose)(user)
		context = decompose.ctx

		point := [2]f32{f32(to.x), f32(to.y)} * decompose.scale
		control_point := [2]f32{f32(control.x), f32(control.y)} * decompose.scale
		emit(decompose.store, decompose.pen, control_point, point)
		decompose.pen = point

		return 0
	},
	cubic_to = proc "c" (control1, control2, to: ^freetype.FT_Vector, user: rawptr) -> c.int {
		decompose := (^Decompose)(user)
		context = decompose.ctx

		point := [2]f32{f32(to.x), f32(to.y)} * decompose.scale
		control_point1 := [2]f32{f32(control1.x), f32(control1.y)} * decompose.scale
		control_point2 := [2]f32{f32(control2.x), f32(control2.y)} * decompose.scale
		cubic_to_quads(decompose.store, decompose.pen, control_point1, control_point2, point)
		decompose.pen = point

		return 0
	},
}

@(private = "file")
build_vector :: proc(store: ^Glyph_Store, outline: Outline, scale: f32) -> Vector_Glyph {
	curves := &scratch.curves
	clear(curves)
	curves_start := len(store.curves)

	decompose := Decompose {
		ctx   = context,
		store = store,
		scale = scale,
	}

	if freetype.FT_Outline_Decompose(outline.outline, &OUTLINE_FUNCS, &decompose) != 0 {
		resize(&store.curves, curves_start)
		return {base = NO_VECTOR}
	}

	if decompose.open do close_contour(&decompose)

	if len(curves) == 0 {
		resize(&store.curves, curves_start)
		return {base = NO_VECTOR}
	}

	bbox_min := [2]f32{max(f32), max(f32)}
	bbox_max := [2]f32{min(f32), min(f32)}

	for curve in curves {
		bbox_min = {
			min(bbox_min.x, curve.p1.x, curve.p2.x, curve.p3.x),
			min(bbox_min.y, curve.p1.y, curve.p2.y, curve.p3.y),
		}
		bbox_max = {
			max(bbox_max.x, curve.p1.x, curve.p2.x, curve.p3.x),
			max(bbox_max.y, curve.p1.y, curve.p2.y, curve.p3.y),
		}
	}

	MIN_EXTENT :: 1e-6
	if bbox_max.x - bbox_min.x < MIN_EXTENT || bbox_max.y - bbox_min.y < MIN_EXTENT {
		resize(&store.curves, curves_start)
		return {base = NO_VECTOR}
	}

	band_count := clamp(len(curves) / 2, 1, MAX_BANDS)
	base := u32(len(store.bands))
	append(&store.bands, u32(band_count), 0)

	headers_start := len(store.bands)
	resize(&store.bands, headers_start + 4 * band_count)

	for axis in 0 ..< 2 {
		across := 1 - axis
		band_size := (bbox_max[across] - bbox_min[across]) / f32(band_count)

		for band_idx in 0 ..< band_count {
			band_start := bbox_min[across] + f32(band_idx) * band_size - BAND_EPSILON
			band_end := band_start + band_size + 2 * BAND_EPSILON
			clear(&scratch.band)

			for curve in curves {
				if curve.p1[across] == curve.p2[across] && curve.p2[across] == curve.p3[across] {
					continue
				}

				curve_low := min(curve.p1[across], curve.p2[across], curve.p3[across])
				curve_high := max(curve.p1[across], curve.p2[across], curve.p3[across])
				if curve_high < band_start || curve_low > band_end {
					continue
				}

				entry := Band_Entry {
					key = max(curve.p1[axis], curve.p2[axis], curve.p3[axis]),
					at  = curve.at,
				}
				append(&scratch.band, entry)
			}

			slice.sort_by(scratch.band[:], proc(a, b: Band_Entry) -> bool {return a.key > b.key})

			header_idx := headers_start + 2 * (axis * band_count + band_idx)
			store.bands[header_idx] = u32(len(store.bands))
			store.bands[header_idx + 1] = u32(len(scratch.band))

			for entry in scratch.band {
				append(&store.bands, entry.at)
			}
		}
	}

	return {base = base, bbox = {bbox_min.x, bbox_min.y, bbox_max.x, bbox_max.y}}
}

@(private = "file")
emit :: proc(store: ^Glyph_Store, p1, p2, p3: [2]f32) {
	if p1 == p3 && p2 == p3 do return

	p2 := p2
	if p2 == p1 || p2 == p3 {
		p2 = (p1 + p3) * 0.5
	}

	at := u32(len(store.curves))
	append(&store.curves, [4]f32{p1.x, p1.y, p2.x, p2.y})

	curve := Curve {
		at = at,
		p1 = p1,
		p2 = p2,
		p3 = p3,
	}
	append(&scratch.curves, curve)
}

@(private = "file")
cubic_to_quads :: proc(store: ^Glyph_Store, p0, p1, p2, p3: [2]f32) {
	third_difference := p3 - 3 * p2 + 3 * p1 - p0
	difference_length := math.sqrt(
		third_difference.x * third_difference.x + third_difference.y * third_difference.y,
	)
	error_bound := difference_length * (math.SQRT_THREE / 36)
	pieces_needed := int(math.ceil(math.cbrt(error_bound / CUBIC_TOLERANCE)))
	piece_count := clamp(pieces_needed, 1, MAX_CUBIC_SPLIT)

	point_at :: proc(p0, p1, p2, p3: [2]f32, t: f32) -> [2]f32 {
		u := 1 - t
		return u * u * u * p0 + 3 * u * u * t * p1 + 3 * u * t * t * p2 + t * t * t * p3
	}

	tangent :: proc(p0, p1, p2, p3: [2]f32, t: f32) -> [2]f32 {
		u := 1 - t
		return 3 * (u * u * (p1 - p0) + 2 * u * t * (p2 - p1) + t * t * (p3 - p2))
	}

	prev := p0
	for i in 1 ..= piece_count {
		t0 := f32(i - 1) / f32(piece_count)
		t1 := f32(i) / f32(piece_count)

		end := p3
		if i != piece_count {
			end = point_at(p0, p1, p2, p3, t1)
		}

		tangent_scale := (t1 - t0) / 3
		c1 := prev + tangent(p0, p1, p2, p3, t0) * tangent_scale
		c2 := end - tangent(p0, p1, p2, p3, t1) * tangent_scale
		control := (3 * (c1 + c2) - prev - end) / 4

		emit(store, prev, control, end)
		prev = end
	}
}
