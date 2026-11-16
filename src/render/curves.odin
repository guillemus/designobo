package renderer

import "base:runtime"
import "core:c"
import "core:math"
import "core:mem"
import "core:slice"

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
	base: u32, // record offset in `bands`
	bbox: [4]f32, // em, x0, y0, x1, y1, y up
	fg:   bool, // color glyphs: some layer is the text color
}

Glyph_Store :: struct {
	curves:      [dynamic][4]f32,
	bands:       [dynamic]u32,
	glyphs:      map[u64]Vector_Glyph,
	colors:      map[u64]Vector_Glyph, // color glyph programs (colr.odin): base is in `bands`
	curves_sent: int, // prefix of each array already on the GPU
	bands_sent:  int,
	curves_cap:  int, // GPU buffer sizes in elements, 0 = not created
	bands_cap:   int,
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
	curves: [dynamic]Curve,
	band:   [dynamic]Band_Entry,
}

glyph_store_init :: proc(s: ^Glyph_Store, allocator: mem.Allocator) {
	s.curves = make([dynamic][4]f32, 0, 1 << 14, allocator)
	s.bands = make([dynamic]u32, 0, 1 << 15, allocator)
	s.glyphs = make(map[u64]Vector_Glyph, 1024, allocator)
	s.colors = make(map[u64]Vector_Glyph, 64, allocator)
	scratch.curves = make([dynamic]Curve, 0, 256, allocator)
	scratch.band = make([dynamic]Band_Entry, 0, 256, allocator)
}

glyph_store_begin_frame :: proc(s: ^Glyph_Store) {
	if len(s.curves) > CURVE_BUDGET || len(s.bands) > BAND_BUDGET {
		clear(&s.curves)
		clear(&s.bands)
		clear(&s.glyphs)
		clear(&s.colors)
		s.curves_sent, s.bands_sent = 0, 0
	}
}

// A new GPU device has no buffers: everything goes up again on the next upload.
glyph_store_drop :: proc(s: ^Glyph_Store) {
	s.curves_sent, s.bands_sent, s.curves_cap, s.bands_cap = 0, 0, 0, 0
}

glyph_store_upload :: proc(s: ^Glyph_Store) {
	upload :: proc(which: i32, data: rawptr, elem, n: int, sent, cap: ^int) {
		if n == sent^ {
			return
		}
		if n > cap^ {
			// A bigger buffer starts empty: send everything.
			cap^ = max(n + n / 2, 1 << 12)
			sent^ = 0
		}
		from := uintptr(data) + uintptr(sent^ * elem)
		gpu_storage_upload(which, sent^ * elem, rawptr(from), (n - sent^) * elem, cap^ * elem)
		sent^ = n
	}
	upload(STORE_CURVES, raw_data(s.curves), size_of([4]f32), len(s.curves), &s.curves_sent, &s.curves_cap)
	upload(STORE_BANDS, raw_data(s.bands), size_of(u32), len(s.bands), &s.bands_sent, &s.bands_cap)
}

glyph_store_forget_font :: proc(s: ^Glyph_Store, font: int) {
	delete_font_keys(&s.glyphs, 48, font)
	delete_font_keys(&s.colors, 48, font)
}

// Returns the glyph's curves, building them on first use. `ok` is false for blank glyphs;
// `pending` while the frame's raster budget is spent (the caller draws a bitmap meanwhile).
vector_glyph :: proc(s: ^Glyph_Store, font: int, glyph: u32) -> (vg: Vector_Glyph, ok, pending: bool) {
	key := u64(font) << 48 | u64(glyph)
	if cached, found := s.glyphs[key]; found {
		return cached, cached.base != NO_VECTOR, false
	}
	f := &st.fonts[font]
	if f.state != .Ready {
		return {}, false, false
	}
	if raster_budget_spent() {
		return {}, false, true
	}
	t0 := host_now()
	defer st.stats.raster_us += u32((host_now() - t0) * 1000)
	raster_noted()

	vg = vector_glyph_build(s, font, glyph)
	return vg, vg.base != NO_VECTOR, false
}

// vector_glyph without the budget check: the cached curves, else built now.
vector_glyph_build :: proc(s: ^Glyph_Store, font: int, glyph: u32) -> Vector_Glyph {
	key := u64(font) << 48 | u64(glyph)
	if cached, found := s.glyphs[key]; found {
		return cached
	}
	vg := Vector_Glyph {
		base = NO_VECTOR,
	}
	if outline, has := glyph_outline(&st.fonts[font], glyph); has {
		vg = build_vector(s, outline, st.fonts[font].inv_upem)
	}
	s.glyphs[key] = vg
	return vg
}

@(private = "file")
Decompose :: struct {
	ctx:        runtime.Context,
	s:          ^Glyph_Store,
	scale:      f32,
	pen, start: [2]f32,
	open:       bool,
}

@(private = "file")
close_contour :: proc(d: ^Decompose) {
	if d.pen != d.start {
		emit(d.s, d.pen, d.start, d.start)
	}
	append(&d.s.curves, [4]f32{d.start.x, d.start.y, 0, 0})
}

@(private = "file")
OUTLINE_FUNCS := FT_Outline_Funcs {
	move_to = proc "c" (to: ^FT_Vector, user: rawptr) -> c.int {
		d := (^Decompose)(user)
		context = d.ctx
		if d.open {
			close_contour(d)
		}
		p := [2]f32{f32(to.x), f32(to.y)} * d.scale
		d.start, d.pen, d.open = p, p, true
		return 0
	},
	line_to = proc "c" (to: ^FT_Vector, user: rawptr) -> c.int {
		d := (^Decompose)(user)
		context = d.ctx
		p := [2]f32{f32(to.x), f32(to.y)} * d.scale
		emit(d.s, d.pen, p, p)
		d.pen = p
		return 0
	},
	conic_to = proc "c" (control, to: ^FT_Vector, user: rawptr) -> c.int {
		d := (^Decompose)(user)
		context = d.ctx
		p := [2]f32{f32(to.x), f32(to.y)} * d.scale
		emit(d.s, d.pen, [2]f32{f32(control.x), f32(control.y)} * d.scale, p)
		d.pen = p
		return 0
	},
	cubic_to = proc "c" (c1, c2, to: ^FT_Vector, user: rawptr) -> c.int {
		d := (^Decompose)(user)
		context = d.ctx
		p := [2]f32{f32(to.x), f32(to.y)} * d.scale
		cubic_to_quads(d.s, d.pen, [2]f32{f32(c1.x), f32(c1.y)} * d.scale, [2]f32{f32(c2.x), f32(c2.y)} * d.scale, p)
		d.pen = p
		return 0
	},
}

@(private = "file")
build_vector :: proc(s: ^Glyph_Store, o: Outline, scale: f32) -> Vector_Glyph {
	curves := &scratch.curves
	clear(curves)
	curves_start := len(s.curves)

	// FreeType closes every contour with an explicit segment back to its start.
	d := Decompose {
		ctx   = context,
		s     = s,
		scale = scale,
	}
	if FT_Outline_Decompose(o.ol, &OUTLINE_FUNCS, &d) != 0 {
		resize(&s.curves, curves_start)
		return {base = NO_VECTOR}
	}
	if d.open {
		close_contour(&d)
	}
	if len(curves) == 0 {
		resize(&s.curves, curves_start)
		return {base = NO_VECTOR}
	}

	lo := [2]f32{max(f32), max(f32)}
	hi := [2]f32{min(f32), min(f32)}
	for c in curves {
		lo = {min(lo.x, c.p1.x, c.p2.x, c.p3.x), min(lo.y, c.p1.y, c.p2.y, c.p3.y)}
		hi = {max(hi.x, c.p1.x, c.p2.x, c.p3.x), max(hi.y, c.p1.y, c.p2.y, c.p3.y)}
	}
	if hi.x - lo.x < 1e-6 || hi.y - lo.y < 1e-6 {
		resize(&s.curves, curves_start)
		return {base = NO_VECTOR}
	}

	// More bands, fewer curves per pixel: one band per ~2 curves, up to MAX_BANDS per axis.
	nb := clamp(len(curves) / 2, 1, MAX_BANDS)
	base := u32(len(s.bands))
	// The header's second word is unused; it keeps the bands' offsets the shader reads.
	append(&s.bands, u32(nb), 0)
	headers := len(s.bands)
	resize(&s.bands, headers + 4 * nb)
	for axis in 0 ..< 2 {
		// axis 0: horizontal bands (split along y, rays along +x); 1: vertical bands.
		across := 1 - axis
		band := (hi[across] - lo[across]) / f32(nb)
		for b in 0 ..< nb {
			b0 := lo[across] + f32(b) * band - BAND_EPSILON
			b1 := b0 + band + 2 * BAND_EPSILON
			clear(&scratch.band)
			for c in curves {
				// A straight line parallel to the ray never crosses it.
				if c.p1[across] == c.p2[across] && c.p2[across] == c.p3[across] {
					continue
				}
				if max(c.p1[across], c.p2[across], c.p3[across]) < b0 ||
				   min(c.p1[across], c.p2[across], c.p3[across]) > b1 {
					continue
				}
				append(&scratch.band, Band_Entry{key = max(c.p1[axis], c.p2[axis], c.p3[axis]), at = c.at})
			}
			// Descending along the ray, so the shader stops at the first curve behind the pixel.
			slice.sort_by(scratch.band[:], proc(a, b: Band_Entry) -> bool {return a.key > b.key})
			s.bands[headers + 2 * (axis * nb + b)] = u32(len(s.bands))
			s.bands[headers + 2 * (axis * nb + b) + 1] = u32(len(scratch.band))
			for e in scratch.band {
				append(&s.bands, e.at)
			}
		}
	}
	return {base = base, bbox = {lo.x, lo.y, hi.x, hi.y}}
}

@(private = "file")
emit :: proc(s: ^Glyph_Store, p1, p2, p3: [2]f32) {
	if p1 == p3 && p2 == p3 {
		return
	}
	// A control point on an end point is a straight line. With the control point halfway its
	// derivative never vanishes, which the shader's edge slope needs.
	p2 := p2
	if p2 == p1 || p2 == p3 {
		p2 = (p1 + p3) * 0.5
	}
	at := u32(len(s.curves))
	append(&s.curves, [4]f32{p1.x, p1.y, p2.x, p2.y})
	append(&scratch.curves, Curve{at = at, p1 = p1, p2 = p2, p3 = p3})
}

// CFF outlines are cubic: split into n pieces (error bound ~ √3/36 |P3 − 3P2 + 3P1 − P0| / n³),
// each replaced by the quadratic through its end points and mid tangent.
@(private = "file")
cubic_to_quads :: proc(s: ^Glyph_Store, p0, p1, p2, p3: [2]f32) {
	d := p3 - 3 * p2 + 3 * p1 - p0
	err := math.sqrt(d.x * d.x + d.y * d.y) * (math.SQRT_THREE / 36)
	n := clamp(int(math.ceil(math.cbrt(err / CUBIC_TOLERANCE))), 1, MAX_CUBIC_SPLIT)
	at :: proc(p0, p1, p2, p3: [2]f32, t: f32) -> [2]f32 {
		u := 1 - t
		return u * u * u * p0 + 3 * u * u * t * p1 + 3 * u * t * t * p2 + t * t * t * p3
	}
	tangent :: proc(p0, p1, p2, p3: [2]f32, t: f32) -> [2]f32 {
		u := 1 - t
		return 3 * (u * u * (p1 - p0) + 2 * u * t * (p2 - p1) + t * t * (p3 - p2))
	}
	prev := p0
	for i in 1 ..= n {
		t0 := f32(i - 1) / f32(n)
		t1 := f32(i) / f32(n)
		end := i == n ? p3 : at(p0, p1, p2, p3, t1)
		// Control point of the piece's quadratic: (3 (c1 + c2) − a − b) / 4 of its sub-cubic.
		h := (t1 - t0) / 3
		c1 := prev + tangent(p0, p1, p2, p3, t0) * h
		c2 := end - tangent(p0, p1, p2, p3, t1) * h
		emit(s, prev, (3 * (c1 + c2) - prev - end) / 4, end)
		prev = end
	}
}

// Deletes every key of a (font << shift | ...) map that belongs to `font`. Deleting while
// iterating a map is not allowed: collect a batch, delete, repeat.
delete_font_keys :: proc(m: ^map[u64]$V, shift: u64, font: int) {
	for {
		keys: [128]u64
		k := 0
		for key in m {
			if int(key >> shift) == font {
				keys[k] = key
				k += 1
				if k == len(keys) {
					break
				}
			}
		}
		for key in keys[:k] {
			delete_key(m, key)
		}
		if k < len(keys) {
			return
		}
	}
}
