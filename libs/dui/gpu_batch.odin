#+build !js
package dui

import "core:mem"

Instance_Kind :: enum u8 {
	Rect       = 0,
	Shadow     = 1,
	Glyph      = 2,
	Vector     = 3,
	Color      = 4,
	Color_Cell = 5,
	Layer      = 6,
}

Instance_Fill :: enum u8 {
	None     = 0,
	Solid    = 1,
	Gradient = 2,
	Image    = 3,
	// A paint record in the bands storage (gpu.wgsl css_paint), its offset in color0's bytes.
	Paint    = 4,
}

// What both axes of the point between two contours of an effect record's polygon are (gpu.wgsl
// layer_effects). Each contour closes on its own first point.
CONTOUR_BREAK :: 1e9

Stroke_Align :: enum u8 {
	Inside  = 0,
	Center  = 1,
	Outside = 2,
	Sides   = 3,
}

Instance :: struct {
	rect:         [4]f32,
	radii:        [4]f32,
	clip:         [4]f32,
	clip_radii:   [4]f32,
	uv:           [4]f32,
	color0:       Color,
	color1:       Color,
	params:       [4]f32,
	meta:         [4]u8,
	extra:        [2]u16,
	xform:        Mat2,
	clip_xform:   Mat2,
	outer:        [4]f32,
	// Vertical corner radii for elliptical corners; 0 takes the radius from radii.
	radii_y:      [4]f32,
	clip_radii_y: [4]f32,
}

#assert(size_of(Instance) == 192)

Fast_Kind :: enum u8 {
	Glyph = 0,
	Rect  = 1,
}

Fast_Quad :: struct {
	rect:   [4]f32,
	clip:   [4]f32,
	uv:     [4]f32,
	color0: Color,
	color1: Color,
	extra:  f32,
	meta:   [4]u8, // [0]=Fast_Kind, [1]=tex_slot, [2]=flags (1: fill, 2: linear glyph), [3]=0
}

#assert(size_of(Fast_Quad) == 64)

Mat2 :: [4]f32

MAT2_IDENTITY :: Mat2{1, 0, 0, 1}

// How instances map to device px: device = xform * (pos + shift), where pos is what instances
// hold. clip_xform takes device px to the space clip rects are in, plus shift; outer is a clip in
// device px.
Space :: struct {
	xform, clip_xform: Mat2,
	outer:             [4]f32,
	shift:             [2]f32,
}

DEVICE_SPACE :: Space {
	xform      = MAT2_IDENTITY,
	clip_xform = MAT2_IDENTITY,
	outer      = NO_CLIP,
}

Draw_Command :: struct {
	first, count: int,
	textures:     [TEX_SLOTS]u32,
	used:         int,
	layer:        i32,
	layer_rect:   [4]f32,
	// A layer drawn at this scale of its instances' space; 0 is 1.
	layer_scale:  f32,
	// With target, the layer is drawn into this texture of the caller's, not its depth's.
	target:       u32,
	// How far around a px the passes reading the layer look: a scissored draw fills that too.
	reach:        f32,
	// With backdrop (a layer depth + 1), copies the target's pixels under layer_rect into that
	// layer's texture from its origin, for blend modes and backdrop filters to read.
	backdrop:     i32,
	// With copy (a texture), draws it 1:1 at layer_rect's origin, within copy_clip, times
	// copy_opacity, through a plain copy shader instead of the instance shader.
	copy:         u32,
	copy_clip:    [4]f32,
	copy_opacity: f32,
	fast:         bool,
}

Batch :: struct {
	instances:    [dynamic]Instance,
	fast_quads:   [dynamic]Fast_Quad,
	commands:     [dynamic]Draw_Command,
	current:      Draw_Command,
	space:        Space,
	// Draw_Command.reach of the layers opened from now on.
	reach:        f32,
	fast_enabled: bool,
}

NO_CLIP :: [4]f32{-1e9, -1e9, 2e9, 2e9}

batch_init :: proc(batch: ^Batch, allocator: mem.Allocator) {
	batch.instances = make([dynamic]Instance, 0, 256, allocator)
	batch.fast_quads = make([dynamic]Fast_Quad, 0, 256, allocator)
	batch.commands = make([dynamic]Draw_Command, 0, 16, allocator)
	batch.space = DEVICE_SPACE
}

batch_destroy :: proc(batch: ^Batch) {
	delete(batch.instances)
	delete(batch.fast_quads)
	delete(batch.commands)
}

batch_begin :: proc(batch: ^Batch) {
	clear(&batch.instances)
	clear(&batch.fast_quads)
	clear(&batch.commands)
	batch.current = {}
	batch.space = DEVICE_SPACE
	batch.reach = 0
}

batch_can_fast :: #force_inline proc(batch: ^Batch) -> bool {
	return(
		batch.fast_enabled &&
		batch.space.xform == MAT2_IDENTITY &&
		batch.space.clip_xform == MAT2_IDENTITY &&
		batch.space.outer.z >= 1e8 \
	)
}

batch_ensure_fast :: #force_inline proc(batch: ^Batch) {
	if !batch.current.fast {
		if len(batch.instances) > batch.current.first {
			batch_close(batch)
		}
		batch.current = {
			first = len(batch.fast_quads),
			fast  = true,
		}
	}
}

batch_ensure_slow :: #force_inline proc(batch: ^Batch) {
	if batch.current.fast {
		if len(batch.fast_quads) > batch.current.first {
			batch_close(batch)
		} else {
			batch.current = {
				first = len(batch.instances),
				fast  = false,
			}
		}
	}
}

batch_slot :: proc(batch: ^Batch, texture: u32) -> u8 {
	batch_ensure_slow(batch)
	for slot_idx in 0 ..< batch.current.used {
		if batch.current.textures[slot_idx] == texture {
			return u8(slot_idx)
		}
	}

	if batch.current.used == TEX_SLOTS {
		batch_close(batch)
	}

	batch.current.textures[batch.current.used] = texture
	batch.current.used += 1
	invariant(batch.current.used <= TEX_SLOTS, "dui: batch texture slots overflowed")

	return u8(batch.current.used - 1)
}

batch_slot_fast :: proc(batch: ^Batch, texture: u32) -> u8 {
	batch_ensure_fast(batch)
	for slot_idx in 0 ..< batch.current.used {
		if batch.current.textures[slot_idx] == texture {
			return u8(slot_idx)
		}
	}

	if batch.current.used == TEX_SLOTS {
		batch_close(batch)
		batch.current = {
			first = len(batch.fast_quads),
			fast  = true,
		}
	}

	batch.current.textures[batch.current.used] = texture
	batch.current.used += 1
	invariant(batch.current.used <= TEX_SLOTS, "dui: batch texture slots overflowed")

	return u8(batch.current.used - 1)
}

batch_alloc :: #force_inline proc(batch: ^Batch) -> ^Instance {
	batch_ensure_slow(batch)
	n := len(batch.instances)
	non_zero_resize(&batch.instances, n + 1)
	return &batch.instances[n]
}

batch_alloc_fast :: #force_inline proc(batch: ^Batch) -> ^Fast_Quad {
	batch_ensure_fast(batch)
	invariant(
		batch.space.xform == MAT2_IDENTITY &&
		batch.space.clip_xform == MAT2_IDENTITY &&
		batch.space.outer.z >= 1e8,
		"dui: fast quad allocated outside identity device space",
	)
	n := len(batch.fast_quads)
	non_zero_resize(&batch.fast_quads, n + 1)
	return &batch.fast_quads[n]
}

batch_push :: #force_inline proc(batch: ^Batch, instance: Instance) {
	dst := batch_alloc(batch)
	dst^ = instance
	if shift := batch.space.shift; shift != {} {
		dst.rect.xy += shift
		if dst.clip.z < 1e8 do dst.clip.xy += shift
		// A shadow's uv is the box its inside leaves bare.
		if dst.meta[0] == u8(Instance_Kind.Shadow) && dst.uv.x > -1e5 {
			dst.uv.xy += shift
		}
	}
	dst.xform = batch.space.xform
	dst.clip_xform = batch.space.clip_xform
	dst.outer = batch.space.outer
}

batch_close :: proc(batch: ^Batch) {
	total := len(batch.fast_quads) if batch.current.fast else len(batch.instances)
	batch.current.count = total - batch.current.first
	invariant(batch.current.count >= 0, "dui: batch command count is negative")
	if batch.current.count > 0 {
		append(&batch.commands, batch.current)
	}

	batch.current = {
		first = len(batch.instances),
		fast  = false,
	}
}

// Rotated content: the bitmap atlases are axis-aligned, so text draws from glyph curves.
batch_rotated :: #force_inline proc(batch: ^Batch) -> bool {
	return batch.space.xform != MAT2_IDENTITY
}

// Marks where a layer opens (depth + 1, its device rect) or closes (-1) between draws.
// scale draws the layer smaller than rect: its texels start at rect's origin, at scale of a px.
// target draws it into a texture of the caller's (target_create) instead of its depth's.
batch_layer :: proc(
	batch: ^Batch,
	layer: i32,
	rect: [4]f32 = {},
	scale: f32 = 1,
	target: u32 = 0,
) {
	batch_close(batch)
	append(
		&batch.commands,
		Draw_Command {
			first = len(batch.instances),
			layer = layer,
			layer_rect = rect,
			layer_scale = scale,
			target = target,
			reach = batch.reach,
		},
	)
}

batch_backdrop :: proc(batch: ^Batch, depth: int, rect: [4]f32) {
	batch_close(batch)
	append(
		&batch.commands,
		Draw_Command{first = len(batch.instances), backdrop = i32(depth + 1), layer_rect = rect},
	)
}

batch_copy :: proc(batch: ^Batch, texture: u32, rect, clip: [4]f32, opacity: f32) {
	batch_close(batch)
	append(
		&batch.commands,
		Draw_Command {
			first = len(batch.instances),
			layer_rect = rect,
			copy = texture,
			copy_clip = clip,
			copy_opacity = opacity,
		},
	)
}

@(private)
batch_flush :: proc(renderer: ^Renderer, target: ^Target) {
	batch := &renderer.batch
	batch_close(batch)
	if len(batch.instances) == 0 && len(batch.fast_quads) == 0 && len(batch.commands) == 0 {
		if !target.cleared {
			gpu_clear_target(renderer, target)
		}
		return
	}

	instance_bytes := len(batch.instances) * size_of(Instance)
	fast_bytes := len(batch.fast_quads) * size_of(Fast_Quad)
	camera := CAMERA_IDENTITY
	if target.camera.scale != 0 do camera = camera_words(target.camera)
	if gpu_pass_begin(
		renderer,
		target,
		raw_data(batch.instances),
		instance_bytes,
		camera,
		fast_quads = raw_data(batch.fast_quads),
		fast_size = fast_bytes,
	) {
		when DUI_ASSERTS {
			for command in batch.commands {
				bound := len(batch.fast_quads) if command.fast else len(batch.instances)
				invariant(
					command.first >= 0 &&
					command.count >= 0 &&
					command.first + command.count <= bound,
					"dui: draw command range is outside its buffer",
				)
			}
		}
		gpu_commands(renderer, batch.commands[:])
		gpu_pass_end(renderer)
	}
	batch_begin(batch)
}
