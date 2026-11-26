#+build !js
#+private
package doui

import "core:mem"

Instance_Kind :: enum u8 {
	Rect       = 0,
	Shadow     = 1,
	Glyph      = 2,
	Vector     = 3,
	Color      = 4,
	Color_Cell = 5,
}

Instance_Fill :: enum u8 {
	None     = 0,
	Solid    = 1,
	Gradient = 2,
	Image    = 3,
}

Stroke_Align :: enum u8 {
	Inside  = 0,
	Center  = 1,
	Outside = 2,
	Sides   = 3,
}

Instance :: struct {
	rect:       [4]f32,
	radii:      [4]f32,
	clip:       [4]f32,
	clip_radii: [4]f32,
	uv:         [4]f32,
	color0:     Color,
	color1:     Color,
	params:     [4]f32,
	meta:       [4]u8,
	extra:      [2]u16,
	xform:      Mat2,
	clip_xform: Mat2,
	outer:      [4]f32,
}

#assert(size_of(Instance) == 160)

Mat2 :: [4]f32

MAT2_IDENTITY :: Mat2{1, 0, 0, 1}

Space :: struct {
	xform, clip_xform: Mat2,
	outer:             [4]f32,
}

DEVICE_SPACE :: Space{MAT2_IDENTITY, MAT2_IDENTITY, NO_CLIP}

Draw_Command :: struct {
	first, count: int,
	textures:     [TEX_SLOTS]u32,
	used:         int,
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
	gpu_pass_begin(renderer, target, raw_data(batch.instances), instance_bytes)
	batch_draw(renderer)
	batch_begin(batch)
}

batch_draw :: proc(renderer: ^Renderer) {
	for &command in renderer.batch.commands {
		gpu_draw(renderer, i32(command.first), i32(command.count), &command.textures[0], i32(command.used))
	}
	gpu_pass_end(renderer)
}
