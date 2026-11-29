package renderer

import "core:mem"

Instance_Kind :: enum u8 {
	Rect       = 0,
	Shadow     = 1,
	Glyph      = 2,
	Vector     = 3, // glyph drawn from its curves (curves.odin)
	Color      = 4, // color glyph drawn by its paint program (colr.odin)
	Color_Cell = 5, // color glyph from its RGBA atlas cell
	Layer      = 6,
}

Instance_Fill :: enum u8 {
	None     = 0,
	Solid    = 1,
	Gradient = 2,
	Image    = 3,
}

// One quad. Everything is in device pixels of the drawing buffer, or for a rotated node in its
// draw space (xform_split), which xf maps to device pixels; the shader does the rest.
Instance :: struct {
	rect:         [4]f32, // x, y, w, h
	radii:        [4]f32, // tl, tr, br, bl
	clip:         [4]f32, // rounded clip rect, w >= 1e8 means none
	clip_radii:   [4]f32,
	uv:           [4]f32, // image/glyph uv rect, gradient start/end relative to rect.xy, or em box
	color0:       Color, // fill, text or shadow color (straight alpha)
	color1:       Color, // stroke color
	params:       [4]f32, // quad padding, stroke width, shadow sigma | glyph sharpen, opacity
	meta:         [4]u8, // kind, fill, texture slot, stroke align
	extra:        [2]u16, // gradient ramp row and Stroke_Style, or a vector glyph's band record (lo, hi)
	// Set by batch_push from the batch's space.
	xform:        Mat2, // rect space to device
	clip_xform:   Mat2, // device to the clip rect's space
	outer:        [4]f32, // a device clip rect around a clip in another space, w >= 1e8 means none
	radii_y:      [4]f32,
	clip_radii_y: [4]f32,
}

#assert(size_of(Instance) == 192)

// Where instances draw: what a rotated node's subtree sets for the instances it pushes.
Space :: struct {
	xform, clip_xform: Mat2,
	outer:             [4]f32,
}

DEVICE_SPACE :: Space{MAT2_IDENTITY, MAT2_IDENTITY, NO_CLIP}

Draw_Command :: struct {
	first, count: int,
	textures:     [TEX_SLOTS]u32,
	used:         int,
	layer:        i32,
	layer_rect:   [4]f32,
}

Batch :: struct {
	instances: [dynamic]Instance,
	commands:  [dynamic]Draw_Command,
	current:   Draw_Command,
	space:     Space,
}

NO_CLIP :: [4]f32{-1e9, -1e9, 2e9, 2e9}

batch_init :: proc(batch: ^Batch, allocator: mem.Allocator) {
	batch.instances = make([dynamic]Instance, 0, 1 << 16, allocator)
	batch.commands = make([dynamic]Draw_Command, 0, 64, allocator)
	batch.space = DEVICE_SPACE
}

batch_begin :: proc(batch: ^Batch) {
	clear(&batch.instances)
	clear(&batch.commands)
	batch.current = {}
	batch.space = DEVICE_SPACE
}

// Rotated content: the bitmap atlases are axis-aligned, so text draws from glyph curves.
batch_rotated :: #force_inline proc(batch: ^Batch) -> bool {
	return batch.space.xform != MAT2_IDENTITY
}

// Returns the texture slot for `texture` in the current draw command, closing the command when all
// slots are taken. Call before pushing the instance that samples it.
batch_slot :: proc(batch: ^Batch, texture: u32) -> u8 {
	for i in 0 ..< batch.current.used {
		if batch.current.textures[i] == texture {
			return u8(i)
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

batch_layer :: proc(batch: ^Batch, layer: i32, rect: [4]f32 = {}) {
	batch_close(batch)
	append(
		&batch.commands,
		Draw_Command{first = len(batch.instances), layer = layer, layer_rect = rect},
	)
}

batch_flush :: proc(batch: ^Batch, w, h: f32, ramp: u32) {
	batch_close(batch)
	if len(batch.instances) == 0 {
		return
	}

	instance_bytes := len(batch.instances) * size_of(Instance)
	gpu_pass_begin(w, h, ramp, raw_data(batch.instances), instance_bytes)
	batch_draw(batch)
}

batch_draw :: proc(batch: ^Batch) {
	gpu_commands(batch.commands[:])
	gpu_pass_end()
}
