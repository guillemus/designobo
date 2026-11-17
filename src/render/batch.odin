package renderer

import "core:mem"

Instance_Kind :: enum u8 {
	Rect       = 0,
	Shadow     = 1,
	Glyph      = 2,
	Vector     = 3, // glyph drawn from its curves (curves.odin)
	Color      = 4, // color glyph drawn by its paint program (colr.odin)
	Color_Cell = 5, // color glyph from its RGBA atlas cell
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
	rect:       [4]f32, // x, y, w, h
	radii:      [4]f32, // tl, tr, br, bl
	clip:       [4]f32, // rounded clip rect, w >= 1e8 means none
	clip_radii: [4]f32,
	uv:         [4]f32, // image/glyph uv rect, gradient start/end relative to rect.xy, or em box
	color0:     Color, // fill, text or shadow color (straight alpha)
	color1:     Color, // stroke color
	params:     [4]f32, // quad padding, stroke width, shadow sigma | glyph sharpen, opacity
	meta:       [4]u8, // kind, fill, texture slot, stroke align
	extra:      [2]u16, // gradient ramp row and Stroke_Style, or a vector glyph's band record (lo, hi)
	// Set by batch_push from the batch's space.
	xf:         Mat2, // rect space to device
	clip_xf:    Mat2, // device to the clip rect's space
	outer:      [4]f32, // a device clip rect around a clip in another space, w >= 1e8 means none
}

#assert(size_of(Instance) == 160)

// Where instances draw: what a rotated node's subtree sets for the instances it pushes.
Space :: struct {
	xf, clip_xf: Mat2,
	outer:       [4]f32,
}

DEVICE_SPACE :: Space{MAT2_IDENTITY, MAT2_IDENTITY, NO_CLIP}

Draw_Cmd :: struct {
	first, count: int,
	textures:     [TEX_SLOTS]u32,
	used:         int,
}

Batch :: struct {
	instances: [dynamic]Instance,
	cmds:      [dynamic]Draw_Cmd,
	cur:       Draw_Cmd,
	space:     Space,
}

NO_CLIP :: [4]f32{-1e9, -1e9, 2e9, 2e9}

batch_init :: proc(b: ^Batch, allocator: mem.Allocator) {
	b.instances = make([dynamic]Instance, 0, 1 << 16, allocator)
	b.cmds = make([dynamic]Draw_Cmd, 0, 64, allocator)
	b.space = DEVICE_SPACE
}

batch_begin :: proc(b: ^Batch) {
	clear(&b.instances)
	clear(&b.cmds)
	b.cur = {}
	b.space = DEVICE_SPACE
}

// Rotated content: the bitmap atlases are axis-aligned, so text draws from glyph curves.
batch_rotated :: #force_inline proc(b: ^Batch) -> bool {
	return b.space.xf != MAT2_IDENTITY
}

// Returns the texture slot for `tex` in the current draw command, closing the command when all
// slots are taken. Call before pushing the instance that samples it.
batch_slot :: proc(b: ^Batch, tex: u32) -> u8 {
	for i in 0 ..< b.cur.used {
		if b.cur.textures[i] == tex {
			return u8(i)
		}
	}

	if b.cur.used == TEX_SLOTS {
		batch_close(b)
	}

	b.cur.textures[b.cur.used] = tex
	b.cur.used += 1
	return u8(b.cur.used - 1)
}

batch_push :: #force_inline proc(b: ^Batch, inst: Instance) {
	inst := inst
	inst.xf, inst.clip_xf, inst.outer = b.space.xf, b.space.clip_xf, b.space.outer
	append(&b.instances, inst)
}

batch_close :: proc(b: ^Batch) {
	n := len(b.instances)
	b.cur.count = n - b.cur.first
	if b.cur.count > 0 {
		append(&b.cmds, b.cur)
	}

	b.cur = {
		first = n,
	}
}

batch_flush :: proc(b: ^Batch, w, h: f32) {
	batch_close(b)
	if len(b.instances) == 0 {
		return
	}

	gpu_pass_begin(w, h, st.ramps.texture, raw_data(b.instances), len(b.instances) * size_of(Instance))
	batch_draw(b)
}

batch_draw :: proc(b: ^Batch) {
	for &cmd in b.cmds {
		gpu_draw(i32(cmd.first), i32(cmd.count), &cmd.textures[0], i32(cmd.used))
	}
	gpu_pass_end()
}
