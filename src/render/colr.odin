package renderer

import "../prof"
import "core:c"
import "core:math"
import "core:mem"

// Color glyphs (COLR v1, e.g. Noto Color Emoji): FreeType reads the glyph's paint graph, which is
// flattened here once per (font, glyph) into a small paint program appended to the glyph store's
// `bands` buffer. The fragment shader runs the program per pixel over one quad per glyph
// (`color_glyph` in gpu.odin): each layer is a glyph outline from the vector store (coverage as for
// vector text, no dilation) filled with a solid color or a gradient and composited in order, so
// emoji are exact at every zoom and fade as a whole with text opacity.
//
// Program words (u32; f = an f32's bits). Header: the absolute index past the ops, the index of
// the tile grid. The grid splits the glyph box into COLR_GRID² tiles, each listing the top-level
// ops and groups that reach it, so a pixel runs only those (flags with coats of arms have
// thousands of layers): box f×4, then per tile (first, count) into the list of op indices. Ops:
//   LAYER  op | kind << 4 | extend << 8 | stops << 16, band record (NO_VECTOR = fill the clip box),
//          bbox f×4 (em), G f×6 (em -> glyph em), glyph lo f×2, size f×2, px-per-em scale f×2,
//          then the paint: solid color (RGBA8, straight alpha) | foreground alpha f |
//          gradient P f×6 (em -> paint space, font units), geometry f×6, stops (offset f, RGBA8)×n
//   PUSH   op, jump past the group (0 = never skipped), bbox f×4: starts an empty layer
//   COMPOSITE  op | mode << 8: source = current layer, backdrop = popped, the result goes over
//          the next popped one (the layer the composite paints into)
//   CLIP   op, band record, bbox f×4, G f×6, lo f×2, size f×2, scale f×2: the current layer
//          masked by a glyph goes over the popped one
// Affines are (xx, yx, xy, yy, dx, dy): x' = xx·x + xy·y + dx, y' = yx·x + yy·y + dy, y up.

COLR_OP_LAYER :: 0
COLR_OP_PUSH :: 1
COLR_OP_COMPOSITE :: 2
COLR_OP_CLIP :: 3
COLR_SOLID :: 0
COLR_FOREGROUND :: 1
COLR_LINEAR :: 2
COLR_RADIAL :: 3
COLR_SWEEP :: 4
COLR_MAX_DEPTH :: 6 // nested groups; the shader's layer stack holds 8
COLR_MAX_STOPS :: 64
COLR_MAX_WORDS :: 1 << 18 // a malformed or absurd glyph is not drawn in color
COLR_MAX_PAINTS :: 1 << 14
COLR_GRID :: 16 // gpu.odin's color_glyph has the same
// Ops reach this far past their box through antialiasing when the grid is used (the shader
// loops over every op below 16 px per em).
COLR_GRID_MARGIN :: 1.0 / 16

Affine :: struct {
	xx, yx, xy, yy, dx, dy: f32,
}

AFFINE_IDENTITY :: Affine{1, 0, 0, 1, 0, 0}

// a after b
affine_mul :: proc(a, b: Affine) -> Affine {
	return {
		xx = a.xx * b.xx + a.xy * b.yx,
		yx = a.yx * b.xx + a.yy * b.yx,
		xy = a.xx * b.xy + a.xy * b.yy,
		yy = a.yx * b.xy + a.yy * b.yy,
		dx = a.xx * b.dx + a.xy * b.dy + a.dx,
		dy = a.yx * b.dx + a.yy * b.dy + a.dy,
	}
}

affine_inverse :: proc(a: Affine) -> (Affine, bool) {
	det := a.xx * a.yy - a.xy * a.yx
	if abs(det) < 1e-12 {
		return {}, false
	}

	inv := 1 / det
	r := Affine {
		xx = a.yy * inv,
		yx = -a.yx * inv,
		xy = -a.xy * inv,
		yy = a.xx * inv,
	}
	r.dx = -(r.xx * a.dx + r.xy * a.dy)
	r.dy = -(r.yx * a.dx + r.yy * a.dy)

	return r, true
}

affine_apply :: proc(a: Affine, p: [2]f32) -> [2]f32 {
	return {a.xx * p.x + a.xy * p.y + a.dx, a.yx * p.x + a.yy * p.y + a.dy}
}

@(private = "file")
Builder :: struct {
	s:       ^Glyph_Store,
	font:    int,
	f:       ^Font,
	upem:    f32,
	clip:    [4]f32, // em
	depth:   int, // paint graph recursion
	paints:  int,
	stack:   int, // layers pushed by open groups
	failed:  bool,
	fg:      bool, // a layer is the text color
	palette: []FT_Color,
	words:   ^[dynamic]u32, // the program, jumps relative to its start
}

// Per op of the program being built: the tiles it reaches (x0, y0, x1, y1; x0 > x1 = none).
@(private = "file")
scratch_tiles: [dynamic][4]i32

@(private = "file")
scratch_words: [dynamic]u32

@(private = "file")
EMPTY_BOX :: [4]f32{max(f32), max(f32), -max(f32), -max(f32)}

@(private = "file")
box_union :: proc(a, b: [4]f32) -> [4]f32 {
	return {min(a[0], b[0]), min(a[1], b[1]), max(a[2], b[2]), max(a[3], b[3])}
}

@(private = "file")
box_intersect :: proc(a, b: [4]f32) -> [4]f32 {
	return {max(a[0], b[0]), max(a[1], b[1]), min(a[2], b[2]), min(a[3], b[3])}
}

@(private = "file")
box_empty :: #force_inline proc(a: [4]f32) -> bool {
	return a[0] >= a[2] || a[1] >= a[3]
}

@(private = "file")
fixed :: #force_inline proc(v: c.long) -> f32 {
	return f32(v) / 65536
}

@(private = "file")
put :: #force_inline proc(b: ^Builder, w: u32) {
	append(b.words, w)
}

@(private = "file")
putf :: #force_inline proc(b: ^Builder, v: f32) {
	append(b.words, transmute(u32)v)
}

@(private = "file")
put_affine :: proc(b: ^Builder, a: Affine) {
	for v in ([6]f32{a.xx, a.yx, a.xy, a.yy, a.dx, a.dy}) {
		putf(b, v)
	}
}

@(private = "file")
put_box :: proc(b: ^Builder, box: [4]f32) {
	for v in box {
		putf(b, v)
	}
}

// Has the font COLR v1 paints? Version 0 (flat layers) is left monochrome.
font_has_colr :: proc(f: ^Font) -> bool {
	tag := c.ulong(hb_tag("COLR"))
	head: [4]byte
	n := c.ulong(4)

	if FT_Load_Sfnt_Table(f.face, tag, 0, raw_data(head[:]), &n) != 0 || head[1] < 1 {
		return false
	}

	// FreeType returns clip boxes at the face's size: one pixel per font unit (in 26.6).
	_ = FT_Set_Pixel_Sizes(f.face, c.uint(f.face.units_per_em), c.uint(f.face.units_per_em))
	return true
}

// Returns the glyph's paint program, building it on first use. `ok` is false when the glyph has
// no COLR paint (its outline is drawn instead); `pending` while the frame's raster budget is spent.
color_glyph :: proc(s: ^Glyph_Store, font: int, glyph: u32) -> (cg: Vector_Glyph, ok, pending: bool) {
	key := u64(font) << 48 | u64(glyph)
	if cached, found := s.colors[key]; found {
		return cached, cached.base != NO_VECTOR, false
	}

	f := &st.fonts[font]
	if f.state != .Ready {
		return {}, false, false
	}
	if raster_budget_spent(.Glyph) {
		return {}, false, true
	}

	prof.zone("color glyph raster")
	t0 := host_now()
	defer st.stats.raster_us += u32((host_now() - t0) * 1000)
	sched_unit_begin(.Glyph)
	defer sched_unit_end()

	cg = build_color(s, font, f, glyph)
	s.colors[key] = cg
	return cg, cg.base != NO_VECTOR, false
}

@(private = "file")
build_color :: proc(s: ^Glyph_Store, font: int, f: ^Font, glyph: u32) -> Vector_Glyph {
	root: FT_Opaque_Paint
	if !FT_Get_Color_Glyph_Paint(f.face, c.uint(glyph), FT_COLOR_NO_ROOT_TRANSFORM, &root) {
		return {base = NO_VECTOR}
	}

	data: FT_Palette_Data
	colors: [^]FT_Color
	if FT_Palette_Data_Get(f.face, &data) != 0 || FT_Palette_Select(f.face, 0, &colors) != 0 || colors == nil {
		return {base = NO_VECTOR}
	}

	if scratch_words == nil {
		scratch_words = make([dynamic]u32, 0, 4096, st.alloc)
		scratch_tiles = make([dynamic][4]i32, 0, 256, st.alloc)
	}

	clear(&scratch_words)
	b := Builder {
		s       = s,
		font    = font,
		f       = f,
		upem    = f32(f.face.units_per_em),
		clip    = EMPTY_BOX,
		palette = colors[:data.num_palette_entries],
		words   = &scratch_words,
	}

	corners: [4]FT_Vector
	if FT_Get_Color_Glyph_ClipBox(f.face, c.uint(glyph), &corners) {
		for v in corners {
			p := [2]f32{f32(v.x), f32(v.y)} / 64 * f.inv_upem
			b.clip = box_union(b.clip, {p.x, p.y, p.x, p.y})
		}
	}

	put(&b, 0)
	put(&b, 0)
	box := emit(&b, root, Affine{f.inv_upem, 0, 0, f.inv_upem, 0, 0})
	if !box_empty(b.clip) {
		box = box_intersect(box, b.clip)
	}

	if b.failed || box_empty(box) || len(scratch_words) > COLR_MAX_WORDS {
		return {base = NO_VECTOR}
	}

	// Relative jumps and the end become absolute indices in `bands`.
	base := u32(len(s.bands))
	scratch_words[0] = u32(len(scratch_words)) + base
	for at := 2; at < len(scratch_words); at += op_size(scratch_words[at]) {
		if scratch_words[at] & 15 == COLR_OP_PUSH && scratch_words[at + 1] != 0 {
			scratch_words[at + 1] += base
		}
	}

	build_grid(box, base)
	append(&s.bands, ..scratch_words[:])
	return {base = base, bbox = box, fg = b.fg}
}

@(private = "file")
op_size :: proc(w: u32) -> int {
	switch w & 15 {
	case COLR_OP_LAYER:
		return (w >> 4) & 15 >= COLR_LINEAR ? 30 + 2 * int(w >> 16) : 19
	case COLR_OP_PUSH:
		return 6
	case COLR_OP_COMPOSITE:
		return 1
	}
	return 18
}

// Lists, per tile, the ops a pixel there must run, at every depth: a layer whose box reaches the
// tile, and the PUSH / COMPOSITE / CLIP ops of the groups whose box does (with their parents').
@(private = "file")
build_grid :: proc(box: [4]f32, base: u32) {
	w := &scratch_words
	end := len(w)
	size := [2]f32{box[2] - box[0], box[3] - box[1]} / COLR_GRID

	tiles_of :: proc(b, box: [4]f32, size: [2]f32) -> [4]i32 {
		m: f32 = COLR_GRID_MARGIN
		if box_empty(b) {
			return {0, 0, COLR_GRID - 1, COLR_GRID - 1}
		}
		return {
			i32(clamp((b[0] - m - box[0]) / size.x, 0, COLR_GRID - 1)),
			i32(clamp((b[1] - m - box[1]) / size.y, 0, COLR_GRID - 1)),
			i32(clamp((b[2] + m - box[0]) / size.x, -1, COLR_GRID - 1)),
			i32(clamp((b[3] + m - box[1]) / size.y, -1, COLR_GRID - 1)),
		}
	}

	clip :: proc(a, b: [4]i32) -> [4]i32 {
		return {max(a[0], b[0]), max(a[1], b[1]), min(a[2], b[2]), min(a[3], b[3])}
	}

	// Tiles per op, through a stack of the open groups' tiles.
	clear(&scratch_tiles)
	groups: [16][4]i32
	depth := 0
	all := [4]i32{0, 0, COLR_GRID - 1, COLR_GRID - 1}
	ops := 0
	for at := 2; at < end; at += op_size(w[at]) {
		parent := depth > 0 ? groups[depth - 1] : all
		t: [4]i32
		switch w[at] & 15 {
		case COLR_OP_LAYER:
			t = clip(parent, tiles_of(word_box(w[:], at + 2), box, size))

		case COLR_OP_PUSH:
			t = clip(parent, tiles_of(word_box(w[:], at + 2), box, size))
			groups[min(depth, 15)] = t
			depth += 1

		case COLR_OP_COMPOSITE:
			t = parent
			depth -= 2
		case:
			t = parent
			depth -= 1
		}

		append(&scratch_tiles, t)
		ops += 1
	}

	w[1] = base + u32(len(w))
	for v in box {
		append(w, transmute(u32)v)
	}
	cells := len(w)
	resize(w, cells + 2 * COLR_GRID * COLR_GRID)

	for ty in 0 ..< i32(COLR_GRID) {
		for tx in 0 ..< i32(COLR_GRID) {
			cell := cells + 2 * int(ty * COLR_GRID + tx)
			w[cell] = base + u32(len(w))
			count: u32
			i := 0

			for at := 2; at < end; at += op_size(w[at]) {
				t := scratch_tiles[i]
				i += 1
				if t[0] <= tx && tx <= t[2] && t[1] <= ty && ty <= t[3] {
					append(w, base + u32(at))
					count += 1
				}
			}

			w[cell + 1] = count
		}
	}
}

@(private = "file")
word_box :: proc(w: []u32, at: int) -> [4]f32 {
	return {transmute(f32)w[at], transmute(f32)w[at + 1], transmute(f32)w[at + 2], transmute(f32)w[at + 3]}
}

// Emits the paint's layers, `m` mapping its space (font units) to em. Returns their bounds in em.
@(private = "file")
emit :: proc(b: ^Builder, op: FT_Opaque_Paint, m: Affine) -> [4]f32 {
	p: FT_COLR_Paint
	if b.failed || !FT_Get_Paint(b.f.face, op, &p) {
		return EMPTY_BOX
	}

	b.depth += 1
	defer b.depth -= 1
	b.paints += 1
	if b.depth > 64 || b.paints > COLR_MAX_PAINTS || len(b.words^) > COLR_MAX_WORDS {
		b.failed = true
		return EMPTY_BOX
	}

	switch p.format {
	case FT_COLR_PAINTFORMAT_COLR_LAYERS:
		box := EMPTY_BOX
		it := p.layers
		layer: FT_Opaque_Paint
		for FT_Get_Paint_Layers(b.f.face, &it, &layer) {
			box = box_union(box, emit(b, layer, m))
		}

		return box

	case FT_COLR_PAINTFORMAT_SOLID,
	     FT_COLR_PAINTFORMAT_LINEAR_GRADIENT,
	     FT_COLR_PAINTFORMAT_RADIAL_GRADIENT,
	     FT_COLR_PAINTFORMAT_SWEEP_GRADIENT:
		// A fill outside any glyph covers the clip box.
		if box_empty(b.clip) {
			return EMPTY_BOX
		}
		return emit_layer(b, {base = NO_VECTOR}, m, &p, m)

	case FT_COLR_PAINTFORMAT_GLYPH:
		vg := vector_glyph_build(b.s, b.font, u32(p.glyph.id))
		if vg.base == NO_VECTOR {
			return EMPTY_BOX
		}

		// Transforms down to a fill make one layer; anything else is a group masked by the glyph.
		fill, t, is_fill := follow_transforms(b, p.glyph.paint, m)
		if is_fill {
			return emit_layer(b, vg, m, &fill, t)
		}

		push := begin_group(b)
		box := box_intersect(emit(b, p.glyph.paint, m), glyph_box(b, vg, m))
		put(b, COLR_OP_CLIP)
		put_glyph(b, vg, m, box)
		end_group(b, push, box, 1)
		return box

	case FT_COLR_PAINTFORMAT_COLR_GLYPH:
		child: FT_Opaque_Paint
		if !FT_Get_Color_Glyph_Paint(b.f.face, p.colr_glyph, FT_COLOR_NO_ROOT_TRANSFORM, &child) {
			return EMPTY_BOX
		}
		return emit(b, child, m)

	case FT_COLR_PAINTFORMAT_TRANSFORM,
	     FT_COLR_PAINTFORMAT_TRANSLATE,
	     FT_COLR_PAINTFORMAT_SCALE,
	     FT_COLR_PAINTFORMAT_ROTATE,
	     FT_COLR_PAINTFORMAT_SKEW:
		child, t := paint_transform(&p)
		return emit(b, child, affine_mul(m, t))

	case FT_COLR_PAINTFORMAT_COMPOSITE:
		mode := u32(p.composite.mode)
		if mode == 3 { 	// source over needs no group
			box := emit(b, p.composite.backdrop, m)
			return box_union(box, emit(b, p.composite.source, m))
		}

		outer := begin_group(b)
		box := emit(b, p.composite.backdrop, m)
		inner := begin_group(b)
		box = box_union(box, emit(b, p.composite.source, m))
		put(b, COLR_OP_COMPOSITE | mode << 8)
		end_group(b, inner, EMPTY_BOX, 1)
		end_group(b, outer, box, 1)
		return box
	}

	return EMPTY_BOX
}

// The transform a paint applies to its child (child space -> paint space).
@(private = "file")
paint_transform :: proc(p: ^FT_COLR_Paint) -> (child: FT_Opaque_Paint, t: Affine) {
	around :: proc(t: Affine, cx, cy: f32) -> Affine {
		return affine_mul(Affine{1, 0, 0, 1, cx, cy}, affine_mul(t, Affine{1, 0, 0, 1, -cx, -cy}))
	}

	switch p.format {
	case FT_COLR_PAINTFORMAT_TRANSFORM:
		a := p.transform.affine
		return p.transform.paint, {fixed(a.xx), fixed(a.yx), fixed(a.xy), fixed(a.yy), fixed(a.dx), fixed(a.dy)}
	case FT_COLR_PAINTFORMAT_TRANSLATE:
		return p.translate.paint, {1, 0, 0, 1, fixed(p.translate.dx), fixed(p.translate.dy)}
	case FT_COLR_PAINTFORMAT_SCALE:
		s := p.scale
		return s.paint, around({fixed(s.sx), 0, 0, fixed(s.sy), 0, 0}, fixed(s.center_x), fixed(s.center_y))

	case FT_COLR_PAINTFORMAT_ROTATE:
		r := p.rotate
		a := fixed(r.angle) * math.PI
		co, si := math.cos(a), math.sin(a)
		return r.paint, around({co, si, -si, co, 0, 0}, fixed(r.center_x), fixed(r.center_y))

	case FT_COLR_PAINTFORMAT_SKEW:
		k := p.skew
		tx, ty := math.tan(fixed(k.ax) * math.PI), math.tan(fixed(k.ay) * math.PI)
		return k.paint, around({1, ty, -tx, 1, 0, 0}, fixed(k.center_x), fixed(k.center_y))
	}

	return {}, AFFINE_IDENTITY
}

// Follows transforms below a glyph down to a fill; `t` maps the fill's space to em.
@(private = "file")
follow_transforms :: proc(b: ^Builder, op: FT_Opaque_Paint, m: Affine) -> (fill: FT_COLR_Paint, t: Affine, ok: bool) {
	t = m
	cur := op

	for _ in 0 ..< 32 {
		if !FT_Get_Paint(b.f.face, cur, &fill) {
			return
		}

		switch fill.format {
		case FT_COLR_PAINTFORMAT_SOLID,
		     FT_COLR_PAINTFORMAT_LINEAR_GRADIENT,
		     FT_COLR_PAINTFORMAT_RADIAL_GRADIENT,
		     FT_COLR_PAINTFORMAT_SWEEP_GRADIENT:
			return fill, t, true

		case FT_COLR_PAINTFORMAT_TRANSFORM,
		     FT_COLR_PAINTFORMAT_TRANSLATE,
		     FT_COLR_PAINTFORMAT_SCALE,
		     FT_COLR_PAINTFORMAT_ROTATE,
		     FT_COLR_PAINTFORMAT_SKEW:
			child, pt := paint_transform(&fill)
			t = affine_mul(t, pt)
			cur = child
		case:
			return
		}
	}

	return
}

// Glyph em (the vector store's units) -> em, for a glyph drawn in paint space `m`.
@(private = "file")
glyph_to_em :: #force_inline proc(b: ^Builder, m: Affine) -> Affine {
	return affine_mul(m, Affine{b.upem, 0, 0, b.upem, 0, 0})
}

@(private = "file")
glyph_box :: proc(b: ^Builder, vg: Vector_Glyph, m: Affine) -> [4]f32 {
	fwd := glyph_to_em(b, m)
	box := EMPTY_BOX

	for corner in ([4][2]f32{{vg.bbox[0], vg.bbox[1]}, {vg.bbox[2], vg.bbox[1]}, {vg.bbox[0], vg.bbox[3]}, {vg.bbox[2], vg.bbox[3]}}) {
		p := affine_apply(fwd, corner)
		box = box_union(box, {p.x, p.y, p.x, p.y})
	}

	return box
}

// Band record, bbox, G, glyph lo and size, px-per-em scale: 17 words.
@(private = "file")
put_glyph :: proc(b: ^Builder, vg: Vector_Glyph, m: Affine, box: [4]f32) {
	put(b, vg.base)
	put_box(b, box)

	if vg.base == NO_VECTOR {
		put_affine(b, AFFINE_IDENTITY)
		for _ in 0 ..< 6 {
			putf(b, 0)
		}
		return
	}

	fwd := glyph_to_em(b, m)
	g, ok := affine_inverse(fwd)
	if !ok {
		b.failed = true
	}

	put_affine(b, g)
	putf(b, vg.bbox[0])
	putf(b, vg.bbox[1])
	putf(b, vg.bbox[2] - vg.bbox[0])
	putf(b, vg.bbox[3] - vg.bbox[1])

	// Device px per glyph em along the glyph's axes, per device px per em.
	putf(b, math.sqrt(fwd.xx * fwd.xx + fwd.yx * fwd.yx))
	putf(b, math.sqrt(fwd.xy * fwd.xy + fwd.yy * fwd.yy))
}

@(private = "file")
begin_group :: proc(b: ^Builder) -> int {
	b.stack += 1
	if b.stack > 8 {
		b.failed = true
	}

	at := len(b.words)
	put(b, COLR_OP_PUSH)
	put(b, 0)
	put_box(b, EMPTY_BOX)

	return at
}

// Closes a group: `pops` layers come off the stack, and pixels outside `box` skip the group
// (an empty box: never skipped).
@(private = "file")
end_group :: proc(b: ^Builder, at: int, box: [4]f32, pops: int) {
	b.stack -= pops
	if box_empty(box) {
		return
	}
	b.words[at + 1] = u32(len(b.words))

	for v, i in box {
		b.words[at + 2 + i] = transmute(u32)v
	}
}

@(private = "file")
palette_color :: proc(b: ^Builder, ci: FT_Color_Index) -> (rgba: u32, foreground: bool) {
	alpha := clamp(f32(ci.alpha) / 16384, 0, 1)
	if ci.palette_index == 0xFFFF || int(ci.palette_index) >= len(b.palette) {
		return u32(alpha * 255 + 0.5) << 24, ci.palette_index == 0xFFFF
	}

	col := b.palette[ci.palette_index]
	a := u32(f32(col.a) * alpha + 0.5)
	return u32(col.r) | u32(col.g) << 8 | u32(col.b) << 16 | a << 24, false
}

@(private = "file")
emit_layer :: proc(b: ^Builder, vg: Vector_Glyph, m: Affine, fill: ^FT_COLR_Paint, t: Affine) -> [4]f32 {
	box := vg.base == NO_VECTOR ? b.clip : glyph_box(b, vg, m)

	if !box_empty(b.clip) {
		box = box_intersect(box, b.clip)
	}

	if box_empty(box) {
		return EMPTY_BOX
	}

	if fill.format == FT_COLR_PAINTFORMAT_SOLID {
		rgba, fg := palette_color(b, fill.solid)
		b.fg = b.fg || fg
		put(b, COLR_OP_LAYER | (fg ? COLR_FOREGROUND : COLR_SOLID) << 4)
		put_glyph(b, vg, m, box)
		if fg {
			putf(b, f32(rgba >> 24) / 255)
		} else {
			put(b, rgba)
		}
		return box
	}

	line: FT_Color_Line
	kind: u32
	geo: [6]f32
	switch fill.format {
	case FT_COLR_PAINTFORMAT_LINEAR_GRADIENT:
		g := fill.linear
		line, kind = g.line, COLR_LINEAR
		p0 := [2]f32{fixed(g.p0.x), fixed(g.p0.y)}
		p1 := [2]f32{fixed(g.p1.x), fixed(g.p1.y)}
		p2 := [2]f32{fixed(g.p2.x), fixed(g.p2.y)}

		// The gradient runs from p0 towards p1 projected onto the normal of p0→p2.
		d := p1 - p0
		r := p2 - p0
		if rr := r.x * r.x + r.y * r.y; rr > 1e-6 {
			n := [2]f32{-r.y, r.x}
			d = n * (d.x * n.x + d.y * n.y) / rr
		}

		dd := d.x * d.x + d.y * d.y
		if dd < 1e-9 {
			return EMPTY_BOX
		}
		geo = {p0.x, p0.y, d.x / dd, d.y / dd, 0, 0}

	case FT_COLR_PAINTFORMAT_RADIAL_GRADIENT:
		g := fill.radial
		line, kind = g.line, COLR_RADIAL
		geo = {fixed(g.c0.x), fixed(g.c0.y), fixed(g.r0), fixed(g.c1.x), fixed(g.c1.y), fixed(g.r1)}

	case:
		g := fill.sweep
		line, kind = g.line, COLR_SWEEP
		geo = {fixed(g.center.x), fixed(g.center.y), fixed(g.start) * 180, fixed(g.end) * 180, 0, 0}
	}

	Stop :: struct {
		offset: f32,
		rgba:   u32,
	}
	stops: [COLR_MAX_STOPS]Stop
	n := 0
	stop: FT_Color_Stop
	it := line.stops

	for n < COLR_MAX_STOPS && FT_Get_Colorline_Stops(b.f.face, &stop, &it) {
		rgba, _ := palette_color(b, stop.color)
		s := Stop{fixed(stop.stop_offset), rgba}

		// Stops are meant to be sorted; keep equal offsets in order (hard edges).
		i := n
		for i > 0 && stops[i - 1].offset > s.offset {
			stops[i] = stops[i - 1]
			i -= 1
		}
		stops[i] = s
		n += 1
	}

	if n == 0 {
		return EMPTY_BOX
	}

	inv, ok := affine_inverse(t)
	if !ok {
		return EMPTY_BOX
	}

	put(b, COLR_OP_LAYER | kind << 4 | u32(clamp(line.extend, 0, 2)) << 8 | u32(n) << 16)
	put_glyph(b, vg, m, box)
	put_affine(b, inv)
	for v in geo {
		putf(b, v)
	}

	for s in stops[:n] {
		putf(b, s.offset)
		put(b, s.rgba)
	}

	return box
}

// Small color glyphs are drawn once into RGBA atlas cells by the same shader (an offscreen pass
// per page, `gpu_texture_pass`) and then drawn as textured quads: a flag's coat of arms is ~1,000
// tiny layers, which per pixel and per frame would cost milliseconds of GPU. Cells are keyed by
// (font, glyph, size bucket) like the glyph atlas; from COLOR_CELL_MAX_EM up, and while a frame has no
// room left for deferrable work, the program runs on screen directly (the same pixels). Color glyphs sit
// on whole device pixels on both paths, so the switch moves nothing.
COLOR_CELL_MAX_EM :: 128
COLOR_PAGE_SIZE :: 1024
COLOR_MAX_PAGES :: 8 // 32 MiB of GPU memory at most
COLOR_MAX_ENTRIES :: 20_000

Color_Atlas :: struct {
	using shelf: Shelf_Pages,
	entries:     map[u64]Glyph_Entry,
	latest:      map[u64]u64, // (font, glyph) -> key of the newest cell, reused while zooming
	jobs:        [dynamic]Color_Job,
	pass:        [dynamic]Instance,
}

Color_Job :: struct {
	page: int,
	inst: Instance,
}

color_atlas_init :: proc(a: ^Color_Atlas, allocator: mem.Allocator) {
	shelf_pages_init(&a.shelf, COLOR_MAX_PAGES, COLOR_PAGE_SIZE, TEX_RGBA8, false, allocator)
	a.entries = make(map[u64]Glyph_Entry, 256, allocator)
	a.latest = make(map[u64]u64, 256, allocator)
	a.jobs = make([dynamic]Color_Job, 0, 64, allocator)
	a.pass = make([dynamic]Instance, 0, 64, allocator)
}

color_atlas_drop :: proc(a: ^Color_Atlas) {
	shelf_pages_drop(&a.shelf)
	clear(&a.entries)
	clear(&a.latest)
	clear(&a.jobs)
}

color_atlas_begin_frame :: proc(a: ^Color_Atlas) {
	if len(a.entries) > COLOR_MAX_ENTRIES {
		clear(&a.entries)
		clear(&a.latest)
		shelf_pages_reset(&a.shelf)
	}
}

color_atlas_forget_font :: proc(a: ^Color_Atlas, font: int) {
	delete_font_keys(&a.entries, 48, font)
	delete_font_keys(&a.latest, 32, font)
}

// The cell for the glyph at `em` device px, queued for drawing when new. `ok` is false when the
// caller should run the program on screen instead (no room, or this frame's quota is used).
color_cell :: proc(
	a: ^Color_Atlas,
	font: int,
	glyph: u32,
	cg: Vector_Glyph,
	em: f32,
	fg: Color,
) -> (
	e: Glyph_Entry,
	ok: bool,
) {
	size, q := glyph_bucket(em)
	key := u64(font) << 48 | u64(glyph) << 24 | u64(q)

	if cg.fg {
		// Foreground layers bake the text color in.
		key ~= u64(fg.r) << 40 ~ u64(fg.g) << 32 ~ u64(fg.b) << 24 ~ 1 << 63
	}

	if cached, found := a.entries[key]; found && a.pages[cached.page].gen == cached.gen {
		a.pages[cached.page].last_frame = st.frame_index
		return cached, true
	}

	if latest_key, found := a.latest[u64(font) << 32 | u64(glyph)]; found && st.zooming {
		if cached, found2 := a.entries[latest_key];
		   found2 && a.pages[cached.page].gen == cached.gen && zoom_reuse(size, cached.size) {
			a.pages[cached.page].last_frame = st.frame_index
			st.more_frames = true
			return cached, true
		}
	}

	if raster_budget_spent(.Color) {
		return {}, false
	}
	sched_unit_begin(.Color)
	defer sched_unit_end()

	b := cg.bbox
	x0, x1 := i32(math.floor(b[0] * size)) - 1, i32(math.ceil(b[2] * size)) + 1
	y0, y1 := i32(math.floor(-b[3] * size)) - 1, i32(math.ceil(-b[1] * size)) + 1
	w, h := x1 - x0, y1 - y0
	page, x, y, allocated := shelf_alloc(&a.shelf, w, h)
	if !allocated {
		return {}, false
	}

	p := &a.pages[page]
	p.last_frame = st.frame_index
	cell_fg := fg
	cell_fg.a = 255

	append(
		&a.jobs,
		Color_Job {
			page,
			Instance {
				rect = {f32(x), f32(y), f32(w), f32(h)},
				clip = NO_CLIP,
				uv = {f32(x0) / size, f32(-y0) / size, f32(x1) / size, f32(-y1) / size},
				color0 = cell_fg,
				params = {0, 0, 0, 1},
				meta = {u8(Instance_Kind.Color), 0, 0, 0},
				extra = {u16(cg.base), u16(cg.base >> 16)},
			},
		},
	)

	e = {
		page = u16(page),
		gen  = p.gen,
		x    = u16(x),
		y    = u16(y),
		w    = u16(w),
		h    = u16(h),
		ox   = i16(x0),
		oy   = i16(y0),
		size = size,
	}

	a.entries[key] = e
	a.latest[u64(font) << 32 | u64(glyph)] = key
	return e, true
}

// Draws the cells queued this frame into their pages, before the pass that samples them.
color_atlas_render :: proc(a: ^Color_Atlas) {
	for &p, page in a.pages {
		clear(&a.pass)
		for job in a.jobs {
			if job.page == page {
				append(&a.pass, job.inst)
			}
		}

		if len(a.pass) > 0 {
			gpu_texture_pass(p.texture, raw_data(a.pass), len(a.pass) * size_of(Instance), i32(len(a.pass)))
		}
	}

	clear(&a.jobs)
}
