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
	// With backdrop (a layer depth + 1), copies the target's pixels under layer_rect into that
	// layer's texture from its origin, for blend modes and backdrop filters to read.
	backdrop:     i32,
	// With copy (a texture), draws it 1:1 at layer_rect's origin, within copy_clip, times
	// copy_opacity, through a plain copy shader instead of the instance shader.
	copy:         u32,
	copy_clip:    [4]f32,
	copy_opacity: f32,
}

Batch :: struct {
	instances: [dynamic]Instance,
	commands:  [dynamic]Draw_Command,
	current:   Draw_Command,
	space:     Space,
}

NO_CLIP :: [4]f32{-1e9, -1e9, 2e9, 2e9}

batch_init :: proc(batch: ^Batch, allocator: mem.Allocator) {
	batch.instances = make([dynamic]Instance, 0, 1 << 12, allocator)
	batch.commands = make([dynamic]Draw_Command, 0, 64, allocator)
	batch.space = DEVICE_SPACE
}

batch_destroy :: proc(batch: ^Batch) {
	delete(batch.instances)
	delete(batch.commands)
}

batch_begin :: proc(batch: ^Batch) {
	clear(&batch.instances)
	clear(&batch.commands)
	batch.current = {}
	batch.space = DEVICE_SPACE
}

batch_slot :: proc(batch: ^Batch, texture: u32) -> u8 {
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

	return u8(batch.current.used - 1)
}

batch_push :: #force_inline proc(batch: ^Batch, instance: Instance) {
	instance := instance
	if shift := batch.space.shift; shift != {} {
		instance.rect.xy += shift
		if instance.clip.z < 1e8 do instance.clip.xy += shift
		// A shadow's uv is the box its inside leaves bare.
		if instance.meta[0] == u8(Instance_Kind.Shadow) && instance.uv.x > -1e5 {
			instance.uv.xy += shift
		}
	}
	instance.xform = batch.space.xform
	instance.clip_xform = batch.space.clip_xform
	instance.outer = batch.space.outer
	append(&batch.instances, instance)
}

batch_close :: proc(batch: ^Batch) {
	instance_count := len(batch.instances)
	batch.current.count = instance_count - batch.current.first
	if batch.current.count > 0 {
		append(&batch.commands, batch.current)
	}

	batch.current = {
		first = instance_count,
	}
}

// Rotated content: the bitmap atlases are axis-aligned, so text draws from glyph curves.
batch_rotated :: #force_inline proc(batch: ^Batch) -> bool {
	return batch.space.xform != MAT2_IDENTITY
}

// Marks where a layer opens (depth + 1, its device rect) or closes (-1) between draws.
batch_layer :: proc(batch: ^Batch, layer: i32, rect: [4]f32 = {}) {
	batch_close(batch)
	append(
		&batch.commands,
		Draw_Command{first = len(batch.instances), layer = layer, layer_rect = rect},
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
	if len(batch.instances) == 0 {
		if !target.cleared {
			gpu_clear_target(renderer, target)
		}
		return
	}

	instance_bytes := len(batch.instances) * size_of(Instance)
	camera := CAMERA_IDENTITY
	if target.camera.scale != 0 do camera = camera_words(target.camera)
	if gpu_pass_begin(renderer, target, raw_data(batch.instances), instance_bytes, camera) {
		gpu_commands(renderer, batch.commands[:])
		gpu_pass_end(renderer)
	}
	batch_begin(batch)
}
