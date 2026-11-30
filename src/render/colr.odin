package renderer

import "app:prof"
import "core:c"
import "core:math"
import "core:mem"
import "libs:dui"
import ft "libs:dui/libs/freetype"
import hb "libs:dui/libs/harfbuzz"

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

@(private = "file")
COLR_SOLID_LAYER_WORDS :: 19
@(private = "file")
COLR_GRADIENT_LAYER_WORDS :: 30
@(private = "file")
COLR_PUSH_WORDS :: 6
@(private = "file")
COLR_COMPOSITE_WORDS :: 1
@(private = "file")
COLR_CLIP_WORDS :: 18
@(private = "file")
COLR_MAX_PAINT_DEPTH :: 64
@(private = "file")
COLR_MAX_TRANSFORMS :: 32
@(private = "file")
COLR_LAYER_STACK :: 8
@(private = "file")
COLR_COMPOSITE_SRC_OVER :: 3
@(private = "file")
COLR_FOREGROUND_INDEX :: 0xFFFF

@(private = "file")
Builder :: struct {
	store:           ^Glyph_Store,
	font_index:      int,
	font:            ^Font,
	upem:            f32,
	clip:            [4]f32, // em
	depth:           int, // paint graph recursion
	paints:          int,
	stack:           int, // layers pushed by open groups
	failed:          bool,
	uses_text_color: bool, // a layer is the text color
	palette:         []ft.FT_Color,
	words:           ^[dynamic]u32, // the program, jumps relative to its start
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
put :: #force_inline proc(builder: ^Builder, word: u32) {
	append(builder.words, word)
}

@(private = "file")
put_f32 :: #force_inline proc(builder: ^Builder, value: f32) {
	append(builder.words, transmute(u32)value)
}

@(private = "file")
put_affine :: proc(builder: ^Builder, a: Xform) {
	values := [6]f32{a.scale, a.yx, a.xy, a.scale_y, a.offset_x, a.offset_y}
	for value in values {
		put_f32(builder, value)
	}
}

@(private = "file")
put_box :: proc(builder: ^Builder, box: [4]f32) {
	for value in box {
		put_f32(builder, value)
	}
}

// Has the font COLR v1 paints? Version 0 (flat layers) is left monochrome.
font_has_colr :: proc(font: ^Font) -> bool {
	tag := c.ulong(hb.hb_tag("COLR"))
	head: [4]byte
	head_size := c.ulong(4)

	load_err := ft.FT_Load_Sfnt_Table(font.face, tag, 0, raw_data(head[:]), &head_size)
	if load_err != 0 || head[1] < 1 {
		return false
	}

	// FreeType returns clip boxes at the face's size: one pixel per font unit (in 26.6).
	units_per_em := c.uint(font.face.units_per_em)
	_ = ft.FT_Set_Pixel_Sizes(font.face, units_per_em, units_per_em)

	return true
}

// Returns the glyph's paint program, building it on first use. `ok` is false when the glyph has
// no COLR paint (its outline is drawn instead); `pending` while the frame's raster budget is spent.
color_glyph :: proc(
	store: ^Glyph_Store,
	font: int,
	glyph: u32,
) -> (
	program: Vector_Glyph,
	ok, pending: bool,
) {
	key := u64(font) << 48 | u64(glyph)
	if cached, found := store.colors[key]; found {
		return cached, cached.base != NO_VECTOR, false
	}

	loaded_font := &state.fonts[font]
	if loaded_font.state != .Ready do return {}, false, false

	if raster_budget_spent(dui.UNIT_GLYPH) do return {}, false, true

	prof.zone("color glyph raster")
	raster_start := host_now()
	defer state.stats.raster_us += u32((host_now() - raster_start) * 1000)
	dui.sched_unit_begin(sched, dui.UNIT_GLYPH)
	defer dui.sched_unit_end(sched)

	program = build_color(store, font, loaded_font, glyph)
	store.colors[key] = program

	return program, program.base != NO_VECTOR, false
}

@(private = "file")
build_color :: proc(
	store: ^Glyph_Store,
	font_index: int,
	font: ^Font,
	glyph: u32,
) -> Vector_Glyph {
	root: ft.FT_Opaque_Paint
	if !ft.FT_Get_Color_Glyph_Paint(
		font.face,
		c.uint(glyph),
		ft.FT_COLOR_NO_ROOT_TRANSFORM,
		&root,
	) {
		return {base = NO_VECTOR}
	}

	palette_data: ft.FT_Palette_Data
	if ft.FT_Palette_Data_Get(font.face, &palette_data) != 0 {
		return {base = NO_VECTOR}
	}

	colors: [^]ft.FT_Color
	if ft.FT_Palette_Select(font.face, 0, &colors) != 0 || colors == nil {
		return {base = NO_VECTOR}
	}

	if scratch_words == nil {
		scratch_words = make([dynamic]u32, 0, 4096, state.allocator)
		scratch_tiles = make([dynamic][4]i32, 0, 256, state.allocator)
	}

	clear(&scratch_words)
	builder := Builder {
		store      = store,
		font_index = font_index,
		font       = font,
		upem       = f32(font.face.units_per_em),
		clip       = EMPTY_BOX,
		palette    = colors[:palette_data.num_palette_entries],
		words      = &scratch_words,
	}

	corners: [4]ft.FT_Vector
	if ft.FT_Get_Color_Glyph_ClipBox(font.face, c.uint(glyph), &corners) {
		for corner in corners {
			point := [2]f32{f32(corner.x), f32(corner.y)} / 64 * font.em_per_unit
			builder.clip = box_union(builder.clip, {point.x, point.y, point.x, point.y})
		}
	}

	put(&builder, 0)
	put(&builder, 0)
	root_to_em := Xform {
		scale   = font.em_per_unit,
		scale_y = font.em_per_unit,
	}
	box := emit(&builder, root, root_to_em)
	if !box_empty(builder.clip) {
		box = box_intersect(box, builder.clip)
	}

	too_long := len(scratch_words) > COLR_MAX_WORDS
	if builder.failed || box_empty(box) || too_long {
		return {base = NO_VECTOR}
	}

	// Relative jumps and the end become absolute indices in `bands`.
	base := u32(len(store.bands))
	scratch_words[0] = u32(len(scratch_words)) + base
	for op_idx := 2; op_idx < len(scratch_words); op_idx += op_size(scratch_words[op_idx]) {
		is_push := scratch_words[op_idx] & 15 == COLR_OP_PUSH
		if is_push && scratch_words[op_idx + 1] != 0 {
			scratch_words[op_idx + 1] += base
		}
	}

	build_grid(box, base)
	append(&store.bands, ..scratch_words[:])

	program := Vector_Glyph {
		base            = base,
		bbox            = box,
		uses_text_color = builder.uses_text_color,
	}
	return program
}

@(private = "file")
op_size :: proc(word: u32) -> int {
	switch word & 15 {
	case COLR_OP_LAYER:
		kind := (word >> 4) & 15
		if kind >= COLR_LINEAR {
			stop_count := int(word >> 16)
			return COLR_GRADIENT_LAYER_WORDS + 2 * stop_count
		}
		return COLR_SOLID_LAYER_WORDS

	case COLR_OP_PUSH:
		return COLR_PUSH_WORDS

	case COLR_OP_COMPOSITE:
		return COLR_COMPOSITE_WORDS
	}

	return COLR_CLIP_WORDS
}

// Lists, per tile, the ops a pixel there must run, at every depth: a layer whose box reaches the
// tile, and the PUSH / COMPOSITE / CLIP ops of the groups whose box does (with their parents').
@(private = "file")
build_grid :: proc(box: [4]f32, base: u32) {
	words := &scratch_words
	ops_end := len(words)
	tile_size := [2]f32{box[2] - box[0], box[3] - box[1]} / COLR_GRID

	tiles_of :: proc(op_box, grid_box: [4]f32, tile_size: [2]f32) -> [4]i32 {
		margin: f32 = COLR_GRID_MARGIN
		if box_empty(op_box) {
			return {0, 0, COLR_GRID - 1, COLR_GRID - 1}
		}

		return {
			i32(clamp((op_box[0] - margin - grid_box[0]) / tile_size.x, 0, COLR_GRID - 1)),
			i32(clamp((op_box[1] - margin - grid_box[1]) / tile_size.y, 0, COLR_GRID - 1)),
			i32(clamp((op_box[2] + margin - grid_box[0]) / tile_size.x, -1, COLR_GRID - 1)),
			i32(clamp((op_box[3] + margin - grid_box[1]) / tile_size.y, -1, COLR_GRID - 1)),
		}
	}

	clip_tiles :: proc(a, b: [4]i32) -> [4]i32 {
		return {max(a[0], b[0]), max(a[1], b[1]), min(a[2], b[2]), min(a[3], b[3])}
	}

	// Tiles per op, through a stack of the open groups' tiles.
	clear(&scratch_tiles)
	groups: [16][4]i32
	depth := 0
	all_tiles := [4]i32{0, 0, COLR_GRID - 1, COLR_GRID - 1}
	for op_idx := 2; op_idx < ops_end; op_idx += op_size(words[op_idx]) {
		parent_tiles := all_tiles
		if depth > 0 {
			parent_tiles = groups[depth - 1]
		}

		op_tiles: [4]i32
		switch words[op_idx] & 15 {
		case COLR_OP_LAYER:
			op_box := word_box(words[:], op_idx + 2)
			op_tiles = clip_tiles(parent_tiles, tiles_of(op_box, box, tile_size))

		case COLR_OP_PUSH:
			op_box := word_box(words[:], op_idx + 2)
			op_tiles = clip_tiles(parent_tiles, tiles_of(op_box, box, tile_size))
			groups[min(depth, 15)] = op_tiles
			depth += 1

		case COLR_OP_COMPOSITE:
			op_tiles = parent_tiles
			depth -= 2

		case:
			op_tiles = parent_tiles
			depth -= 1
		}

		append(&scratch_tiles, op_tiles)
	}

	words[1] = base + u32(len(words))
	for value in box {
		append(words, transmute(u32)value)
	}

	cells_start := len(words)
	resize(words, cells_start + 2 * COLR_GRID * COLR_GRID)

	for tile_y in 0 ..< i32(COLR_GRID) {
		for tile_x in 0 ..< i32(COLR_GRID) {
			cell := cells_start + 2 * int(tile_y * COLR_GRID + tile_x)
			words[cell] = base + u32(len(words))
			count: u32
			op_index := 0

			for op_idx := 2; op_idx < ops_end; op_idx += op_size(words[op_idx]) {
				op_tiles := scratch_tiles[op_index]
				op_index += 1

				in_x := op_tiles[0] <= tile_x && tile_x <= op_tiles[2]
				in_y := op_tiles[1] <= tile_y && tile_y <= op_tiles[3]
				if in_x && in_y {
					append(words, base + u32(op_idx))
					count += 1
				}
			}

			words[cell + 1] = count
		}
	}
}

@(private = "file")
word_box :: proc(words: []u32, at: int) -> [4]f32 {
	return {
		transmute(f32)words[at],
		transmute(f32)words[at + 1],
		transmute(f32)words[at + 2],
		transmute(f32)words[at + 3],
	}
}

// Emits the paint's layers, `to_em` mapping its space (font units) to em. Returns their bounds in em.
@(private = "file")
emit :: proc(builder: ^Builder, op: ft.FT_Opaque_Paint, to_em: Xform) -> [4]f32 {
	paint: ft.FT_COLR_Paint
	if builder.failed || !ft.FT_Get_Paint(builder.font.face, op, &paint) {
		return EMPTY_BOX
	}

	builder.depth += 1
	defer builder.depth -= 1
	builder.paints += 1

	too_deep := builder.depth > COLR_MAX_PAINT_DEPTH
	too_many_paints := builder.paints > COLR_MAX_PAINTS
	too_long := len(builder.words^) > COLR_MAX_WORDS
	if too_deep || too_many_paints || too_long {
		builder.failed = true
		return EMPTY_BOX
	}

	switch paint.format {
	case ft.FT_COLR_PAINTFORMAT_COLR_LAYERS:
		box := EMPTY_BOX
		layer_iterator := paint.layers
		layer: ft.FT_Opaque_Paint
		for ft.FT_Get_Paint_Layers(builder.font.face, &layer_iterator, &layer) {
			layer_box := emit(builder, layer, to_em)
			box = box_union(box, layer_box)
		}

		return box

	case ft.FT_COLR_PAINTFORMAT_SOLID,
	     ft.FT_COLR_PAINTFORMAT_LINEAR_GRADIENT,
	     ft.FT_COLR_PAINTFORMAT_RADIAL_GRADIENT,
	     ft.FT_COLR_PAINTFORMAT_SWEEP_GRADIENT:
		// A fill outside any glyph covers the clip box.
		if box_empty(builder.clip) do return EMPTY_BOX

		return emit_layer(builder, {base = NO_VECTOR}, to_em, &paint, to_em)

	case ft.FT_COLR_PAINTFORMAT_GLYPH:
		outline := vector_glyph_build(builder.store, builder.font_index, u32(paint.glyph.id))
		if outline.base == NO_VECTOR do return EMPTY_BOX

		// Transforms down to a fill make one layer; anything else is a group masked by the glyph.
		fill, fill_to_em, is_fill := follow_transforms(builder, paint.glyph.paint, to_em)
		if is_fill {
			return emit_layer(builder, outline, to_em, &fill, fill_to_em)
		}

		group_at := begin_group(builder)
		content_box := emit(builder, paint.glyph.paint, to_em)
		outline_box := glyph_box(builder, outline, to_em)
		box := box_intersect(content_box, outline_box)
		put(builder, COLR_OP_CLIP)
		put_glyph(builder, outline, to_em, box)
		end_group(builder, group_at, box, 1)

		return box

	case ft.FT_COLR_PAINTFORMAT_COLR_GLYPH:
		child: ft.FT_Opaque_Paint
		if !ft.FT_Get_Color_Glyph_Paint(
			builder.font.face,
			paint.colr_glyph,
			ft.FT_COLOR_NO_ROOT_TRANSFORM,
			&child,
		) {
			return EMPTY_BOX
		}

		return emit(builder, child, to_em)

	case ft.FT_COLR_PAINTFORMAT_TRANSFORM,
	     ft.FT_COLR_PAINTFORMAT_TRANSLATE,
	     ft.FT_COLR_PAINTFORMAT_SCALE,
	     ft.FT_COLR_PAINTFORMAT_ROTATE,
	     ft.FT_COLR_PAINTFORMAT_SKEW:
		child, child_transform := paint_transform(&paint)
		child_to_em := xform_mul(to_em, child_transform)
		return emit(builder, child, child_to_em)

	case ft.FT_COLR_PAINTFORMAT_COMPOSITE:
		mode := u32(paint.composite.mode)
		if mode == COLR_COMPOSITE_SRC_OVER { 	// source over needs no group
			backdrop_box := emit(builder, paint.composite.backdrop, to_em)
			source_box := emit(builder, paint.composite.source, to_em)
			return box_union(backdrop_box, source_box)
		}

		outer_group := begin_group(builder)
		box := emit(builder, paint.composite.backdrop, to_em)
		inner_group := begin_group(builder)
		source_box := emit(builder, paint.composite.source, to_em)
		box = box_union(box, source_box)
		put(builder, COLR_OP_COMPOSITE | mode << 8)
		end_group(builder, inner_group, EMPTY_BOX, 1)
		end_group(builder, outer_group, box, 1)

		return box
	}

	return EMPTY_BOX
}

// The transform a paint applies to its child (child space -> paint space).
@(private = "file")
paint_transform :: proc(paint: ^ft.FT_COLR_Paint) -> (ft.FT_Opaque_Paint, Xform) {
	around_center :: proc(transform: Xform, center_x, center_y: f32) -> Xform {
		from_center := Xform {
			scale    = 1,
			scale_y  = 1,
			offset_x = -center_x,
			offset_y = -center_y,
		}
		back_to_center := Xform {
			scale    = 1,
			scale_y  = 1,
			offset_x = center_x,
			offset_y = center_y,
		}
		centered := xform_mul(transform, from_center)
		return xform_mul(back_to_center, centered)
	}

	switch paint.format {
	case ft.FT_COLR_PAINTFORMAT_TRANSFORM:
		ft_affine := paint.transform.affine
		transform := Xform {
			scale    = fixed(ft_affine.xx),
			yx       = fixed(ft_affine.yx),
			xy       = fixed(ft_affine.xy),
			scale_y  = fixed(ft_affine.yy),
			offset_x = fixed(ft_affine.dx),
			offset_y = fixed(ft_affine.dy),
		}
		return paint.transform.paint, transform

	case ft.FT_COLR_PAINTFORMAT_TRANSLATE:
		translation := Xform {
			scale    = 1,
			scale_y  = 1,
			offset_x = fixed(paint.translate.dx),
			offset_y = fixed(paint.translate.dy),
		}
		return paint.translate.paint, translation

	case ft.FT_COLR_PAINTFORMAT_SCALE:
		scale := paint.scale
		scaling := Xform {
			scale   = fixed(scale.sx),
			scale_y = fixed(scale.sy),
		}
		return scale.paint, around_center(scaling, fixed(scale.center_x), fixed(scale.center_y))

	case ft.FT_COLR_PAINTFORMAT_ROTATE:
		rotate := paint.rotate
		angle := fixed(rotate.angle) * math.PI
		cos_angle := math.cos(angle)
		sin_angle := math.sin(angle)
		rotation := Xform {
			scale   = cos_angle,
			yx      = sin_angle,
			xy      = -sin_angle,
			scale_y = cos_angle,
		}
		return rotate.paint, around_center(rotation, fixed(rotate.center_x), fixed(rotate.center_y))

	case ft.FT_COLR_PAINTFORMAT_SKEW:
		skew := paint.skew
		tan_x := math.tan(fixed(skew.ax) * math.PI)
		tan_y := math.tan(fixed(skew.ay) * math.PI)
		skewing := Xform {
			scale   = 1,
			yx      = tan_y,
			xy      = -tan_x,
			scale_y = 1,
		}
		return skew.paint, around_center(skewing, fixed(skew.center_x), fixed(skew.center_y))
	}

	return {}, XFORM_IDENTITY
}

// Follows transforms below a glyph down to a fill; the returned affine maps the fill's space to em.
@(private = "file")
follow_transforms :: proc(
	builder: ^Builder,
	op: ft.FT_Opaque_Paint,
	to_em: Xform,
) -> (
	ft.FT_COLR_Paint,
	Xform,
	bool,
) {
	fill: ft.FT_COLR_Paint
	fill_to_em := to_em
	current := op

	for _ in 0 ..< COLR_MAX_TRANSFORMS {
		if !ft.FT_Get_Paint(builder.font.face, current, &fill) {
			return fill, fill_to_em, false
		}

		switch fill.format {
		case ft.FT_COLR_PAINTFORMAT_SOLID,
		     ft.FT_COLR_PAINTFORMAT_LINEAR_GRADIENT,
		     ft.FT_COLR_PAINTFORMAT_RADIAL_GRADIENT,
		     ft.FT_COLR_PAINTFORMAT_SWEEP_GRADIENT:
			return fill, fill_to_em, true

		case ft.FT_COLR_PAINTFORMAT_TRANSFORM,
		     ft.FT_COLR_PAINTFORMAT_TRANSLATE,
		     ft.FT_COLR_PAINTFORMAT_SCALE,
		     ft.FT_COLR_PAINTFORMAT_ROTATE,
		     ft.FT_COLR_PAINTFORMAT_SKEW:
			child, child_transform := paint_transform(&fill)
			fill_to_em = xform_mul(fill_to_em, child_transform)
			current = child

		case:
			return fill, fill_to_em, false
		}
	}

	return fill, fill_to_em, false
}

// Glyph em (the vector store's units) -> em, for a glyph drawn in paint space `to_em`.
@(private = "file")
glyph_to_em :: #force_inline proc(builder: ^Builder, to_em: Xform) -> Xform {
	upem_scale := Xform {
		scale   = builder.upem,
		scale_y = builder.upem,
	}
	return xform_mul(to_em, upem_scale)
}

@(private = "file")
glyph_box :: proc(builder: ^Builder, outline: Vector_Glyph, to_em: Xform) -> [4]f32 {
	outline_to_em := glyph_to_em(builder, to_em)
	box := EMPTY_BOX

	bbox := outline.bbox
	corners := [4][2]f32 {
		{bbox[0], bbox[1]},
		{bbox[2], bbox[1]},
		{bbox[0], bbox[3]},
		{bbox[2], bbox[3]},
	}
	for corner in corners {
		mapped := xform_point(outline_to_em, corner.x, corner.y)
		box = box_union(box, {mapped.x, mapped.y, mapped.x, mapped.y})
	}

	return box
}

// Band record, bbox, G, glyph lo and size, px-per-em scale: 17 words.
@(private = "file")
put_glyph :: proc(builder: ^Builder, outline: Vector_Glyph, to_em: Xform, box: [4]f32) {
	put(builder, outline.base)
	put_box(builder, box)

	if outline.base == NO_VECTOR {
		put_affine(builder, XFORM_IDENTITY)
		for _ in 0 ..< 6 {
			put_f32(builder, 0)
		}
		return
	}

	outline_to_em := glyph_to_em(builder, to_em)
	em_to_outline, ok := xform_inverse(outline_to_em)
	if !ok do builder.failed = true

	put_affine(builder, em_to_outline)
	put_f32(builder, outline.bbox[0])
	put_f32(builder, outline.bbox[1])
	put_f32(builder, outline.bbox[2] - outline.bbox[0])
	put_f32(builder, outline.bbox[3] - outline.bbox[1])

	// Device px per glyph em along the glyph's axes, per device px per em.
	scale_x := math.sqrt(
		outline_to_em.scale * outline_to_em.scale + outline_to_em.yx * outline_to_em.yx,
	)
	scale_y := math.sqrt(
		outline_to_em.xy * outline_to_em.xy + outline_to_em.scale_y * outline_to_em.scale_y,
	)
	put_f32(builder, scale_x)
	put_f32(builder, scale_y)
}

@(private = "file")
begin_group :: proc(builder: ^Builder) -> int {
	builder.stack += 1
	if builder.stack > COLR_LAYER_STACK do builder.failed = true

	group_at := len(builder.words)
	put(builder, COLR_OP_PUSH)
	put(builder, 0)
	put_box(builder, EMPTY_BOX)

	return group_at
}

// Closes a group: `pops` layers come off the stack, and pixels outside `box` skip the group
// (an empty box: never skipped).
@(private = "file")
end_group :: proc(builder: ^Builder, group_at: int, box: [4]f32, pops: int) {
	builder.stack -= pops
	if box_empty(box) do return

	builder.words[group_at + 1] = u32(len(builder.words))

	for value, i in box {
		builder.words[group_at + 2 + i] = transmute(u32)value
	}
}

@(private = "file")
palette_color :: proc(
	builder: ^Builder,
	color_index: ft.FT_Color_Index,
) -> (
	rgba: u32,
	foreground: bool,
) {
	alpha := clamp(f32(color_index.alpha) / 16384, 0, 1)

	is_foreground := color_index.palette_index == COLR_FOREGROUND_INDEX
	outside_palette := int(color_index.palette_index) >= len(builder.palette)
	if is_foreground || outside_palette {
		rgba = u32(alpha * 255 + 0.5) << 24
		return rgba, is_foreground
	}

	entry := builder.palette[color_index.palette_index]
	scaled_alpha := u32(f32(entry.a) * alpha + 0.5)
	rgba = u32(entry.r) | u32(entry.g) << 8 | u32(entry.b) << 16 | scaled_alpha << 24

	return rgba, false
}

@(private = "file")
emit_layer :: proc(
	builder: ^Builder,
	outline: Vector_Glyph,
	to_em: Xform,
	fill: ^ft.FT_COLR_Paint,
	fill_to_em: Xform,
) -> [4]f32 {
	box := builder.clip
	if outline.base != NO_VECTOR {
		box = glyph_box(builder, outline, to_em)
	}

	if !box_empty(builder.clip) {
		box = box_intersect(box, builder.clip)
	}

	if box_empty(box) do return EMPTY_BOX

	if fill.format == ft.FT_COLR_PAINTFORMAT_SOLID {
		rgba, is_foreground := palette_color(builder, fill.solid)
		builder.uses_text_color = builder.uses_text_color || is_foreground

		layer_kind: u32 = COLR_SOLID
		if is_foreground do layer_kind = COLR_FOREGROUND

		put(builder, COLR_OP_LAYER | layer_kind << 4)
		put_glyph(builder, outline, to_em, box)
		if is_foreground {
			put_f32(builder, f32(rgba >> 24) / 255)
		} else {
			put(builder, rgba)
		}

		return box
	}

	line: ft.FT_Color_Line
	kind: u32
	geometry: [6]f32
	switch fill.format {
	case ft.FT_COLR_PAINTFORMAT_LINEAR_GRADIENT:
		gradient := fill.linear
		line = gradient.line
		kind = COLR_LINEAR
		p0 := [2]f32{fixed(gradient.p0.x), fixed(gradient.p0.y)}
		p1 := [2]f32{fixed(gradient.p1.x), fixed(gradient.p1.y)}
		p2 := [2]f32{fixed(gradient.p2.x), fixed(gradient.p2.y)}

		// The gradient runs from p0 towards p1 projected onto the normal of p0→p2.
		direction := p1 - p0
		p0_to_p2 := p2 - p0
		p0_to_p2_length_sq := p0_to_p2.x * p0_to_p2.x + p0_to_p2.y * p0_to_p2.y
		if p0_to_p2_length_sq > 1e-6 {
			normal := [2]f32{-p0_to_p2.y, p0_to_p2.x}
			direction =
				normal * (direction.x * normal.x + direction.y * normal.y) / p0_to_p2_length_sq
		}

		direction_length_sq := direction.x * direction.x + direction.y * direction.y
		if direction_length_sq < 1e-9 do return EMPTY_BOX

		geometry = {
			p0.x,
			p0.y,
			direction.x / direction_length_sq,
			direction.y / direction_length_sq,
			0,
			0,
		}

	case ft.FT_COLR_PAINTFORMAT_RADIAL_GRADIENT:
		gradient := fill.radial
		line = gradient.line
		kind = COLR_RADIAL
		geometry = {
			fixed(gradient.c0.x),
			fixed(gradient.c0.y),
			fixed(gradient.r0),
			fixed(gradient.c1.x),
			fixed(gradient.c1.y),
			fixed(gradient.r1),
		}

	case:
		gradient := fill.sweep
		line = gradient.line
		kind = COLR_SWEEP
		geometry = {
			fixed(gradient.center.x),
			fixed(gradient.center.y),
			fixed(gradient.start) * 180,
			fixed(gradient.end) * 180,
			0,
			0,
		}
	}

	Stop :: struct {
		offset: f32,
		rgba:   u32,
	}
	stops: [COLR_MAX_STOPS]Stop
	stop_count := 0
	color_stop: ft.FT_Color_Stop
	stop_iterator := line.stops

	for stop_count < COLR_MAX_STOPS &&
	    ft.FT_Get_Colorline_Stops(builder.font.face, &color_stop, &stop_iterator) {
		rgba, _ := palette_color(builder, color_stop.color)
		new_stop := Stop{fixed(color_stop.stop_offset), rgba}

		// Stops are meant to be sorted; keep equal offsets in order (hard edges).
		insert_at := stop_count
		for insert_at > 0 && stops[insert_at - 1].offset > new_stop.offset {
			stops[insert_at] = stops[insert_at - 1]
			insert_at -= 1
		}

		stops[insert_at] = new_stop
		stop_count += 1
	}

	if stop_count == 0 do return EMPTY_BOX

	em_to_fill, ok := xform_inverse(fill_to_em)
	if !ok do return EMPTY_BOX

	extend := u32(clamp(line.extend, 0, 2))
	header := COLR_OP_LAYER | kind << 4 | extend << 8 | u32(stop_count) << 16
	put(builder, header)
	put_glyph(builder, outline, to_em, box)
	put_affine(builder, em_to_fill)
	for value in geometry {
		put_f32(builder, value)
	}

	for stop in stops[:stop_count] {
		put_f32(builder, stop.offset)
		put(builder, stop.rgba)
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
	page:     int,
	instance: Instance,
}

color_atlas_init :: proc(atlas: ^Color_Atlas, allocator: mem.Allocator) {
	shelf_pages_init(&atlas.shelf, COLOR_MAX_PAGES, COLOR_PAGE_SIZE, TEX_RGBA8, false, allocator)
	atlas.entries = make(map[u64]Glyph_Entry, 256, allocator)
	atlas.latest = make(map[u64]u64, 256, allocator)
	atlas.jobs = make([dynamic]Color_Job, 0, 64, allocator)
	atlas.pass = make([dynamic]Instance, 0, 64, allocator)
}

color_atlas_drop :: proc(atlas: ^Color_Atlas) {
	shelf_pages_drop(&atlas.shelf)
	clear(&atlas.entries)
	clear(&atlas.latest)
	clear(&atlas.jobs)
}

color_atlas_begin_frame :: proc(atlas: ^Color_Atlas) {
	if len(atlas.entries) > COLOR_MAX_ENTRIES {
		clear(&atlas.entries)
		clear(&atlas.latest)
		shelf_pages_reset(&atlas.shelf)
	}
}

color_atlas_forget_font :: proc(atlas: ^Color_Atlas, font: int) {
	delete_font_keys(&atlas.entries, 48, font)
	delete_font_keys(&atlas.latest, 32, font)
}

// The cell for the glyph at `em` device px, queued for drawing when new. `ok` is false when the
// caller should run the program on screen instead (no room, or this frame's quota is used).
color_cell :: proc(
	atlas: ^Color_Atlas,
	font: int,
	glyph: u32,
	program: Vector_Glyph,
	em: f32,
	text_color: Color,
) -> (
	entry: Glyph_Entry,
	ok: bool,
) {
	size, bucket := glyph_bucket(em)
	key := u64(font) << 48 | u64(glyph) << 24 | u64(bucket)

	if program.uses_text_color {
		// Foreground layers bake the text color in.
		key ~=
			u64(text_color.r) << 40 ~ u64(text_color.g) << 32 ~ u64(text_color.b) << 24 ~ 1 << 63
	}

	cached, cached_found := atlas.entries[key]
	if cached_found && atlas.pages[cached.page].gen == cached.gen {
		atlas.pages[cached.page].last_frame = state.frame_index
		return cached, true
	}

	font_glyph_key := u64(font) << 32 | u64(glyph)
	latest_key, has_latest := atlas.latest[font_glyph_key]
	if has_latest && state.zooming {
		latest, latest_found := atlas.entries[latest_key]
		if latest_found &&
		   atlas.pages[latest.page].gen == latest.gen &&
		   zoom_reuse(size, latest.size) {
			atlas.pages[latest.page].last_frame = state.frame_index
			state.more_frames = true
			return latest, true
		}
	}

	if raster_budget_spent(dui.UNIT_COLOR) do return {}, false

	dui.sched_unit_begin(sched, dui.UNIT_COLOR)
	defer dui.sched_unit_end(sched)

	bbox := program.bbox
	x0 := i32(math.floor(bbox[0] * size)) - 1
	x1 := i32(math.ceil(bbox[2] * size)) + 1
	y0 := i32(math.floor(-bbox[3] * size)) - 1
	y1 := i32(math.ceil(-bbox[1] * size)) + 1
	cell_w := x1 - x0
	cell_h := y1 - y0
	page, x, y := shelf_alloc(&atlas.shelf, cell_w, cell_h) or_return

	cell_page := &atlas.pages[page]
	cell_page.last_frame = state.frame_index
	cell_color := text_color
	cell_color.a = 255

	cell_instance := Instance {
		rect       = {f32(x), f32(y), f32(cell_w), f32(cell_h)},
		clip       = NO_CLIP,
		uv         = {f32(x0) / size, f32(-y0) / size, f32(x1) / size, f32(-y1) / size},
		color0     = cell_color,
		params     = {0, 0, 0, 1},
		meta       = {u8(Instance_Kind.Color), 0, 0, 0},
		extra      = {u16(program.base), u16(program.base >> 16)},
		xform      = DEVICE_SPACE.xform,
		clip_xform = DEVICE_SPACE.clip_xform,
		outer      = DEVICE_SPACE.outer,
	}
	append(&atlas.jobs, Color_Job{page, cell_instance})

	entry = {
		page     = u16(page),
		gen      = cell_page.gen,
		x        = u16(x),
		y        = u16(y),
		w        = u16(cell_w),
		h        = u16(cell_h),
		offset_x = i16(x0),
		offset_y = i16(y0),
		size     = size,
	}

	atlas.entries[key] = entry
	atlas.latest[font_glyph_key] = key

	return entry, true
}

// Draws the cells queued this frame into their pages, before the pass that samples them.
color_atlas_render :: proc(atlas: ^Color_Atlas) {
	for &atlas_page, page_index in atlas.pages {
		clear(&atlas.pass)
		for job in atlas.jobs {
			if job.page == page_index {
				append(&atlas.pass, job.instance)
			}
		}

		pass_count := len(atlas.pass)
		if pass_count > 0 {
			gpu_texture_pass(
				atlas_page.texture,
				raw_data(atlas.pass),
				pass_count * size_of(Instance),
				i32(pass_count),
			)
		}
	}

	clear(&atlas.jobs)
}
