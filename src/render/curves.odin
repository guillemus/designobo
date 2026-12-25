package renderer

import "app:prof"
import "base:runtime"
import "core:c"
import "core:math"
import "core:math/linalg"
import "core:mem"
import "core:slice"
import "libs:dui"
import ft "libs:dui/libs/freetype"

// Vector glyphs (Slug-style): each glyph's outline as quadratic Béziers in em units plus
// horizontal and vertical bands listing the curves that cross them, appended lazily per used
// (font, glyph) to two storage buffers. The glyph shader casts one ray per axis through the
// curves of the pixel's bands and integrates coverage analytically, so edges stay exact at any
// size. Drawn from VECTOR_MIN_EM device px per em up; below, the bitmap atlas (raster.odin).

VECTOR_MIN_EM :: 40
// The store restarts (at the start of a frame) once past either budget; visible glyphs are
// appended again on demand. Curves are vec4f (16 B), bands u32.
CURVE_BUDGET :: 1 << 20 // 16 MiB
BAND_BUDGET :: 4 << 20 // 16 MiB
MAX_BANDS :: 16
BAND_EPSILON :: 1.0 / 128 // em; bands overlap so float error at a band edge cannot drop a curve
CUBIC_TOLERANCE :: 1e-4 // em; max distance of the quadratic split from a cubic
MAX_CUBIC_SPLIT :: 8

NO_VECTOR :: max(u32) // cached marker: the glyph has no outline

Vector_Glyph :: struct {
	base:            u32, // record offset in `bands`
	bbox:            [4]f32, // em, x0, y0, x1, y1, y up
	uses_text_color: bool, // color glyphs: some layer is the text color
}

Glyph_Store :: struct {
	curves:      [dynamic][4]f32,
	bands:       [dynamic]u32,
	glyphs:      map[u64]Vector_Glyph,
	strokes:     map[Stroke_Key]Vector_Glyph, // outlines of -webkit-text-stroke
	colors:      map[u64]Vector_Glyph, // color glyph programs (colr.odin): base is in `bands`
	paints:      map[u64]u32, // CSS gradient paint records (paint.odin) in `bands`, by their words' hash
	curves_sent: int, // prefix of each array already on the GPU
	bands_sent:  int,
	curves_cap:  int, // GPU buffer sizes in elements, 0 = not created
	bands_cap:   int,
}

Stroke_Key :: struct {
	font:  u32,
	glyph: u32,
	width: f32, // em
}

STORE_CURVES :: 0
STORE_BANDS :: 1

@(private = "file")
Curve :: struct {
	at:         u32, // index of (p1, p2) in `curves`; p3 is the next element's xy
	p1, p2, p3: [2]f32,
}

@(private = "file")
Band_Entry :: struct {
	key: f32, // max coordinate along the ray
	at:  u32,
}

@(private = "file")
scratch: struct {
	curves:  [dynamic]Curve,
	outline: [dynamic]Curve, // the glyph's own, while its stroke is built into curves
	band:    [dynamic]Band_Entry,
}

glyph_store_init :: proc(store: ^Glyph_Store, allocator: mem.Allocator) {
	store.curves = make([dynamic][4]f32, 0, 1 << 14, allocator)
	store.bands = make([dynamic]u32, 0, 1 << 15, allocator)
	store.glyphs = make(map[u64]Vector_Glyph, 1024, allocator)
	store.strokes = make(map[Stroke_Key]Vector_Glyph, 64, allocator)
	store.colors = make(map[u64]Vector_Glyph, 64, allocator)
	store.paints = make(map[u64]u32, 64, allocator)
	scratch.curves = make([dynamic]Curve, 0, 256, allocator)
	scratch.outline = make([dynamic]Curve, 0, 256, allocator)
	scratch.band = make([dynamic]Band_Entry, 0, 256, allocator)
}

glyph_store_begin_frame :: proc(store: ^Glyph_Store) {
	if len(store.curves) > CURVE_BUDGET || len(store.bands) > BAND_BUDGET {
		clear(&store.curves)
		clear(&store.bands)
		clear(&store.glyphs)
		clear(&store.strokes)
		clear(&store.colors)
		clear(&store.paints)
		store.curves_sent = 0
		store.bands_sent = 0
		state.base_gen += 1
		resources_changed()
	}
}

glyph_store_upload :: proc(store: ^Glyph_Store) {
	upload :: proc(which: i32, data: rawptr, elem_size, count: int, sent, buffer_cap: ^int) {
		if count == sent^ do return

		if count > buffer_cap^ {
			// A bigger buffer starts empty: send everything.
			buffer_cap^ = max(count + count / 2, 1 << 12)
			sent^ = 0
		}

		unsent_offset := sent^ * elem_size
		unsent_data := rawptr(uintptr(data) + uintptr(unsent_offset))
		unsent_bytes := (count - sent^) * elem_size
		gpu_storage_upload(
			which,
			unsent_offset,
			unsent_data,
			unsent_bytes,
			buffer_cap^ * elem_size,
		)
		sent^ = count
	}

	upload(
		STORE_CURVES,
		raw_data(store.curves),
		size_of([4]f32),
		len(store.curves),
		&store.curves_sent,
		&store.curves_cap,
	)
	upload(
		STORE_BANDS,
		raw_data(store.bands),
		size_of(u32),
		len(store.bands),
		&store.bands_sent,
		&store.bands_cap,
	)
}

// Returns the glyph's curves, building them on first use. `ok` is false for blank glyphs;
// `pending` while the frame's raster budget is spent (the caller draws a bitmap meanwhile).
vector_glyph :: proc(
	store: ^Glyph_Store,
	font: int,
	glyph: u32,
) -> (
	vector: Vector_Glyph,
	ok, pending: bool,
) {
	key := u64(font) << 48 | u64(glyph)
	if cached, found := store.glyphs[key]; found {
		return cached, cached.base != NO_VECTOR, false
	}

	glyph_font := &state.fonts[font]
	if glyph_font.state != .Ready do return {}, false, false
	if raster_budget_spent(dui.UNIT_GLYPH) do return {}, false, true

	prof.zone("glyph curves")
	start_time := host_now()
	defer state.stats.raster_us += u32((host_now() - start_time) * 1000)
	dui.sched_unit_begin(sched, dui.UNIT_GLYPH)
	defer dui.sched_unit_end(sched)

	vector = vector_glyph_build(store, font, glyph)

	return vector, vector.base != NO_VECTOR, false
}

// vector_glyph without the budget check: the cached curves, else built now.
vector_glyph_build :: proc(store: ^Glyph_Store, font: int, glyph: u32) -> Vector_Glyph {
	key := u64(font) << 48 | u64(glyph)
	if cached, found := store.glyphs[key]; found {
		return cached
	}

	vector := Vector_Glyph {
		base = NO_VECTOR,
	}

	if outline, has_outline := glyph_outline(&state.fonts[font], glyph); has_outline {
		vector = build_vector(store, outline, state.fonts[font].em_per_unit)
	}

	store.glyphs[key] = vector

	return vector
}

// stroke_glyph is vector_glyph for the outline of a glyph stroked `width` em wide, centred on it.
stroke_glyph :: proc(
	store: ^Glyph_Store,
	font: int,
	glyph: u32,
	width: f32,
) -> (
	vector: Vector_Glyph,
	ok, pending: bool,
) {
	key := Stroke_Key{u32(font), glyph, width}
	if cached, found := store.strokes[key]; found {
		return cached, cached.base != NO_VECTOR, false
	}

	glyph_font := &state.fonts[font]
	if glyph_font.state != .Ready do return {}, false, false
	if raster_budget_spent(dui.UNIT_GLYPH) do return {}, false, true

	start_time := host_now()
	defer state.stats.raster_us += u32((host_now() - start_time) * 1000)
	dui.sched_unit_begin(sched, dui.UNIT_GLYPH)
	defer dui.sched_unit_end(sched)

	vector.base = NO_VECTOR
	if outline, has_outline := glyph_outline(glyph_font, glyph); has_outline {
		curves_start := len(store.curves)
		if outline_curves(store, outline, glyph_font.em_per_unit) {
			resize(&store.curves, curves_start)
			clear(&scratch.outline)
			append(&scratch.outline, ..scratch.curves[:])
			clear(&scratch.curves)
			stroke_curves(store, scratch.outline[:], width / 2)
			vector = vector_from_curves(store, curves_start)
		}
	}
	store.strokes[key] = vector

	return vector, vector.base != NO_VECTOR, false
}

// stroke_curves emits the stroke of a glyph's curves as closed pieces that all wind the same way, so
// that where they overlap they are filled once: one for each part of a curve and one for each join.
@(private = "file")
stroke_curves :: proc(store: ^Glyph_Store, outline: []Curve, reach: f32) {
	MITER_LIMIT :: 4
	SMOOTH_JOIN :: 1e-3 // sine of the turn under which there is no corner to fill
	MAX_TURN :: math.PI / 6 // of a part of a curve, whose offsets are quadratics too

	contour_start := 0
	for curve, i in outline {
		start_tangent := linalg.normalize0(curve.p2 - curve.p1)
		end_tangent := linalg.normalize0(curve.p3 - curve.p2)
		turn := math.acos(clamp(linalg.dot(start_tangent, end_tangent), -1, 1))
		part_count := max(int(math.ceil(turn / MAX_TURN)), 1)
		for part in 0 ..< part_count {
			from := f32(part) / f32(part_count)
			to := f32(part + 1) / f32(part_count)
			stroke_part(store, curve, from, to, reach)
		}

		next := i + 1
		if next == len(outline) || outline[next].p1 != curve.p3 {
			next = contour_start
			contour_start = i + 1
		}
		next_tangent := linalg.normalize0(outline[next].p2 - outline[next].p1)
		cross := linalg.cross(end_tangent, next_tangent)
		facing := linalg.dot(end_tangent, next_tangent)
		if abs(cross) < SMOOTH_JOIN && facing > 0 do continue

		// The corner is filled on its outer side, right of a left turn.
		side := reach
		if cross > 0 do side = -reach
		corner := curve.p3
		before := corner + side * curve_normal(end_tangent)
		after := corner + side * curve_normal(next_tangent)
		miter := 1 / math.sqrt(max((1 + facing) / 2, 1e-6))
		if miter > MITER_LIMIT {
			stroke_polygon(store, {corner, before, after})
			continue
		}

		middle := (before + after) / 2 - corner
		tip := corner + middle * miter * miter
		stroke_polygon(store, {corner, before, tip, after})
	}
}

@(private = "file")
curve_normal :: proc(tangent: [2]f32) -> [2]f32 {
	return {-tangent.y, tangent.x}
}

// stroke_part emits the stroke of a curve between two of its parameters.
@(private = "file")
stroke_part :: proc(store: ^Glyph_Store, curve: Curve, from, to, reach: f32) {
	curve_at :: proc(curve: Curve, t: f32) -> (point, normal: [2]f32) {
		point = (1 - t) * (1 - t) * curve.p1 + 2 * t * (1 - t) * curve.p2 + t * t * curve.p3
		tangent := linalg.lerp(curve.p2 - curve.p1, curve.p3 - curve.p2, t)
		return point, curve_normal(linalg.normalize0(tangent))
	}

	start, start_normal := curve_at(curve, from)
	end, end_normal := curve_at(curve, to)
	control := start + (to - from) * linalg.lerp(curve.p2 - curve.p1, curve.p3 - curve.p2, from)
	// The offset of the control point is where the tangents of the offset ends meet.
	between := (start_normal + end_normal) / 2
	control_offset := reach * between / max(linalg.dot(between, between), 1e-6)

	left_start := start + reach * start_normal
	left_end := end + reach * end_normal
	left_control := control + control_offset
	right_start := start - reach * start_normal
	right_end := end - reach * end_normal
	right_control := control - control_offset

	along := end - start
	left_turned := linalg.dot(left_end - left_start, along) <= 0
	right_turned := linalg.dot(right_end - right_start, along) <= 0
	if !left_turned && !right_turned {
		emit(store, right_start, right_control, right_end)
		emit(store, right_end, left_end, left_end)
		emit(store, left_end, left_control, left_start)
		emit(store, left_start, right_start, right_start)
		contour_end := [4]f32{right_start.x, right_start.y, 0, 0}
		append(&store.curves, contour_end)
		return
	}

	// Where the curve bends tighter than the stroke reaches, that side's ends cross: it is two
	// triangles, before the crossing and after.
	turned_start := left_start
	turned_end := left_end
	if left_turned {
		emit(store, start, right_start, right_start)
		emit(store, right_start, right_control, right_end)
		emit(store, right_end, end, end)
		emit(store, end, control, start)
	} else {
		turned_start = right_start
		turned_end = right_end
		emit(store, start, control, end)
		emit(store, end, left_end, left_end)
		emit(store, left_end, left_control, left_start)
		emit(store, left_start, start, start)
	}
	contour_end := [4]f32{start.x, start.y, 0, 0}
	append(&store.curves, contour_end)

	start_ray := turned_start - start
	end_ray := turned_end - end
	parallel := linalg.cross(start_ray, end_ray)
	if abs(parallel) < 1e-9 do return

	crossing := start + start_ray * linalg.cross(along, end_ray) / parallel
	stroke_polygon(store, {start, end, crossing})
	stroke_polygon(store, {crossing, turned_start, turned_end})
}

// stroke_polygon emits a closed polygon counterclockwise.
@(private = "file")
stroke_polygon :: proc(store: ^Glyph_Store, points: [][2]f32) {
	area: f32
	for point, i in points {
		area += linalg.cross(point, points[(i + 1) % len(points)])
	}
	if area < 0 do slice.reverse(points)

	for point, i in points {
		next := points[(i + 1) % len(points)]
		emit(store, point, next, next)
	}
	contour_end := [4]f32{points[0].x, points[0].y, 0, 0}
	append(&store.curves, contour_end)
}

// vector_span is how far left and right a glyph's outline reaches between two heights, em, y up;
// left is over right where it doesn't reach there.
vector_span :: proc(
	store: ^Glyph_Store,
	vector: Vector_Glyph,
	bottom, top: f32,
) -> (
	left, right: f32,
) {
	STEPS :: 8

	left, right = max(f32), min(f32)
	if vector.bbox[1] >= top || vector.bbox[3] <= bottom do return left, right

	band_count := int(store.bands[vector.base])
	headers := int(vector.base) + 2
	for band_index in 0 ..< band_count {
		first := store.bands[headers + 2 * band_index]
		count := store.bands[headers + 2 * band_index + 1]
		for at in store.bands[first:][:count] {
			p1 := store.curves[at].xy
			p2 := store.curves[at].zw
			p3 := store.curves[at + 1].xy
			if max(p1.y, p2.y, p3.y) <= bottom || min(p1.y, p2.y, p3.y) >= top do continue

			from := p1
			for step in 1 ..= STEPS {
				t := f32(step) / STEPS
				to := (1 - t) * (1 - t) * p1 + 2 * t * (1 - t) * p2 + t * t * p3
				defer from = to
				if max(from.y, to.y) <= bottom || min(from.y, to.y) >= top do continue

				for end in ([2]f32{bottom, top}) {
					if (from.y - end) * (to.y - end) >= 0 do continue

					x := from.x + (to.x - from.x) * (end - from.y) / (to.y - from.y)
					left = min(left, x)
					right = max(right, x)
				}
				for point in ([2][2]f32{from, to}) {
					if point.y <= bottom || point.y >= top do continue

					left = min(left, point.x)
					right = max(right, point.x)
				}
			}
		}
	}

	return left, right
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
OUTLINE_FUNCS := ft.FT_Outline_Funcs {
	move_to = proc "c" (to: ^ft.FT_Vector, user: rawptr) -> c.int {
		decompose := (^Decompose)(user)
		context = decompose.ctx

		if decompose.open do close_contour(decompose)

		point := [2]f32{f32(to.x), f32(to.y)} * decompose.scale
		decompose.start = point
		decompose.pen = point
		decompose.open = true

		return 0
	},
	line_to = proc "c" (to: ^ft.FT_Vector, user: rawptr) -> c.int {
		decompose := (^Decompose)(user)
		context = decompose.ctx

		point := [2]f32{f32(to.x), f32(to.y)} * decompose.scale
		emit(decompose.store, decompose.pen, point, point)
		decompose.pen = point

		return 0
	},
	conic_to = proc "c" (control, to: ^ft.FT_Vector, user: rawptr) -> c.int {
		decompose := (^Decompose)(user)
		context = decompose.ctx

		point := [2]f32{f32(to.x), f32(to.y)} * decompose.scale
		control_point := [2]f32{f32(control.x), f32(control.y)} * decompose.scale
		emit(decompose.store, decompose.pen, control_point, point)
		decompose.pen = point

		return 0
	},
	cubic_to = proc "c" (control1, control2, to: ^ft.FT_Vector, user: rawptr) -> c.int {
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
	curves_start := len(store.curves)
	if !outline_curves(store, outline, scale) do return {base = NO_VECTOR}

	return vector_from_curves(store, curves_start)
}

// outline_curves emits a glyph's outline, in em; false without one.
@(private = "file")
outline_curves :: proc(store: ^Glyph_Store, outline: Outline, scale: f32) -> bool {
	freetype_only()

	clear(&scratch.curves)
	curves_start := len(store.curves)

	// FreeType closes every contour with an explicit segment back to its start.
	decompose := Decompose {
		ctx   = context,
		store = store,
		scale = scale,
	}

	if ft.FT_Outline_Decompose(outline.outline, &OUTLINE_FUNCS, &decompose) != 0 {
		resize(&store.curves, curves_start)
		return false
	}

	if decompose.open do close_contour(&decompose)

	if len(scratch.curves) == 0 {
		resize(&store.curves, curves_start)
		return false
	}

	return true
}

// vector_from_curves is the glyph of the curves emitted since curves_start, with its bands.
@(private = "file")
vector_from_curves :: proc(store: ^Glyph_Store, curves_start: int) -> Vector_Glyph {
	curves := &scratch.curves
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
	extent := bbox_max - bbox_min
	if extent.x < MIN_EXTENT || extent.y < MIN_EXTENT {
		resize(&store.curves, curves_start)
		return {base = NO_VECTOR}
	}

	// More bands, fewer curves per pixel: one band per ~2 curves, up to MAX_BANDS per axis.
	band_count := clamp(len(curves) / 2, 1, MAX_BANDS)
	base := u32(len(store.bands))
	// The header's second word is unused; it keeps the bands' offsets the shader reads.
	append(&store.bands, u32(band_count), 0)

	headers_start := len(store.bands)
	resize(&store.bands, headers_start + 4 * band_count)

	for axis in 0 ..< 2 {
		// axis 0: horizontal bands (split along y, rays along +x); 1: vertical bands.
		across := 1 - axis
		band_size := (bbox_max[across] - bbox_min[across]) / f32(band_count)

		for band_index in 0 ..< band_count {
			band_start := bbox_min[across] + f32(band_index) * band_size - BAND_EPSILON
			band_end := band_start + band_size + 2 * BAND_EPSILON
			clear(&scratch.band)

			for curve in curves {
				// A straight line parallel to the ray never crosses it.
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

			// Descending along the ray, so the shader stops at the first curve behind the pixel.
			slice.sort_by(scratch.band[:], proc(a, b: Band_Entry) -> bool {return a.key > b.key})

			header := headers_start + 2 * (axis * band_count + band_index)
			store.bands[header] = u32(len(store.bands))
			store.bands[header + 1] = u32(len(scratch.band))

			for entry in scratch.band {
				append(&store.bands, entry.at)
			}
		}
	}

	return {base = base, bbox = {bbox_min.x, bbox_min.y, bbox_max.x, bbox_max.y}}
}

@(private = "file")
emit :: proc(store: ^Glyph_Store, p1, p2, p3: [2]f32) {
	if p1 == p3 && p2 == p3 {
		return
	}

	// A control point on an end point is a straight line. With the control point halfway its
	// derivative never vanishes, which the shader's edge slope needs.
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

// CFF outlines are cubic: split into n pieces (error bound ~ √3/36 |P3 − 3P2 + 3P1 − P0| / n³),
// each replaced by the quadratic through its end points and mid tangent.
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

		// Control point of the piece's quadratic: (3 (c1 + c2) − a − b) / 4 of its sub-cubic.
		tangent_scale := (t1 - t0) / 3
		c1 := prev + tangent(p0, p1, p2, p3, t0) * tangent_scale
		c2 := end - tangent(p0, p1, p2, p3, t1) * tangent_scale
		control := (3 * (c1 + c2) - prev - end) / 4

		emit(store, prev, control, end)
		prev = end
	}
}

// Deletes every key of a (font << shift | ...) map that belongs to `font`. Deleting while
// iterating a map is not allowed: collect a batch, delete, repeat.
delete_font_keys :: proc(keyed: ^map[u64]$V, shift: u64, font: int) {
	for {
		keys: [128]u64
		key_count := 0

		for key in keyed {
			if int(key >> shift) == font {
				keys[key_count] = key
				key_count += 1
				if key_count == len(keys) {
					break
				}
			}
		}

		for key in keys[:key_count] {
			delete_key(keyed, key)
		}

		if key_count < len(keys) do return
	}
}
