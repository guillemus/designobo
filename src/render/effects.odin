package renderer

import design "app:design"
import "core:hash"
import "core:math"
import "core:mem"
import dui "libs:dui"

// Effects (design.Effects) draw a node's subtree into a layer texture, then back through CSS
// filters, mask-image, clip-path and mix-blend-mode. Separable blurs, drop shadows and color
// matrices are passes between the layer textures of the depths above the node's.


// Texture slots of a draw (dui TEX_SLOTS).
LAYER_SLOTS :: 15

// Len is a CSS length: px, or with pct a fraction of the box.
Len :: struct {
	value: f32,
	pct:   bool,
}

Filter :: struct {
	kind:       design.Filter_Kind,
	amount:     f32, // blur px, hue-rotate degrees, the other functions' factor
	x, y, blur: f32, // drop-shadow
	color:      Color,
}

Effect :: struct {
	filters:        [design.MAX_FILTERS]Filter,
	backdrop:       [design.MAX_FILTERS]Filter,
	filter_count:   u8,
	backdrop_count: u8,
	blend:          u8, // the shader's blend mode, 0 for normal
	has_clip:       bool,
	clip:           design.Clip_Kind,
	evenodd:        bool,
	text_clip:      bool, // background-clip: text
	extent:         [2]design.Clip_Extent,
	inset:          [4]Len,
	round:          [4]f32,
	radius:         [2]Len,
	at:             [2]Len,
	point_first:    u32, // clip-path's, in fr.clip_points
	point_count:    u32,
	mask:           i32, // in fr.fills, -1 for none
}

BLEND_CODES := [design.Blend_Mode]u8 {
	.Normal       = 0,
	.Multiply     = 23,
	.Screen       = 13,
	.Overlay      = 14,
	.Darken       = 15,
	.Lighten      = 16,
	.Color_Dodge  = 17,
	.Color_Burn   = 18,
	.Hard_Light   = 19,
	.Soft_Light   = 20,
	.Difference   = 21,
	.Exclusion    = 22,
	.Hue          = 24,
	.Saturation   = 25,
	.Color        = 26,
	.Luminosity   = 27,
	.Plus_Lighter = 12,
}

effect_of :: #force_inline proc(frame: ^Frame, node: ^Node) -> ^Effect {
	if node.effect_index == 0 do return nil
	return &frame.effects[node.effect_index - 1]
}

// Whether the node draws through a layer of its own; backdrop filters alone draw under it. Without
// blend, a blend mode alone does not count: a warped node blends after its warp.
effect_layered :: proc(effect: ^Effect, blend := true) -> bool {
	if effect == nil do return false
	blends := blend && effect.blend != 0
	return effect.filter_count > 0 || blends || effect.has_clip || effect.mask >= 0
}

// Whether a node is a picture and nothing else, under color functions alone: its instance applies
// them as it draws (filter_inline_matrix), without a layer. What a filter also covers (a border, a
// shadow, an outline, a background) needs one.
filter_inline :: proc(node: ^Node, effect: ^Effect) -> bool {
	if effect == nil || effect.filter_count == 0 || node.kind != .Image do return false

	for filter in effect.filters[:effect.filter_count] {
		if filter.kind == .Blur || filter.kind == .Drop_Shadow do return false
	}

	alone :=
		node.stroke_width <= 0 &&
		node.outline_width <= 0 &&
		node.shadow_count == 0 &&
		node.layer_count == 0 &&
		node.fill_kind == .None &&
		node.padding == {} &&
		node.under.a == 0
	other_effects :=
		effect.blend != 0 ||
		effect.has_clip ||
		effect.mask >= 0 ||
		effect.text_clip ||
		effect.backdrop_count > 0
	return alone && !other_effects
}

filter_inline_matrix :: proc(effect: ^Effect) -> Color_Matrix {
	colors := MATRIX_IDENTITY
	for filter in effect.filters[:effect.filter_count] {
		colors = matrix_then(colors, filter_matrix(filter))
	}
	return colors
}

len_of :: proc(length: design.Length) -> Len {
	if length.percent do return {f32(length.value) / 100, true}
	return {f32(length.value), false}
}

filter_of :: proc(filter: design.Filter_Fn) -> Filter {
	return {
		kind = filter.kind,
		amount = f32(filter.amount),
		x = f32(filter.shadow.x),
		y = f32(filter.shadow.y),
		blur = f32(filter.shadow.blur),
		color = Color {
			filter.shadow.color.r,
			filter.shadow.color.g,
			filter.shadow.color.b,
			filter.shadow.color.a,
		},
	}
}

// How far filters paint past the subtree, in CSS px: left, top, right, bottom.
effect_reach :: proc(effect: ^Effect) -> (reach: [4]f32) {
	if effect == nil do return

	for filter in effect.filters[:effect.filter_count] {
		#partial switch filter.kind {
		case .Blur:
			reach += 3 * filter.amount
		case .Drop_Shadow:
			spread := 1.5 * filter.blur
			reach = {
				max(reach[0], reach[0] - filter.x + spread),
				max(reach[1], reach[1] - filter.y + spread),
				max(reach[2], reach[2] + filter.x + spread),
				max(reach[3], reach[3] + filter.y + spread),
			}
		}
	}
	return
}

rect_grow :: proc(rect: Rect, by: [4]f32) -> Rect {
	return {rect.x - by[0], rect.y - by[1], rect.w + by[0] + by[2], rect.h + by[1] + by[3]}
}

// Color matrices of the CSS filter functions, 4 rows of 5 on unpremultiplied sRGB, after
// Filter Effects 1.
Color_Matrix :: [4][5]f32

MATRIX_IDENTITY :: Color_Matrix{{1, 0, 0, 0, 0}, {0, 1, 0, 0, 0}, {0, 0, 1, 0, 0}, {0, 0, 0, 1, 0}}

filter_matrix :: proc(filter: Filter) -> (m: Color_Matrix) {
	m = MATRIX_IDENTITY
	a := filter.amount
	rgb :: proc(m: ^Color_Matrix, rows: [3][3]f32) {
		for row in 0 ..< 3 {
			for col in 0 ..< 3 do m[row][col] = rows[row][col]
		}
	}

	#partial switch filter.kind {
	case .Grayscale:
		g := 1 - a
		rgb(
			&m,
			{
				{0.2126 + 0.7874 * g, 0.7152 - 0.7152 * g, 0.0722 - 0.0722 * g},
				{0.2126 - 0.2126 * g, 0.7152 + 0.2848 * g, 0.0722 - 0.0722 * g},
				{0.2126 - 0.2126 * g, 0.7152 - 0.7152 * g, 0.0722 + 0.9278 * g},
			},
		)
	case .Sepia:
		g := 1 - a
		rgb(
			&m,
			{
				{0.393 + 0.607 * g, 0.769 - 0.769 * g, 0.189 - 0.189 * g},
				{0.349 - 0.349 * g, 0.686 + 0.314 * g, 0.168 - 0.168 * g},
				{0.272 - 0.272 * g, 0.534 - 0.534 * g, 0.131 + 0.869 * g},
			},
		)
	case .Saturate:
		rgb(
			&m,
			{
				{0.213 + 0.787 * a, 0.715 - 0.715 * a, 0.072 - 0.072 * a},
				{0.213 - 0.213 * a, 0.715 + 0.285 * a, 0.072 - 0.072 * a},
				{0.213 - 0.213 * a, 0.715 - 0.715 * a, 0.072 + 0.928 * a},
			},
		)
	case .Hue_Rotate:
		c := math.cos(a * math.PI / 180)
		s := math.sin(a * math.PI / 180)
		rgb(
			&m,
			{
				{
					0.213 + c * 0.787 - s * 0.213,
					0.715 - c * 0.715 - s * 0.715,
					0.072 - c * 0.072 + s * 0.928,
				},
				{
					0.213 - c * 0.213 + s * 0.143,
					0.715 + c * 0.285 + s * 0.140,
					0.072 - c * 0.072 - s * 0.283,
				},
				{
					0.213 - c * 0.213 - s * 0.787,
					0.715 - c * 0.715 + s * 0.715,
					0.072 + c * 0.928 + s * 0.072,
				},
			},
		)
	case .Brightness:
		rgb(&m, {{a, 0, 0}, {0, a, 0}, {0, 0, a}})
	case .Contrast:
		rgb(&m, {{a, 0, 0}, {0, a, 0}, {0, 0, a}})
		for row in 0 ..< 3 do m[row][4] = 0.5 - 0.5 * a
	case .Invert:
		rgb(&m, {{1 - 2 * a, 0, 0}, {0, 1 - 2 * a, 0}, {0, 0, 1 - 2 * a}})
		for row in 0 ..< 3 do m[row][4] = a
	case .Opacity:
		m[3][3] = a
	}
	return
}

// after applies a, then b.
matrix_then :: proc(a, b: Color_Matrix) -> (out: Color_Matrix) {
	for row in 0 ..< 4 {
		for col in 0 ..< 5 {
			sum: f32
			for k in 0 ..< 4 do sum += b[row][k] * a[k][col]
			if col == 4 do sum += b[row][4]
			out[row][col] = sum
		}
	}
	return
}

// A color through a matrix, as the shader's layer_effects.
color_filtered :: proc(color: Color, colors: Color_Matrix) -> Color {
	filtered: Color
	for row in 0 ..< 4 {
		value := colors[row][4]
		for channel in 0 ..< 4 {
			value += colors[row][channel] * f32(color[channel]) / 255
		}
		filtered[row] = u8(math.round(clamp(value, 0, 1) * 255))
	}
	return filtered
}

// Puts words in the paint storage once, where the shader reads them, and returns their offset.
store_words :: proc(words: []u32) -> u32 {
	store := &state.glyph_store
	key := hash.fnv64a(mem.slice_to_bytes(words))
	if at, ok := store.paints[key]; ok do return at

	at := u32(len(store.bands))
	append(&store.bands, ..words)
	store.paints[key] = at
	return at
}

EFFECT_MATRIX :: 1
EFFECT_MASK :: 2
EFFECT_PAINT :: 4
EFFECT_POLYGON :: 8
EFFECT_WARP :: 16

// Tells the shader an image fill has an effect record at its color0, beside bg_repeat's two bits.
IMAGE_FILTERED :: 4

// An effect record (gpu.wgsl layer_effects). With EFFECT_WARP it ends in to_texels, a 3x3 row by
// row from device px to the texels of a texture of size texels.
effect_record :: proc(
	flags: u32,
	mask, paint, polygon: u32,
	colors: Color_Matrix,
	to_texels: Mat3 = {},
	texels: [2]f32 = {},
) -> u32 {
	words := make([dynamic]u32, 0, 35, context.temp_allocator)
	append(&words, flags, mask, paint, polygon)
	for row in colors {
		for value in row do append(&words, transmute(u32)value)
	}
	if flags & EFFECT_WARP != 0 {
		for row in 0 ..< 3 {
			for col in 0 ..< 3 do append(&words, transmute(u32)to_texels[row, col])
		}
		append(&words, transmute(u32)texels.x, transmute(u32)texels.y)
	}
	return store_words(words[:])
}

instance_record :: #force_inline proc(instance: ^Instance, at: u32) {
	instance.color0 = {u8(at), u8(at >> 8), u8(at >> 16), u8(at >> 24)}
	instance.meta[3] |= 2
}

// A clip-path's points go to the shader as they are, breaks included.
#assert(design.PATH_BREAK == dui.CONTOUR_BREAK)

polygon_record :: proc(frame: ^Frame, effect: ^Effect, size: [2]f32) -> u32 {
	words := make([dynamic]u32, 0, 1 + 2 * int(effect.point_count), context.temp_allocator)
	append(&words, effect.point_count | u32(effect.evenodd) << 16)
	for point in frame.clip_points[effect.point_first:][:effect.point_count] {
		for axis in 0 ..< 2 {
			value := point[axis].value
			if point[axis].pct do value *= size[axis]
			append(&words, transmute(u32)value)
		}
	}
	return store_words(words[:])
}

Node_Space :: struct {
	box:      Rect, // in the rotated space, device px
	rotation: Mat2,
	scale:    [2]f32,
	inverse:  Mat2, // device to the rotated space
}

node_space_of :: proc(transform: Xform, node: ^Node) -> (space: Node_Space) {
	local, rotation := xform_split(xform_mul(transform, node.xform))
	inverse, _ := xform_inverse(mat2_xform(rotation))
	return {node_rect(local, node), rotation, {local.scale, local.scale_y}, xform_mat2(inverse)}
}

// The instance fields mapping device px to the node's CSS px (gpu.wgsl layer_composite).
local_mapping :: proc(instance: ^Instance, space: Node_Space) {
	m := space.inverse
	sx := max(space.scale.x, 1e-6)
	sy := max(space.scale.y, 1e-6)
	instance.radii = {m[0] / sx, m[1] / sy, m[2] / sx, m[3] / sy}
	instance.radii_y = {-space.box.x / sx, -space.box.y / sy, 1 / sx, 0}
}

// scale: the texture holds rect at that scale of a px (blur_passes).
layer_instance :: proc(
	texture: u32,
	rect: [4]f32,
	offset: [2]f32,
	sigma: f32,
	axis: u8,
	scale: f32 = 1,
) -> Instance {
	return {
		rect = {rect[0] + offset.x, rect[1] + offset.y, rect[2], rect[3]},
		clip = NO_CLIP,
		uv = {0, 0, rect[2] * scale, rect[3] * scale},
		color0 = {255, 255, 255, 255},
		params = {0, sigma, f32(axis), 1},
		meta = {u8(Instance_Kind.Layer), 0, batch_slot(&state.batch, texture), 0},
	}
}

@(private = "file")
pass_open :: proc(index: int, rect: [4]f32) -> u32 {
	texture := gpu_layer_texture(index, i32(rect[2]), i32(rect[3]))
	if texture != 0 do batch_layer(&state.batch, i32(index + 1), rect)
	return texture
}

@(private = "file")
pass_close :: proc() {
	batch_layer(&state.batch, -1)
}

// A blur samples up to 65 texels a pixel per pass, so a wide one at full size costs a frame. Past
// twice this sigma (device px) it runs on texture halved until its sigma is under twice this.
BLUR_LOW_SIGMA :: 4
BLUR_MAX_HALVINGS :: 7

// Draws source, whose texels hold rect at source_scale, into the layer of index at scale, or into
// the texture of keep.
@(private = "file")
scaled_pass :: proc(
	index: int,
	rect: [4]f32,
	scale: f32,
	source: u32,
	source_scale: f32,
	sigma: f32,
	axis: u8,
	keep: Maybe(Blur_Keep) = nil,
) -> u32 {
	w := i32(math.ceil(rect[2] * scale)) + 1
	h := i32(math.ceil(rect[3] * scale)) + 1
	texture, target: u32
	if kept, ok := keep.?; ok {
		target = bake_keep(kept.node, kept.kind, kept.transform, rect, scale, w, h)
		texture = target
	} else {
		texture = gpu_layer_texture(index, w, h)
	}
	if texture == 0 do return 0

	batch_layer(&state.batch, i32(index + 1), rect, scale, target)
	batch_push(&state.batch, layer_instance(source, rect, {}, sigma, axis, source_scale))
	pass_close()
	return texture
}

// Blurs texture into the layer of index to, through the one of tmp: returns to's texture and the
// scale it holds rect at, below 1 when the blur ran smaller and upscale is false.
@(private = "file")
blur_passes :: proc(
	texture: u32,
	tmp, to: int,
	rect: [4]f32,
	sigma: f32,
	upscale := true,
	keep: Maybe(Blur_Keep) = nil,
) -> (
	u32,
	f32,
) {
	halvings := 0
	for halvings < BLUR_MAX_HALVINGS && sigma >= BLUR_LOW_SIGMA * f32(u32(2) << uint(halvings)) {
		halvings += 1
	}

	low := f32(1) / f32(u32(1) << uint(halvings))
	// The 2x2 averages and the bilinear upscale blur by about half a low texel more.
	low_sigma := sigma * low
	if halvings > 0 do low_sigma = math.sqrt(max(low_sigma * low_sigma - 0.25, 0.25))

	// The passes alternate between tmp and to, ending in to.
	passes := halvings + 2 + (1 if halvings > 0 && upscale else 0)
	targets := [2]int{to, tmp}
	source := texture
	scale := f32(1)
	for pass in 0 ..< passes {
		index := targets[(passes - 1 - pass) % 2]
		next_scale := scale
		pass_sigma: f32
		axis: u8
		switch {
		case pass < halvings:
			next_scale = scale / 2
		case pass < halvings + 2:
			pass_sigma = low_sigma
			axis = 1 if pass == halvings else 2
		case:
			next_scale = 1
		}

		kept: Maybe(Blur_Keep)
		if pass == passes - 1 do kept = keep
		out := scaled_pass(index, rect, next_scale, source, scale, pass_sigma, axis, kept)
		if out == 0 do return texture, 1
		source = out
		scale = next_scale
	}
	if _, ok := keep.?; ok do state.baking.commands_end = len(state.batch.commands)
	return source, scale
}

// The blur to keep for the screen's bake (bake_keep), nil when its sigma has too few texels.
@(private = "file")
blur_keep :: proc(
	frame: ^Frame,
	node: int,
	kind: Blur_Kind,
	transform: Xform,
	sigma: f32,
) -> Maybe(Blur_Keep) {
	if state.baking == nil || sigma < BAKE_MIN_SIGMA do return nil
	if paint_index(frame, node) < state.baking.base_end do return nil

	return Blur_Keep{node, kind, transform}
}

Blur_Keep :: struct {
	node:      int,
	kind:      Blur_Kind,
	transform: Xform,
}

// Draws a closed layer back through its node's effects. The layer's texture is the one of depth
// done.depth - 1; the depths above are free for the passes. clip_frame is the one around it.
effect_composite :: proc(
	frame: ^Frame,
	transform: Xform,
	done: Clip_Frame,
	clip_frame: Clip_Frame,
) {
	space := state.batch.space
	defer state.batch.space = space
	state.batch.space = DEVICE_SPACE

	rect := done.layer_rect
	texture := done.layer
	node := &frame.nodes[done.owner]
	effect := effect_of(frame, node)
	if effect == nil {
		instance := layer_instance(texture, rect, {}, 0, 0)
		instance.params.w = done.layer_fade
		batch_push(&state.batch, instance)
		return
	}

	geometry := node_space_of(transform, node)
	scale := geometry.scale.x
	reach := effect_reach(effect) * scale
	state.batch.reach = max(reach[0], reach[1], reach[2], reach[3])
	defer state.batch.reach = 0
	depths := [2]int{int(done.depth) - 1, int(done.depth) + 1}
	tmp := int(done.depth)
	current := 0

	colors := MATRIX_IDENTITY
	has_matrix := false
	flush_matrix :: proc(
		texture: ^u32,
		current: ^int,
		depths: [2]int,
		rect: [4]f32,
		colors: ^Color_Matrix,
		has_matrix: ^bool,
	) {
		if !has_matrix^ do return

		next := 1 - current^
		out := pass_open(depths[next], rect)
		if out == 0 do return
		instance := layer_instance(texture^, rect, {}, 0, 0)
		at := effect_record(EFFECT_MATRIX, 0, 0, 0, colors^)
		instance.color0 = {u8(at), u8(at >> 8), u8(at >> 16), u8(at >> 24)}
		instance.meta[3] = 2
		batch_push(&state.batch, instance)
		pass_close()

		texture^ = out
		current^ = next
		colors^ = MATRIX_IDENTITY
		has_matrix^ = false
	}

	// Below 1 when the last blur left its texture small (blur_passes): only the composite reads it.
	texture_scale := f32(1)
	filters := effect.filters[:effect.filter_count]
	for filter, index in filters {
		#partial switch filter.kind {
		case .Blur:
			flush_matrix(&texture, &current, depths, rect, &colors, &has_matrix)
			sigma := filter.amount * scale
			if sigma < 0.05 do continue

			upscale := effect.blend != 0
			for later in filters[index + 1:] {
				if later.kind == .Blur || later.kind == .Drop_Shadow do upscale = true
			}
			next := 1 - current
			keep: Maybe(Blur_Keep)
			if !upscale do keep = blur_keep(frame, int(done.owner), .Filter, transform, sigma)
			texture, texture_scale = blur_passes(
				texture,
				tmp,
				depths[next],
				rect,
				sigma,
				upscale,
				keep,
			)
			current = next

		case .Drop_Shadow:
			flush_matrix(&texture, &current, depths, rect, &colors, &has_matrix)
			sigma := filter.blur * 0.5 * scale
			offset := [2]f32{filter.x, filter.y} * scale

			source := texture
			source_scale := f32(1)
			axis: u8
			if sigma >= 2 * BLUR_LOW_SIGMA {
				source, source_scale = blur_passes(
					texture,
					int(done.depth) + 2,
					tmp,
					rect,
					sigma,
					upscale = false,
				)
				if source != texture do sigma = 0
			}
			if source == texture && sigma >= 0.05 {
				horizontal := pass_open(tmp, rect)
				if horizontal == 0 do continue
				batch_push(&state.batch, layer_instance(texture, rect, {}, sigma, 1))
				pass_close()
				source = horizontal
				axis = 2
			}

			next := 1 - current
			out := pass_open(depths[next], rect)
			if out == 0 do continue
			shadow := layer_instance(source, rect, offset, sigma, axis, source_scale)
			shadow.color1 = filter.color
			shadow.meta[3] = 1
			batch_push(&state.batch, shadow)
			batch_push(&state.batch, layer_instance(texture, rect, {}, 0, 0))
			pass_close()
			texture = out
			current = next

		case:
			colors = matrix_then(colors, filter_matrix(filter))
			has_matrix = true
		}
	}

	filtered := Filtered{texture, rect, texture_scale, colors, has_matrix}
	blend_depth := int(done.depth) + 2
	if done.flat do blend_depth = -1
	around: Maybe(Clip_Frame)
	if reach != {} do around = clip_frame
	filtered_push(frame, node, geometry, filtered, done.layer_fade, blend_depth, around)
}

// A filtered layer or backdrop, its color functions still to apply.
Filtered :: struct {
	texture:    u32,
	rect:       [4]f32, // device px
	// The scale texture holds rect at (blur_passes).
	scale:      f32,
	colors:     Color_Matrix,
	has_matrix: bool,
}

// Draws the baked blur of a node in place of its subtree.
baked_push :: proc(
	frame: ^Frame,
	node: ^Node,
	transform: Xform,
	blur: ^Baked_Blur,
	opacity: f32,
	clip_frame: Clip_Frame,
) {
	space := state.batch.space
	defer state.batch.space = space
	state.batch.space = DEVICE_SPACE

	effect := effect_of(frame, node)
	filtered := baked_filtered(blur, transform, effect.filters[:effect.filter_count])
	filtered_push(frame, node, node_space_of(transform, node), filtered, opacity, -1, clip_frame)
}

// The color functions after the last blur, or all of them for a backdrop, are left to apply.
@(private = "file")
baked_filtered :: proc(blur: ^Baked_Blur, transform: Xform, filters: []Filter) -> Filtered {
	filtered: Filtered
	filtered.texture = blur.texture
	filtered.rect, filtered.scale = baked_rect(blur, transform)
	filtered.colors = MATRIX_IDENTITY
	for filter in filters {
		#partial switch filter.kind {
		case .Blur:
			if blur.kind == .Backdrop do continue

			filtered.colors = MATRIX_IDENTITY
			filtered.has_matrix = false
		case .Drop_Shadow:
		case:
			filtered.colors = matrix_then(filtered.colors, filter_matrix(filter))
			filtered.has_matrix = true
		}
	}
	return filtered
}

// Draws a node's filtered layer through its mask, clip-path and, from blend_depth on, blend mode,
// inside the clips around it.
@(private = "file")
filtered_push :: proc(
	frame: ^Frame,
	node: ^Node,
	geometry: Node_Space,
	filtered: Filtered,
	opacity: f32,
	blend_depth: int,
	around: Maybe(Clip_Frame),
) {
	effect := effect_of(frame, node)
	texture := filtered.texture
	rect := filtered.rect
	instance := layer_instance(texture, rect, {}, 0, 0, filtered.scale)
	instance.params.w = opacity

	// The instance has one rounded clip: with a mask or a clip-path of its own, the box of the clips
	// around it cuts it.
	if clip_frame, ok := around.?; ok {
		if effect.mask < 0 && !effect.has_clip {
			instance.clip = clip_frame.clip
			instance.clip_radii = clip_frame.radii
			instance.clip_radii_y = clip_frame.radii_y
			state.batch.space.clip_xform = clip_frame.clip_xform
			state.batch.space.outer = clip_frame.outer
		} else {
			state.batch.space.outer = rect_to_clip(clip_device_rect(clip_frame))
		}
	}

	flags: u32
	if filtered.has_matrix do flags |= EFFECT_MATRIX

	size := [2]f32{node.box.w, node.box.h}
	mask_at, polygon_at: u32
	if effect.mask >= 0 {
		mask_at = paint_record(&frame.fills[effect.mask], size, {})
		flags |= EFFECT_MASK
		// mask-clip: border-box. Past it the mask repeats, which would show antialiased edges.
		instance.clip = rect_to_clip(geometry.box)
		state.batch.space.clip_xform = geometry.inverse
	}
	if effect.has_clip {
		if effect.clip == .Polygon || effect.clip == .Path {
			polygon_at = polygon_record(frame, effect, size)
			flags |= EFFECT_POLYGON
		} else {
			clip_shape(effect, geometry, &instance)
			state.batch.space.clip_xform = geometry.inverse
		}
	}

	if flags != 0 {
		at := effect_record(flags, mask_at, 0, polygon_at, filtered.colors)
		instance_record(&instance, at)
		local_mapping(&instance, geometry)
	}

	// A warped node blends where it lands, after its warp (draw_warped).
	if effect.blend != 0 && blend_depth >= 0 {
		backdrop := gpu_layer_texture(blend_depth, i32(rect[2]), i32(rect[3]))
		if backdrop != 0 {
			dui.batch_backdrop(&state.batch, blend_depth, rect)
			if state.batch.current.used >= LAYER_SLOTS - 1 do batch_close(&state.batch)
			instance.meta[2] = batch_slot(&state.batch, texture)
			instance.extra[0] = u16(batch_slot(&state.batch, backdrop))
			instance.meta[1] = effect.blend
		}
	}

	batch_push(&state.batch, instance)
}

// clip-path inset(), circle() and ellipse() as the instance's clip, in the node's rotated space.
clip_shape :: proc(effect: ^Effect, geometry: Node_Space, instance: ^Instance) {
	box := geometry.box
	px :: proc(length: Len, base, scale: f32) -> f32 {
		if length.pct do return length.value * base
		return length.value * scale
	}

	scale := geometry.scale.x
	if effect.clip == .Inset {
		top := px(effect.inset[0], box.h, scale)
		right := px(effect.inset[1], box.w, scale)
		bottom := px(effect.inset[2], box.h, scale)
		left := px(effect.inset[3], box.w, scale)
		instance.clip = {
			box.x + left,
			box.y + top,
			max(box.w - left - right, 0),
			max(box.h - top - bottom, 0),
		}
		instance.clip_radii = effect.round * scale
		return
	}
	if effect.clip == .Rect {
		top := px(effect.inset[0], box.h, scale)
		right := px(effect.inset[1], box.w, scale)
		bottom := px(effect.inset[2], box.h, scale)
		left := px(effect.inset[3], box.w, scale)
		instance.clip = {box.x + left, box.y + top, max(right - left, 0), max(bottom - top, 0)}
		instance.clip_radii = effect.round * scale
		return
	}
	if effect.clip == .Xywh {
		instance.clip = {
			box.x + px(effect.inset[0], box.w, scale),
			box.y + px(effect.inset[1], box.h, scale),
			max(px(effect.inset[2], box.w, scale), 0),
			max(px(effect.inset[3], box.h, scale), 0),
		}
		instance.clip_radii = effect.round * scale
		return
	}

	center := [2]f32 {
		box.x + px(effect.at[0], box.w, scale),
		box.y + px(effect.at[1], box.h, scale),
	}
	near := [2]f32 {
		min(center.x - box.x, box.x + box.w - center.x),
		min(center.y - box.y, box.y + box.h - center.y),
	}
	far := [2]f32 {
		max(center.x - box.x, box.x + box.w - center.x),
		max(center.y - box.y, box.y + box.h - center.y),
	}

	radius: [2]f32
	if effect.clip == .Circle {
		diagonal := math.sqrt(box.w * box.w + box.h * box.h) / math.SQRT_TWO
		switch effect.extent[0] {
		case .Length:
			radius.x = px(effect.radius[0], diagonal, scale)
		case .Closest_Side:
			radius.x = min(near.x, near.y)
		case .Farthest_Side:
			radius.x = max(far.x, far.y)
		}
		radius.y = radius.x
	} else {
		bases := [2]f32{box.w, box.h}
		for axis in 0 ..< 2 {
			switch effect.extent[axis] {
			case .Length:
				radius[axis] = px(effect.radius[axis], bases[axis], scale)
			case .Closest_Side:
				radius[axis] = near[axis]
			case .Farthest_Side:
				radius[axis] = far[axis]
			}
		}
	}

	radius = {max(radius.x, 0), max(radius.y, 0)}
	instance.clip = {center.x - radius.x, center.y - radius.y, 2 * radius.x, 2 * radius.y}
	instance.clip_radii = radius.x
	instance.clip_radii_y = radius.y
}

// backdrop-filter: what is under the node so far, filtered and drawn in its border box.
draw_backdrop :: proc(
	frame: ^Frame,
	node_idx: int,
	transform: Xform,
	clip_frame: Clip_Frame,
	opacity: f32,
) {
	node := &frame.nodes[node_idx]
	effect := effect_of(frame, node)
	geometry := node_space_of(transform, node)
	box := node_rect(xform_mul(transform, node.xform), node)

	space := state.batch.space
	defer state.batch.space = space

	backdrop: Filtered
	if blur := baked_blur(node_idx, .Backdrop); blur != nil {
		backdrop = baked_filtered(blur, transform, effect.backdrop[:effect.backdrop_count])
		state.batch.space = DEVICE_SPACE
	} else {
		sigma: f32
		for filter in effect.backdrop[:effect.backdrop_count] {
			if filter.kind == .Blur do sigma = filter.amount * geometry.scale.x
		}
		keep := blur_keep(frame, node_idx, .Backdrop, transform, sigma)
		depth := int(clip_frame.depth)
		screen := xform_rect(transform, frame.nodes[0].bounds)
		backdrop = backdrop_capture(effect, box, geometry.scale.x, depth, screen, false, keep)
	}
	if backdrop.texture == 0 do return

	instance := layer_instance(backdrop.texture, backdrop.rect, {}, 0, 0, backdrop.scale)
	instance_crop(&instance, box, backdrop.scale)
	instance.params.w = opacity
	if backdrop.has_matrix {
		instance_record(&instance, effect_record(EFFECT_MATRIX, 0, 0, 0, backdrop.colors))
	}
	backdrop_clip(&instance, node, geometry, clip_frame)
	batch_push(&state.batch, instance)
}

// Shrinks a layer's quad to box and the px around it, which holds all its clip lets through.
@(private = "file")
instance_crop :: proc(instance: ^Instance, box: Rect, scale: f32) {
	whole := clip_rect(instance.rect)
	kept := rect_intersect(whole, rect_expand(box, 2))
	if kept.w <= 0 || kept.h <= 0 do return

	instance.rect = rect_to_clip(kept)
	instance.uv = {
		(kept.x - whole.x) * scale,
		(kept.y - whole.y) * scale,
		(kept.x + kept.w - whole.x) * scale,
		(kept.y + kept.h - whole.y) * scale,
	}
}

// What is drawn under box so far (device px), blurred into the layers above depth; the other
// backdrop filters are left in colors, for the shader. Nothing outside within, the screen, gets into
// a blur. Without upscale a wide blur's texture stays small.
backdrop_capture :: proc(
	effect: ^Effect,
	box: Rect,
	scale: f32,
	depth: int,
	within: Rect,
	upscale := true,
	keep: Maybe(Blur_Keep) = nil,
) -> (
	backdrop: Filtered,
) {
	reach: f32
	for filter in effect.backdrop[:effect.backdrop_count] {
		if filter.kind == .Blur do reach += 3 * filter.amount * scale
	}

	read := rect_intersect(rect_expand(box, reach), within)
	x0 := math.floor(read.x)
	y0 := math.floor(read.y)
	x1 := math.ceil(read.x + read.w)
	y1 := math.ceil(read.y + read.h)
	rect := [4]f32{x0, y0, x1 - x0, y1 - y0}
	if rect[2] <= 0 || rect[3] <= 0 do return
	if reach > 0 do state.reads_around = true

	depths := [2]int{depth + 1, depth + 2}
	tmp := depth + 3

	state.batch.space = DEVICE_SPACE
	texture := gpu_layer_texture(depths[0], i32(rect[2]), i32(rect[3]))
	if texture == 0 do return
	dui.batch_backdrop(&state.batch, depths[0], rect)
	current := 0

	last_blur := -1
	filters := effect.backdrop[:effect.backdrop_count]
	for filter, index in filters {
		if filter.kind == .Blur do last_blur = index
	}

	backdrop.colors = MATRIX_IDENTITY
	backdrop.scale = 1
	for filter, index in filters {
		#partial switch filter.kind {
		case .Blur:
			sigma := filter.amount * scale
			if sigma < 0.05 do continue
			next := 1 - current
			kept: Maybe(Blur_Keep)
			if index == last_blur do kept = keep
			texture, backdrop.scale = blur_passes(
				texture,
				tmp,
				depths[next],
				rect,
				sigma,
				upscale || index != last_blur,
				kept,
			)
			current = next
		case .Drop_Shadow:
		case:
			backdrop.colors = matrix_then(backdrop.colors, filter_matrix(filter))
			backdrop.has_matrix = true
		}
	}

	backdrop.texture = texture
	backdrop.rect = rect
	return
}

// Clips a backdrop to the node's border box with its radii, in the node's rotated space.
backdrop_clip :: proc(
	instance: ^Instance,
	node: ^Node,
	geometry: Node_Space,
	clip_frame: Clip_Frame,
) {
	scale := geometry.scale.x
	clip := clip_frame
	clip_to(
		&clip,
		clip_frame,
		geometry.box,
		node.radius * scale,
		node.radius_y * scale,
		geometry.rotation,
	)

	instance.clip = clip.clip
	instance.clip_radii = clip.radii
	instance.clip_radii_y = clip.radii_y
	state.batch.space.clip_xform = clip.clip_xform
	state.batch.space.outer = clip.outer
}

// background-clip: text: the box's top background through the glyphs of the text inside it, in the
// nodes from texts_from to texts_to.
draw_text_clip :: proc(
	frame: ^Frame,
	node: ^Node,
	texts_from, texts_to: int,
	transform: Xform,
	clip_frame: Clip_Frame,
	opacity: f32,
	area: Rect,
) {
	if node.fill_kind == .None do return

	x0 := math.floor(area.x)
	y0 := math.floor(area.y)
	rect := [4]f32{x0, y0, math.ceil(area.x + area.w) - x0, math.ceil(area.y + area.h) - y0}
	if rect[2] <= 0 || rect[3] <= 0 do return

	space := state.batch.space
	defer state.batch.space = space

	mask := pass_open(int(state.free_depth), rect)
	if mask == 0 do return

	plain := clip_frame
	plain.clip = NO_CLIP
	plain.outer = NO_CLIP
	plain.clip_xform = MAT2_IDENTITY
	state.ink = Color{0, 0, 0, 255}
	for child_idx in texts_from ..< texts_to {
		child := &frame.nodes[child_idx]
		if child.kind != .Text do continue

		child_transform, _ := node_space(transform, child, plain)
		child_box := node_rect(child_transform, child)
		draw_text(frame, child, child_transform, child_box, &plain, 1, area)
	}
	state.ink = nil
	state.ink_span = 0
	pass_close()

	geometry := node_space_of(transform, node)
	state.batch.space = {MAT2_IDENTITY, clip_frame.clip_xform, clip_frame.outer, {}}
	instance := layer_instance(mask, rect, {}, 0, 0)
	instance.params.w = opacity
	instance.clip = clip_frame.clip
	instance.clip_radii = clip_frame.radii
	instance.clip_radii_y = clip_frame.radii_y
	if node.fill_kind == .Gradient {
		inset := bg_inset(node, node.fill_origin)
		paint := paint_record(&frame.fills[node.gradient], {node.box.w, node.box.h}, inset)
		at := effect_record(EFFECT_PAINT, 0, paint, 0, MATRIX_IDENTITY)
		instance.color0 = {u8(at), u8(at >> 8), u8(at >> 16), u8(at >> 24)}
		instance.meta[3] = 2
		local_mapping(&instance, geometry)
	} else {
		instance.color1 = node.fill
		instance.meta[3] = 1
	}
	batch_push(&state.batch, instance)
}

// text-shadow, the first on top, under the text: its glyphs in the shadow's color, offset and
// blurred.
draw_text_shadows :: proc(
	frame: ^Frame,
	node: ^Node,
	transform: Xform,
	box: Rect,
	clip_frame: ^Clip_Frame,
	opacity: f32,
	cull: Rect,
) {
	text_info := text_of(frame, node)
	if text_info.shadow_count == 0 do return

	scale := transform.scale
	shadows := frame.shadows[text_info.shadow_first:][:text_info.shadow_count]
	#reverse for shadow, i in shadows {
		sigma := shadow.blur * 0.5 * scale
		if sigma < SHADOW_SHARP_SIGMA {
			shifted := Rect{box.x + shadow.x * scale, box.y + shadow.y * scale, box.w, box.h}
			state.ink = shadow.color
			state.ink_span = shadow.span
			draw_text(frame, node, transform, shifted, clip_frame, opacity, cull)
			state.ink = nil
			state.ink_span = 0
			continue
		}

		shadow_idx := int(text_info.shadow_first) + i
		if shadow_cell_push(shadow_idx, transform, clip_frame, opacity, cull) do continue

		space := state.batch.space
		reach := 3 * sigma
		lines := shadow_lines(frame, text_info, box, shadow, scale)
		area := rect_intersect(
			rect_expand(xform_rect(mat2_xform(space.xform), lines), reach),
			cull,
		)
		rect := rect_whole_px(area)
		if rect[2] <= 0 || rect[3] <= 0 do continue

		glyph_cull := rect_expand(cull, reach)
		blurred, blurred_scale := shadow_passes(
			frame,
			node,
			transform,
			box,
			shadow,
			clip_frame^,
			rect,
			glyph_cull,
		)
		if blurred == 0 do continue

		state.batch.space = {MAT2_IDENTITY, space.clip_xform, space.outer, {}}
		instance := layer_instance(blurred, rect, {}, 0, 0, blurred_scale)
		instance.params.w = opacity
		instance.clip = clip_frame.clip
		instance.clip_radii = clip_frame.radii
		instance.clip_radii_y = clip_frame.radii_y
		batch_push(&state.batch, instance)
		state.batch.space = space
	}
}

// The box of a text's lines in the draw space, moved by the shadow's offset.
shadow_lines :: proc(
	frame: ^Frame,
	text_info: ^Text_Info,
	box: Rect,
	shadow: Shadow,
	scale: f32,
) -> Rect {
	lines := Rect{}
	for line, i in frame.lines[text_info.line_first:][:text_info.line_count] {
		line_rect := Rect {
			box.x + (shadow.x + line.x) * scale,
			box.y + (shadow.y + line.y) * scale,
			line.w * scale,
			line.h * scale,
		}
		if i == 0 {
			lines = line_rect
		} else {
			lines = rect_union(lines, line_rect)
		}
	}
	return lines
}

rect_whole_px :: proc(area: Rect) -> [4]f32 {
	x := math.floor(area.x)
	y := math.floor(area.y)
	return {x, y, math.ceil(area.x + area.w) - x, math.ceil(area.y + area.h) - y}
}

// Draws a text's glyphs in the shadow's color into a device-aligned layer over rect and blurs it:
// returns the texture and the scale it holds rect at, 0 without a layer.
shadow_passes :: proc(
	frame: ^Frame,
	node: ^Node,
	transform: Xform,
	box: Rect,
	shadow: Shadow,
	clip_frame: Clip_Frame,
	rect: [4]f32,
	cull: Rect,
) -> (
	u32,
	f32,
) {
	space := state.batch.space
	defer state.batch.space = space

	scale := transform.scale
	sigma := shadow.blur * 0.5 * scale
	state.batch.reach = 3 * sigma
	defer state.batch.reach = 0

	depth := int(state.free_depth)
	glyphs := pass_open(depth, rect)
	if glyphs == 0 do return 0, 1

	plain := clip_frame
	plain.clip = NO_CLIP
	plain.outer = NO_CLIP
	state.batch.space.outer = NO_CLIP
	shifted := Rect{box.x + shadow.x * scale, box.y + shadow.y * scale, box.w, box.h}
	state.ink = shadow.color
	state.ink_span = shadow.span
	draw_text(frame, node, transform, shifted, &plain, 1, cull)
	state.ink = nil
	state.ink_span = 0
	pass_close()

	state.batch.space = DEVICE_SPACE
	return blur_passes(glyphs, depth + 1, depth + 2, rect, sigma, false)
}
