#+build !js
#+private
package dui

import "core:math"

// Box.transform in the renderer. A transform without perspective draws its boxes in place, each
// instance through the space's 2x2 and shift, so text and edges stay sharp. One with perspective
// draws them upright into a layer, at up to twice the density, and composites the layer through
// the 3x3 from device px to its texels (layer_composite in gpu.wgsl).
Draw_Frame :: struct {
	warp:    bool,
	// What the frame changed, to put back.
	space:   Space,
	clip:    [4]f32,
	radii:   [4]f32,
	world:   Mat3,
	density: f32,
	// A warp's matrix and what it covers before it, in the commands' px.
	local:   Mat3,
	bounds:  Rect,
	// The layer: device px from origin at scale texels per px; texel is what bounds covers.
	texture: u32,
	origin:  [2]f32,
	scale:   f32,
	texel:   [4]f32,
	// The clip in device px around the frame.
	outer:   [4]f32,
}

// Texels per px a warped layer aims for: twice the density on a 1x screen, 1.5 times on 2x.
WARP_DENSITY :: 3

// kinds.w of a layer instance warped by the 3x3 in radii, radii_y and clip_radii.x.
LAYER_WARP :: 4

transform_begin :: proc(renderer: ^Renderer, command: Command) {
	frame := Draw_Frame {
		space   = renderer.batch.space,
		clip    = renderer.clip,
		radii   = renderer.clip_radii,
		world   = renderer.world,
		density = renderer.density,
		local   = command.mat,
		bounds  = command.rect,
		outer   = device_clip(renderer),
	}
	renderer.clip_radii = {}
	world := mat3_mul(renderer.world, command.mat)
	if mat3_affine(world) {
		d := renderer.density
		m := Mat2{world[0] / d, world[3] / d, world[1] / d, world[4] / d}
		inverse, ok := mat2_inverse(m)
		renderer.batch.space = {
			xform      = m,
			clip_xform = inverse,
			outer      = frame.outer,
			shift      = mat2_apply(inverse, {world[2], world[5]}),
		}
		renderer.clip = NO_CLIP
		// Flattened to a line or a point: nothing shows.
		if !ok do renderer.clip = {}
		renderer.world = world
		append(&renderer.frames, frame)
		return
	}

	d := renderer.density
	b := command.rect
	k := clamp(f32(WARP_DENSITY) / d, 1, 2)
	longest := max(b.w, b.h) * d * k
	if longest > LAYER_MAX - 2 do k *= (LAYER_MAX - 2) / longest
	dk := d * k
	x0, y0 := math.floor(b.x * dk), math.floor(b.y * dk)
	x1, y1 := math.ceil((b.x + b.w) * dk), math.ceil((b.y + b.h) * dk)
	w, h := max(x1 - x0, 1), max(y1 - y0, 1)

	flush(renderer)
	depth := 0
	for open in renderer.frames {
		if open.warp do depth += 1
	}
	texture := warp_texture(renderer, depth, u32(w), u32(h))
	if texture == 0 {
		renderer.clip = {}
		append(&renderer.frames, frame)
		return
	}

	frame.warp = true
	frame.texture = texture
	frame.origin = {x0, y0}
	frame.scale = dk
	frame.texel = {b.x * dk - x0, b.y * dk - y0, (b.x + b.w) * dk - x0, (b.y + b.h) * dk - y0}
	group := Group {
		target = {texture = texture, camera = {1, {-x0, -y0}}},
		opacity = 1,
	}
	append(&renderer.groups, group)
	append(&renderer.frames, frame)
	renderer.density = dk
	renderer.world = mat3_scale(dk, dk)
	renderer.batch.space = DEVICE_SPACE
	renderer.clip = NO_CLIP
}

transform_end :: proc(renderer: ^Renderer) {
	invariant(len(renderer.frames) > 0, "dui: transform ended without one open")
	frame := pop(&renderer.frames)
	if frame.warp {
		invariant(len(renderer.groups) > 0, "dui: warped transform ended without its group")
		flush(renderer)
		pop(&renderer.groups)
	}
	renderer.batch.space = frame.space
	renderer.clip = frame.clip
	renderer.clip_radii = frame.radii
	renderer.world = frame.world
	renderer.density = frame.density
	if !frame.warp do return

	// From the commands' px before the warp to device px after it, and from those to texels.
	forward := mat3_mul(frame.world, frame.local)
	inverse, ok := mat3_inverse(forward)
	if !ok do return

	to_texel := Mat3{frame.scale, 0, -frame.origin.x, 0, frame.scale, -frame.origin.y, 0, 0, 1}
	h := mat3_mul(to_texel, inverse)
	// The shader takes w <= 0 for behind the viewer, so in front must come out positive.
	b := frame.bounds
	centre := Vec2{b.x + b.w / 2, b.y + b.h / 2}
	if seen, front := mat3_point(forward, centre); front {
		if h[6] * seen.x + h[7] * seen.y + h[8] < 0 do h = -h
	}
	biggest: f32 = 0
	for value in h {
		biggest = max(biggest, abs(value))
	}
	if biggest <= 0 do return
	h /= biggest

	rect := frame.outer
	if bounds, whole := mat3_bounds(forward, b); whole {
		rect = clip_intersect({bounds.x, bounds.y, bounds.w, bounds.h}, frame.outer)
	} else if rect.z >= 1e8 {
		rect = {-1e5, -1e5, 2e5, 2e5}
	}
	if rect.z <= 0 || rect.w <= 0 do return

	slot := batch_slot(&renderer.batch, frame.texture)
	composite := Instance {
		rect       = rect,
		radii      = {h[0], h[1], h[2], h[3]},
		radii_y    = {h[4], h[5], h[6], h[7]},
		clip       = NO_CLIP,
		clip_radii = {h[8], 0, 0, 0},
		uv         = frame.texel,
		color0     = {255, 255, 255, 255},
		params     = {0, 0, 0, 1},
		meta       = {u8(Instance_Kind.Layer), 0, slot, LAYER_WARP},
	}
	space := renderer.batch.space
	renderer.batch.space = DEVICE_SPACE
	renderer.batch.space.outer = frame.outer
	batch_push(&renderer.batch, composite)
	renderer.batch.space = space
}

// The clip now in device px, as upright bounds: renderer.clip through the space, within its outer.
device_clip :: proc(renderer: ^Renderer) -> [4]f32 {
	space := renderer.batch.space
	clip := renderer.clip
	if clip.z >= 1e8 do return space.outer

	lo := [2]f32{max(f32), max(f32)}
	hi := [2]f32{min(f32), min(f32)}
	for corner in ([4][2]f32{{0, 0}, {1, 0}, {0, 1}, {1, 1}}) {
		p := mat2_apply(space.xform, clip.xy + corner * clip.zw + space.shift)
		lo = {min(lo.x, p.x), min(lo.y, p.y)}
		hi = {max(hi.x, p.x), max(hi.y, p.y)}
	}
	return clip_intersect({lo.x, lo.y, hi.x - lo.x, hi.y - lo.y}, space.outer)
}

clip_intersect :: proc(a, b: [4]f32) -> [4]f32 {
	if b.z >= 1e8 do return a
	if a.z >= 1e8 do return b

	x0, y0 := max(a.x, b.x), max(a.y, b.y)
	x1, y1 := min(a.x + a.z, b.x + b.z), min(a.y + a.w, b.y + b.w)
	return {x0, y0, max(0, x1 - x0), max(0, y1 - y0)}
}

// The warp layer texture of depth, at least w x h; it grows in steps so animated sizes reuse it.
warp_texture :: proc(renderer: ^Renderer, depth: int, w, h: u32) -> u32 {
	if renderer.device == nil || w > LAYER_MAX || h > LAYER_MAX do return 0

	for len(renderer.warp_textures) <= depth {
		append(&renderer.warp_textures, 0)
	}
	texture := renderer.warp_textures[depth]
	if texture != 0 {
		existing := renderer.textures[texture]
		if existing.w >= w && existing.h >= h do return texture

		gpu_delete_texture(renderer, texture)
		renderer.warp_textures[depth] = 0
		return warp_texture(renderer, depth, max(w, existing.w), max(h, existing.h))
	}

	step :: 128
	texture = gpu_create_target(
		renderer,
		min((w + step - 1) / step * step, LAYER_MAX),
		min((h + step - 1) / step * step, LAYER_MAX),
	)
	renderer.warp_textures[depth] = texture
	return texture
}

mat2_mul :: proc(a, b: Mat2) -> Mat2 {
	return {
		a[0] * b[0] + a[2] * b[1],
		a[1] * b[0] + a[3] * b[1],
		a[0] * b[2] + a[2] * b[3],
		a[1] * b[2] + a[3] * b[3],
	}
}

mat2_apply :: proc(m: Mat2, v: [2]f32) -> [2]f32 {
	return {m[0] * v.x + m[2] * v.y, m[1] * v.x + m[3] * v.y}
}

mat2_inverse :: proc(m: Mat2) -> (Mat2, bool) {
	det := m[0] * m[3] - m[2] * m[1]
	if abs(det) < 1e-12 do return MAT2_IDENTITY, false

	return {m[3] / det, -m[1] / det, -m[2] / det, m[0] / det}, true
}
