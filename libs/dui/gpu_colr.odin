#+build !js
#+private
package dui

import "core:c"
import "core:math"
import freetype "libs/freetype"
import harfbuzz "libs/harfbuzz"

COLR_OP_LAYER :: 0
COLR_OP_PUSH :: 1
COLR_OP_COMPOSITE :: 2
COLR_OP_CLIP :: 3
COLR_SOLID :: 0
COLR_FOREGROUND :: 1
COLR_LINEAR :: 2
COLR_RADIAL :: 3
COLR_SWEEP :: 4
COLR_MAX_DEPTH :: 6
COLR_MAX_STOPS :: 64
COLR_MAX_WORDS :: 1 << 18
COLR_MAX_PAINTS :: 1 << 14
COLR_GRID :: 16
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
	font:            ^Face,
	upem:            f32,
	clip:            [4]f32,
	depth:           int,
	paints:          int,
	stack:           int,
	failed:          bool,
	uses_text_color: bool,
	palette:         []freetype.FT_Color,
	words:           ^[dynamic]u32,
}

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

face_has_colr :: proc(font: ^Face) -> bool {
	tag := c.ulong(harfbuzz.hb_tag("COLR"))
	head: [4]byte
	head_size := c.ulong(4)

	if freetype.FT_Load_Sfnt_Table(font.face, tag, 0, raw_data(head[:]), &head_size) != 0 {
		return false
	}

	units_per_em := c.uint(font.face.units_per_em)
	_ = freetype.FT_Set_Pixel_Sizes(font.face, units_per_em, units_per_em)

	return true
}

color_glyph :: proc(
	renderer: ^Renderer,
	font: int,
	glyph: u32,
) -> (
	program: Vector_Glyph,
	ok, pending: bool,
) {
	store := &renderer.store
	key := u64(font) << 48 | u64(glyph)
	if cached, found := store.colors[key]; found {
		return cached, cached.base != NO_VECTOR, false
	}

	if raster_budget_spent(renderer) do return {}, false, true

	sched_unit_begin(&renderer.sched, UNIT_GLYPH)
	defer sched_unit_end(&renderer.sched)

	program = build_color(store, font, &renderer.fonts.faces[font], glyph)
	store.colors[key] = program
	return program, program.base != NO_VECTOR, false
}

colr_scratch_destroy :: proc() {
	delete(scratch_words)
	delete(scratch_tiles)
	scratch_words = nil
	scratch_tiles = nil
}

@(private = "file")
build_color :: proc(
	store: ^Glyph_Store,
	font_index: int,
	font: ^Face,
	glyph: u32,
) -> Vector_Glyph {
	root: freetype.FT_Opaque_Paint
	layered := false
	if !freetype.FT_Get_Color_Glyph_Paint(
		font.face,
		c.uint(glyph),
		freetype.FT_COLOR_NO_ROOT_TRANSFORM,
		&root,
	) {
		first_layer: freetype.FT_Layer_Iterator
		layer_glyph, layer_color: c.uint
		if !freetype.FT_Get_Color_Glyph_Layer(
			font.face,
			c.uint(glyph),
			&layer_glyph,
			&layer_color,
			&first_layer,
		) {
			return {base = NO_VECTOR}
		}
		layered = true
	}

	palette_data: freetype.FT_Palette_Data
	if freetype.FT_Palette_Data_Get(font.face, &palette_data) != 0 {
		return {base = NO_VECTOR}
	}

	colors: [^]freetype.FT_Color
	if freetype.FT_Palette_Select(font.face, 0, &colors) != 0 || colors == nil {
		return {base = NO_VECTOR}
	}

	if scratch_words == nil {
		scratch_words = make([dynamic]u32, 0, 4096)
		scratch_tiles = make([dynamic][4]i32, 0, 256)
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

	corners: [4]freetype.FT_Vector
	if freetype.FT_Get_Color_Glyph_ClipBox(font.face, c.uint(glyph), &corners) {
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
	box: [4]f32
	if layered {
		box = emit_layers_v0(&builder, glyph, root_to_em)
	} else {
		box = emit(&builder, root, root_to_em)
	}
	if !box_empty(builder.clip) {
		box = box_intersect(box, builder.clip)
	}

	too_long := len(scratch_words) > COLR_MAX_WORDS
	if builder.failed || box_empty(box) || too_long {
		return {base = NO_VECTOR}
	}
	invariant(builder.stack == 0, "dui: colr group pushes and pops are unbalanced")

	base := u32(len(store.bands))
	scratch_words[0] = u32(len(scratch_words)) + base
	for at := 2; at < len(scratch_words); at += op_size(scratch_words[at]) {
		is_push := scratch_words[at] & 15 == COLR_OP_PUSH
		if is_push && scratch_words[at + 1] != 0 {
			scratch_words[at + 1] += base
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

	clear(&scratch_tiles)
	groups: [16][4]i32
	depth := 0
	all_tiles := [4]i32{0, 0, COLR_GRID - 1, COLR_GRID - 1}
	for at := 2; at < ops_end; at += op_size(words[at]) {
		invariant(depth >= 0, "dui: colr group depth went negative")
		invariant(at + op_size(words[at]) <= ops_end, "dui: colr op runs past the program")
		parent_tiles := all_tiles
		if depth > 0 {
			parent_tiles = groups[depth - 1]
		}

		op_tiles: [4]i32
		switch words[at] & 15 {
		case COLR_OP_LAYER:
			op_box := word_box(words[:], at + 2)
			op_tiles = clip_tiles(parent_tiles, tiles_of(op_box, box, tile_size))

		case COLR_OP_PUSH:
			op_box := word_box(words[:], at + 2)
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
	invariant(depth == 0, "dui: colr program ends with open groups")

	words[1] = base + u32(len(words))
	for value in box {
		append(words, transmute(u32)value)
	}

	cells_start := len(words)
	resize(words, cells_start + 2 * COLR_GRID * COLR_GRID)

	for tile_y in 0 ..< i32(COLR_GRID) {
		for tile_x in 0 ..< i32(COLR_GRID) {
			cell_idx := cells_start + 2 * int(tile_y * COLR_GRID + tile_x)
			words[cell_idx] = base + u32(len(words))
			count: u32
			op_idx := 0

			for at := 2; at < ops_end; at += op_size(words[at]) {
				op_tiles := scratch_tiles[op_idx]
				op_idx += 1

				in_x := op_tiles[0] <= tile_x && tile_x <= op_tiles[2]
				in_y := op_tiles[1] <= tile_y && tile_y <= op_tiles[3]
				if in_x && in_y {
					append(words, base + u32(at))
					count += 1
				}
			}

			words[cell_idx + 1] = count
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

@(private = "file")
emit :: proc(builder: ^Builder, op: freetype.FT_Opaque_Paint, to_em: Xform) -> [4]f32 {
	paint: freetype.FT_COLR_Paint
	if builder.failed || !freetype.FT_Get_Paint(builder.font.face, op, &paint) {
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
	case freetype.FT_COLR_PAINTFORMAT_COLR_LAYERS:
		box := EMPTY_BOX
		layer_iterator := paint.layers
		layer: freetype.FT_Opaque_Paint
		for freetype.FT_Get_Paint_Layers(builder.font.face, &layer_iterator, &layer) {
			layer_box := emit(builder, layer, to_em)
			box = box_union(box, layer_box)
		}

		return box

	case freetype.FT_COLR_PAINTFORMAT_SOLID,
	     freetype.FT_COLR_PAINTFORMAT_LINEAR_GRADIENT,
	     freetype.FT_COLR_PAINTFORMAT_RADIAL_GRADIENT,
	     freetype.FT_COLR_PAINTFORMAT_SWEEP_GRADIENT:
		if box_empty(builder.clip) do return EMPTY_BOX

		return emit_layer(builder, {base = NO_VECTOR}, to_em, &paint, to_em)

	case freetype.FT_COLR_PAINTFORMAT_GLYPH:
		outline := vector_glyph_build(
			builder.store,
			builder.font_index,
			builder.font,
			u32(paint.glyph.id),
		)
		if outline.base == NO_VECTOR do return EMPTY_BOX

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

	case freetype.FT_COLR_PAINTFORMAT_COLR_GLYPH:
		child: freetype.FT_Opaque_Paint
		if !freetype.FT_Get_Color_Glyph_Paint(
			builder.font.face,
			paint.colr_glyph,
			freetype.FT_COLOR_NO_ROOT_TRANSFORM,
			&child,
		) {
			return EMPTY_BOX
		}

		return emit(builder, child, to_em)

	case freetype.FT_COLR_PAINTFORMAT_TRANSFORM,
	     freetype.FT_COLR_PAINTFORMAT_TRANSLATE,
	     freetype.FT_COLR_PAINTFORMAT_SCALE,
	     freetype.FT_COLR_PAINTFORMAT_ROTATE,
	     freetype.FT_COLR_PAINTFORMAT_SKEW:
		child, child_transform := paint_transform(&paint)
		child_to_em := xform_mul(to_em, child_transform)
		return emit(builder, child, child_to_em)

	case freetype.FT_COLR_PAINTFORMAT_COMPOSITE:
		mode := u32(paint.composite.mode)
		if mode == COLR_COMPOSITE_SRC_OVER {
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

@(private = "file")
emit_layers_v0 :: proc(builder: ^Builder, glyph: u32, to_em: Xform) -> [4]f32 {
	box := EMPTY_BOX
	iterator: freetype.FT_Layer_Iterator
	layer_glyph, layer_color: c.uint
	for freetype.FT_Get_Color_Glyph_Layer(
		    builder.font.face,
		    c.uint(glyph),
		    &layer_glyph,
		    &layer_color,
		    &iterator,
	    ) {
		outline := vector_glyph_build(
			builder.store,
			builder.font_index,
			builder.font,
			u32(layer_glyph),
		)
		if outline.base == NO_VECTOR do continue

		fill := freetype.FT_COLR_Paint {
			format = freetype.FT_COLR_PAINTFORMAT_SOLID,
		}
		fill.solid = {
			palette_index = u16(layer_color),
			alpha         = 1 << 14,
		}
		box = box_union(box, emit_layer(builder, outline, to_em, &fill, to_em))
	}
	return box
}

@(private = "file")
paint_transform :: proc(paint: ^freetype.FT_COLR_Paint) -> (freetype.FT_Opaque_Paint, Xform) {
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
	case freetype.FT_COLR_PAINTFORMAT_TRANSFORM:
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

	case freetype.FT_COLR_PAINTFORMAT_TRANSLATE:
		translation := Xform {
			scale    = 1,
			scale_y  = 1,
			offset_x = fixed(paint.translate.dx),
			offset_y = fixed(paint.translate.dy),
		}
		return paint.translate.paint, translation

	case freetype.FT_COLR_PAINTFORMAT_SCALE:
		scale := paint.scale
		scaling := Xform {
			scale   = fixed(scale.sx),
			scale_y = fixed(scale.sy),
		}
		return scale.paint, around_center(scaling, fixed(scale.center_x), fixed(scale.center_y))

	case freetype.FT_COLR_PAINTFORMAT_ROTATE:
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

	case freetype.FT_COLR_PAINTFORMAT_SKEW:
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

@(private = "file")
follow_transforms :: proc(
	builder: ^Builder,
	op: freetype.FT_Opaque_Paint,
	to_em: Xform,
) -> (
	freetype.FT_COLR_Paint,
	Xform,
	bool,
) {
	fill: freetype.FT_COLR_Paint
	fill_to_em := to_em
	current := op

	for _ in 0 ..< COLR_MAX_TRANSFORMS {
		if !freetype.FT_Get_Paint(builder.font.face, current, &fill) {
			return fill, fill_to_em, false
		}

		switch fill.format {
		case freetype.FT_COLR_PAINTFORMAT_SOLID,
		     freetype.FT_COLR_PAINTFORMAT_LINEAR_GRADIENT,
		     freetype.FT_COLR_PAINTFORMAT_RADIAL_GRADIENT,
		     freetype.FT_COLR_PAINTFORMAT_SWEEP_GRADIENT:
			return fill, fill_to_em, true

		case freetype.FT_COLR_PAINTFORMAT_TRANSFORM,
		     freetype.FT_COLR_PAINTFORMAT_TRANSLATE,
		     freetype.FT_COLR_PAINTFORMAT_SCALE,
		     freetype.FT_COLR_PAINTFORMAT_ROTATE,
		     freetype.FT_COLR_PAINTFORMAT_SKEW:
			child, child_transform := paint_transform(&fill)
			fill_to_em = xform_mul(fill_to_em, child_transform)
			current = child

		case:
			return fill, fill_to_em, false
		}
	}

	return fill, fill_to_em, false
}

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
	if builder.stack > COLR_LAYER_STACK {
		builder.failed = true
	}

	group_at := len(builder.words)
	put(builder, COLR_OP_PUSH)
	put(builder, 0)
	put_box(builder, EMPTY_BOX)

	return group_at
}

@(private = "file")
end_group :: proc(builder: ^Builder, group_at: int, box: [4]f32, pops: int) {
	builder.stack -= pops
	invariant(builder.stack >= 0, "dui: colr group popped below the root")
	if box_empty(box) do return

	builder.words[group_at + 1] = u32(len(builder.words))

	for value, i in box {
		builder.words[group_at + 2 + i] = transmute(u32)value
	}
}

@(private = "file")
palette_color :: proc(
	builder: ^Builder,
	color_index: freetype.FT_Color_Index,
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
	fill: ^freetype.FT_COLR_Paint,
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

	if fill.format == freetype.FT_COLR_PAINTFORMAT_SOLID {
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

	line: freetype.FT_Color_Line
	kind: u32
	geometry: [6]f32
	switch fill.format {
	case freetype.FT_COLR_PAINTFORMAT_LINEAR_GRADIENT:
		gradient := fill.linear
		line = gradient.line
		kind = COLR_LINEAR
		p0 := [2]f32{fixed(gradient.p0.x), fixed(gradient.p0.y)}
		p1 := [2]f32{fixed(gradient.p1.x), fixed(gradient.p1.y)}
		p2 := [2]f32{fixed(gradient.p2.x), fixed(gradient.p2.y)}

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

	case freetype.FT_COLR_PAINTFORMAT_RADIAL_GRADIENT:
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
	color_stop: freetype.FT_Color_Stop
	stop_iterator := line.stops

	for stop_count < COLR_MAX_STOPS &&
	    freetype.FT_Get_Colorline_Stops(builder.font.face, &color_stop, &stop_iterator) {
		rgba, _ := palette_color(builder, color_stop.color)
		new_stop := Stop{fixed(color_stop.stop_offset), rgba}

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

Xform :: struct {
	offset_x, offset_y, scale, scale_y: f32,
	xy, yx:                             f32,
}

XFORM_IDENTITY :: Xform{0, 0, 1, 1, 0, 0}

xform_point :: #force_inline proc(t: Xform, x, y: f32) -> [2]f32 {
	return {t.offset_x + x * t.scale + y * t.xy, t.offset_y + x * t.yx + y * t.scale_y}
}

xform_mul :: #force_inline proc(a, b: Xform) -> Xform {
	return {
		offset_x = a.offset_x + b.offset_x * a.scale + b.offset_y * a.xy,
		offset_y = a.offset_y + b.offset_x * a.yx + b.offset_y * a.scale_y,
		scale = a.scale * b.scale + a.xy * b.yx,
		xy = a.scale * b.xy + a.xy * b.scale_y,
		yx = a.yx * b.scale + a.scale_y * b.yx,
		scale_y = a.yx * b.xy + a.scale_y * b.scale_y,
	}
}

xform_inverse :: proc(t: Xform) -> (inv: Xform, ok: bool) {
	det := t.scale * t.scale_y - t.xy * t.yx
	if abs(det) < 1e-12 do return {}, false

	inv = {
		scale   = t.scale_y / det,
		xy      = -t.xy / det,
		yx      = -t.yx / det,
		scale_y = t.scale / det,
	}
	inv.offset_x = -(inv.scale * t.offset_x + inv.xy * t.offset_y)
	inv.offset_y = -(inv.yx * t.offset_x + inv.scale_y * t.offset_y)
	return inv, true
}
