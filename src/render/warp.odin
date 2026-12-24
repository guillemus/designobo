package renderer

import "core:math"
import "core:math/linalg"
import "core:slice"
import dui "libs:dui"

// CSS transforms as 4x4 matrices. Only the plane z = 0 is drawn, so a node's matrix reduces to a 3x3
// on (x, y, 1): an affine one joins its xform, one with perspective becomes a Warp, and the node
// paints flat into a layer that is drawn back through it (draw_warped). transform-style:
// preserve-3d is not supported: children are flattened into their parent's plane.

Mat3 :: matrix[3, 3]f32
Mat4 :: matrix[4, 4]f32

// The plane is cut where w falls below this, just in front of the viewer.
NEAR_W :: 1e-3

Warp :: struct {
	// The node's own, in its parent's paint space (frame units after the ancestors' xform).
	plane:       Mat3,
	// Every warp from the root down to the node's, in turn, and its inverse for hit testing.
	projection:  Mat3,
	inverse:     Mat3,
	// The projection_index of the node's parent: the space its bounds are in.
	above:       u32,
	// The subtree before plane; Node.bounds is after.
	flat_bounds: Rect,
	// Edge-on, wholly behind the viewer, or a back face with backface-visibility: hidden.
	hidden:      bool,
}

warp_of :: #force_inline proc(frame: ^Frame, node: ^Node) -> ^Warp {
	if node.warp_index == 0 do return nil
	return &frame.warps[node.warp_index - 1]
}

xform_mat3 :: proc(t: Xform) -> Mat3 {
	return Mat3{t.scale, t.xy, t.offset_x, t.yx, t.scale_y, t.offset_y, 0, 0, 1}
}

mat3_xform :: proc(m: Mat3) -> Xform {
	return {
		offset_x = m[0, 2],
		offset_y = m[1, 2],
		scale = m[0, 0],
		xy = m[0, 1],
		yx = m[1, 0],
		scale_y = m[1, 1],
	}
}

mat3_inverse :: proc(m: Mat3) -> (Mat3, bool) {
	if abs(linalg.determinant(m)) < 1e-12 do return {}, false
	return linalg.inverse(m), true
}

translate4 :: proc(x, y, z: f32) -> Mat4 {
	m := Mat4(1)
	m[0, 3], m[1, 3], m[2, 3] = x, y, z
	return m
}

// Rotation about a unit axis, CSS rotate3d(): rotateX, rotateY and rotate are its axes.
rotation4 :: proc(axis: [3]f32, degrees: f32) -> Mat4 {
	angle := degrees * math.RAD_PER_DEG
	c, s := snap_unit(math.cos(angle)), snap_unit(math.sin(angle))
	t := 1 - c
	x, y, z := axis.x, axis.y, axis.z

	return Mat4 {
		c + x * x * t,
		x * y * t - z * s,
		x * z * t + y * s,
		0,
		y * x * t + z * s,
		c + y * y * t,
		y * z * t - x * s,
		0,
		z * x * t - y * s,
		z * y * t + x * s,
		c + z * z * t,
		0,
		0,
		0,
		0,
		1,
	}
}

function_matrix :: proc(function: Transform_Fn, box: Rect) -> Mat4 {
	m := Mat4(1)
	values := function.values

	switch function.kind {
	case .Translate:
		x, y := values[0], values[1]
		if 0 in function.percent do x *= box.w
		if 1 in function.percent do y *= box.h
		m = translate4(x, y, 0)
	case .Translate_Z:
		m = translate4(0, 0, values[0])
	case .Scale:
		m[0, 0], m[1, 1] = values[0], values[1]
	case .Scale_Z:
		m[2, 2] = values[0]
	case .Rotate:
		m = rotation4({0, 0, 1}, values[0])
	case .Rotate_X:
		m = rotation4({1, 0, 0}, values[0])
	case .Rotate_Y:
		m = rotation4({0, 1, 0}, values[0])
	case .Rotate_3D:
		m = rotation4({values[0], values[1], values[2]}, values[3])
	case .Skew:
		m[0, 1] = math.tan(values[0] * math.RAD_PER_DEG)
		m[1, 0] = math.tan(values[1] * math.RAD_PER_DEG)
	case .Perspective:
		m[3, 2] = -1 / max(values[0], 1)
	}

	return m
}

// A node's transform functions about its transform-origin, after its parent's perspective about
// the perspective-origin, in frame units.
node_matrix :: proc(frame: ^Frame, node, parent: ^Node) -> Mat4 {
	m := Mat4(1)
	for function in frame.transforms[node.transform_first:][:node.transform_count] {
		m *= function_matrix(function, node.box)
	}

	origin_x, origin_y := node_origin(node)
	m = translate4(origin_x, origin_y, 0) * m * translate4(-origin_x, -origin_y, 0)

	if parent != nil && parent.perspective > 0 {
		x, y := perspective_origin(parent)
		depth := Mat4(1)
		depth[3, 2] = -1 / max(parent.perspective, 1)
		m = translate4(x, y, 0) * depth * translate4(-x, -y, 0) * m
	}

	return m
}

// perspective-origin in frame units.
perspective_origin :: proc(node: ^Node) -> (x, y: f32) {
	x, y = node.perspective_origin[0], node.perspective_origin[1]
	if 0 in node.perspective_percent do x *= node.box.w
	if 1 in node.perspective_percent do y *= node.box.h
	return node.box.x + x, node.box.y + y
}

// What a 4x4 does to the plane z = 0.
plane_of :: proc(m: Mat4) -> Mat3 {
	return Mat3{m[0, 0], m[0, 1], m[0, 3], m[1, 0], m[1, 1], m[1, 3], m[3, 0], m[3, 1], m[3, 3]}
}

Node_Plane :: enum u8 {
	Affine, // drawn as a plain transform
	Warped, // drawn through a layer
	Hidden, // not drawn
}

// Where a node's own transform sends its layout plane, in its parent's paint space (frame units
// after lead, the ancestors' xform). Affine, it is the node's xform, lead included; else the warp
// after lead.
node_plane :: proc(
	frame: ^Frame,
	node, parent: ^Node,
	lead: Xform,
) -> (
	plane: Mat3,
	kind: Node_Plane,
) {
	m := node_matrix(frame, node, parent)
	plane = plane_of(m)

	lead_m := xform_mat3(lead)
	lead_inverse, ok := mat3_inverse(lead_m)
	if !ok do return {}, .Hidden
	warp := lead_m * plane * lead_inverse

	// A hidden node keeps where it would land, for its box, like Chrome's.
	// CSS: the back face shows when the inverse's m33 is negative; that cofactor is det(plane).
	back := linalg.determinant(plane) * linalg.determinant(m) < 0
	if node.backface_hidden && back do return warp, .Hidden
	if abs(linalg.determinant(plane)) < 1e-6 do return warp, .Hidden

	if abs(plane[2, 0]) < 1e-7 && abs(plane[2, 1]) < 1e-7 {
		if plane[2, 2] < NEAR_W do return warp, .Hidden

		for row in 0 ..< 3 {
			for col in 0 ..< 3 do plane[row, col] /= plane[2, 2]
		}
		return lead_m * plane, .Affine
	}

	return warp, .Warped
}

warp_w :: #force_inline proc(m: Mat3, p: [2]f32) -> f32 {
	return m[2, 0] * p.x + m[2, 1] * p.y + m[2, 2]
}

warp_point :: #force_inline proc(m: Mat3, p: [2]f32) -> [2]f32 {
	w := warp_w(m, p)
	return {
		(m[0, 0] * p.x + m[0, 1] * p.y + m[0, 2]) / w,
		(m[1, 0] * p.x + m[1, 1] * p.y + m[1, 2]) / w,
	}
}

rect_corners :: proc(r: Rect) -> [4][2]f32 {
	return {{r.x, r.y}, {r.x + r.w, r.y}, {r.x + r.w, r.y + r.h}, {r.x, r.y + r.h}}
}

// The box holding the part of a convex polygon in front of the viewer once m maps it; ok is false
// when no part is.
warp_bounds :: proc(m: Mat3, polygon: [][2]f32) -> (bounds: Rect, ok: bool) {
	lo := [2]f32{max(f32), max(f32)}
	hi := [2]f32{-max(f32), -max(f32)}
	take :: #force_inline proc(m: Mat3, p: [2]f32, lo, hi: ^[2]f32) {
		mapped := warp_point(m, p)
		lo^ = {min(lo.x, mapped.x), min(lo.y, mapped.y)}
		hi^ = {max(hi.x, mapped.x), max(hi.y, mapped.y)}
	}

	for p, i in polygon {
		q := polygon[(i + 1) % len(polygon)]
		w_p, w_q := warp_w(m, p), warp_w(m, q)
		if w_p >= NEAR_W {
			take(m, p, &lo, &hi)
			ok = true
		}
		if (w_p >= NEAR_W) != (w_q >= NEAR_W) {
			t := (NEAR_W - w_p) / (w_q - w_p)
			take(m, p + (q - p) * t, &lo, &hi)
			ok = true
		}
	}

	if !ok do return {}, false
	return {lo.x, lo.y, hi.x - lo.x, hi.y - lo.y}, true
}

warp_rect :: proc(m: Mat3, r: Rect) -> (Rect, bool) {
	corners := rect_corners(r)
	return warp_bounds(m, corners[:])
}

// Where the point (x, y) of a projection's space is in the flat space before it; ok is false when
// it shows nothing of that plane.
unproject :: proc(frame: ^Frame, projection_index: u32, x, y: f32) -> (point: [2]f32, ok: bool) {
	if projection_index == 0 do return {x, y}, true

	inverse := frame.warps[projection_index - 1].inverse
	w := warp_w(inverse, {x, y})
	if w <= 0 do return {}, false
	return warp_point(inverse, {x, y}), true
}

// A warped layer is drawn at most this many texels per flat device px, where perspective magnifies
// it, and at least this few; it holds at most WARP_MAX_TEXELS.
WARP_MAX_SCALE :: 4
WARP_MIN_SCALE :: 1.0 / 16
WARP_MAX_TEXELS :: 4096 * 4096
WARP_MAX_SIDE :: 8190 // under dui's largest layer texture, 8192

// Draws a node with perspective: its subtree flat into a layer, then the layer through its warp,
// under the clips of its ancestors. The layer holds only the flat part that lands in cull, at the
// resolution its most magnified part needs.
draw_warped :: proc(
	frame: ^Frame,
	node_idx: int,
	transform: Xform,
	cull: Rect,
	clip_frame: Clip_Frame,
	opacity: f32,
) {
	node := &frame.nodes[node_idx]
	warp := warp_of(frame, node)
	camera := xform_mat3(transform)
	camera_inverse, camera_ok := mat3_inverse(camera)
	if !camera_ok do return

	// Flat device px to device px, and back.
	landed := camera * warp.plane * camera_inverse
	back, back_ok := mat3_inverse(landed)
	if !back_ok do return

	shown := rect_intersect(xform_rect(transform, node.bounds), cull)
	if shown.w <= 0 || shown.h <= 0 do return

	// What lands in shown, unless shown reaches past the horizon, where the plane goes on forever.
	area := xform_rect(transform, warp.flat_bounds)
	ahead := true
	for corner in rect_corners(shown) {
		if warp_w(back, corner) <= 0 do ahead = false
	}
	if ahead {
		seen, _ := warp_rect(back, shown)
		area = rect_intersect(area, seen)
	}
	if area.w <= 0 || area.h <= 0 do return

	scale := warp_scale(landed, area)
	most := math.sqrt(WARP_MAX_TEXELS / (area.w * area.h))
	scale = min(scale, WARP_MAX_SIDE / area.w, WARP_MAX_SIDE / area.h, most)
	// A texel of margin keeps the content's own antialiased edges off the layer's edge, which the
	// composite fades too.
	x0, y0 := math.floor(area.x * scale) - 1, math.floor(area.y * scale) - 1
	x1, y1 := math.ceil((area.x + area.w) * scale) + 1, math.ceil((area.y + area.h) * scale) + 1
	layer_rect := [4]f32{x0, y0, x1 - x0, y1 - y0}
	texture := gpu_layer_texture(int(clip_frame.depth), i32(layer_rect[2]), i32(layer_rect[3]))
	if texture == 0 do return

	// Flat device px to the layer's px, whose texels start at layer_rect's origin.
	to_layer := Mat3(1)
	to_layer[0, 0], to_layer[1, 1] = scale, scale
	from_layer := Mat3(1)
	from_layer[0, 0], from_layer[1, 1] = 1 / scale, 1 / scale
	layer_transform := mat3_xform(to_layer * camera)

	effect := effect_of(frame, node)
	backdrop: Filtered
	if effect != nil && effect.backdrop_count > 0 {
		if box, ok := warp_rect(landed, xform_rect(transform, node.box)); ok {
			box = rect_intersect(box, cull)
			screen := xform_rect(transform, frame.nodes[0].bounds)
			depth := int(clip_frame.depth)
			backdrop = backdrop_capture(effect, box, transform.scale, depth, screen)
		}
	}

	state.batch.space = DEVICE_SPACE
	// The warp reads the layer anywhere.
	state.batch.reach = WARP_MAX_SIDE
	batch_layer(&state.batch, clip_frame.depth + 1, layer_rect)
	state.batch.reach = 0

	// The backdrop is in device px: each layer px finds its own through the warp.
	if backdrop.texture != 0 {
		shift := Mat3(1)
		shift[0, 2], shift[1, 2] = -backdrop.rect[0], -backdrop.rect[1]
		to_texels := shift * landed * from_layer
		flags := u32(EFFECT_WARP)
		if backdrop.has_matrix do flags |= EFFECT_MATRIX
		size := [2]f32{backdrop.rect[2], backdrop.rect[3]}

		instance := layer_instance(backdrop.texture, layer_rect, {}, 0, 0)
		instance_record(&instance, effect_record(flags, 0, 0, 0, backdrop.colors, to_texels, size))
		// The ancestors clip the layer as it lands, not here.
		unclipped := Clip_Frame {
			clip       = NO_CLIP,
			outer      = NO_CLIP,
			clip_xform = MAT2_IDENTITY,
		}
		backdrop_clip(&instance, node, node_space_of(layer_transform, node), unclipped)
		batch_push(&state.batch, instance)
		state.batch.space = DEVICE_SPACE
	}

	saved := slice.clone(state.clip_stack[:], context.temp_allocator)
	layer_view := Rect{x0, y0, layer_rect[2], layer_rect[3]}
	draw_frame(
		frame,
		layer_transform,
		layer_view,
		node_idx,
		int(node.end),
		depth = clip_frame.depth + 1,
		flat = true,
	)
	clear(&state.clip_stack)
	append(&state.clip_stack, ..saved)
	batch_layer(&state.batch, -1)

	quad, in_front := warp_rect(landed, area)
	if !in_front do return
	quad = rect_intersect(quad, cull)
	qx0, qy0 := math.floor(quad.x), math.floor(quad.y)
	rect := [4]f32{qx0, qy0, math.ceil(quad.x + quad.w) - qx0, math.ceil(quad.y + quad.h) - qy0}
	if rect[2] <= 0 || rect[3] <= 0 do return

	shift := Mat3(1)
	shift[0, 2], shift[1, 2] = -x0, -y0
	to_texels := shift * to_layer * back

	instance := layer_instance(texture, rect, {}, 0, 0)
	instance.params.w = opacity
	size := [2]f32{layer_rect[2], layer_rect[3]}
	instance_record(
		&instance,
		effect_record(EFFECT_WARP, 0, 0, 0, MATRIX_IDENTITY, to_texels, size),
	)
	instance.clip = clip_frame.clip
	instance.clip_radii = clip_frame.radii
	instance.clip_radii_y = clip_frame.radii_y
	state.batch.space = {MAT2_IDENTITY, clip_frame.clip_xform, clip_frame.outer, {}}

	if effect != nil && effect.blend != 0 {
		depth := int(clip_frame.depth) + 1
		copy := gpu_layer_texture(depth, i32(rect[2]), i32(rect[3]))
		if copy != 0 {
			dui.batch_backdrop(&state.batch, depth, rect)
			if state.batch.current.used >= LAYER_SLOTS - 1 do batch_close(&state.batch)
			instance.meta[2] = batch_slot(&state.batch, texture)
			instance.extra[0] = u16(batch_slot(&state.batch, copy))
			instance.meta[1] = effect.blend
		}
	}

	batch_push(&state.batch, instance)
	state.batch.space = DEVICE_SPACE
}

// How many device px a flat device px of area covers where m magnifies it most, from its corners,
// since 1 / w is largest at one.
warp_scale :: proc(m: Mat3, area: Rect) -> f32 {
	scale: f32 = WARP_MIN_SCALE
	for corner in rect_corners(area) {
		w := warp_w(m, corner)
		if w < NEAR_W do return WARP_MAX_SCALE

		q := warp_point(m, corner)
		along_x := [2]f32{m[0, 0] - q.x * m[2, 0], m[1, 0] - q.y * m[2, 0]} / w
		along_y := [2]f32{m[0, 1] - q.x * m[2, 1], m[1, 1] - q.y * m[2, 1]} / w
		scale = max(scale, linalg.length(along_x), linalg.length(along_y))
	}

	return min(scale, WARP_MAX_SCALE)
}
