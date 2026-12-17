package renderer

import "core:math"

MIN_ZOOM :: 0.02
MAX_ZOOM :: 64.0

// Screen (CSS px) = (world - {x, y}) * zoom. Kept in f64: world coordinates of far-away frames
// times a 64x zoom would lose sub-pixel precision in f32.
Camera :: struct {
	x, y, zoom: f64,
}

Camera_Snap :: struct {
	on:             bool,
	exact, snapped: Camera,
}

// For one app frame: the camera on whole device pixels, so a pan moves everything by the same
// whole pixels and the scene layer can move its last pixels (layer.odin). Before frame_begin.
camera_snap :: proc() {
	scale := state.camera.zoom * f64(state.pixel_ratio)
	if scale <= 0 || !finite(state.camera.x, state.camera.y) do return

	state.snap = {
		on    = true,
		exact = state.camera,
	}
	state.camera.x = math.round(state.camera.x * scale) / scale
	state.camera.y = math.round(state.camera.y * scale) / scale
	state.snap.snapped = state.camera
}

// After the frame and before the app runs again: the camera as the app set it, unless something
// moved it meanwhile.
camera_unsnap :: proc() {
	if !state.snap.on do return

	if state.camera == state.snap.snapped do state.camera = state.snap.exact
	state.snap.on = false
}

camera_set_view :: proc(x, y, zoom: f64) {
	clamped_zoom := math.clamp(zoom, MIN_ZOOM, MAX_ZOOM)
	state.camera = {x, y, clamped_zoom}
	camera_changed()
}

camera_pan_by :: proc(dx, dy: f64) {
	state.camera.x -= dx / state.camera.zoom
	state.camera.y -= dy / state.camera.zoom
	camera_changed()
}

camera_zoom :: proc(factor, screen_x, screen_y: f64) {
	world_x := state.camera.x + screen_x / state.camera.zoom
	world_y := state.camera.y + screen_y / state.camera.zoom

	zoom := math.clamp(state.camera.zoom * factor, MIN_ZOOM, MAX_ZOOM)
	state.camera = {world_x - screen_x / zoom, world_y - screen_y / zoom, zoom}
	camera_changed()
}

// A move made after camera_snap stays as set: camera_unsnap would otherwise put back the old camera
// when the move lands on the snapped one, as a glide's first step does.
@(private = "file")
camera_changed :: proc() {
	state.snap.on = false
	state.dirty = true
}

camera_fit_all :: proc(margin: f64) {
	layout_dirty_frames()
	if len(state.frames) == 0 do return

	x0 := math.F64_MAX
	y0 := math.F64_MAX
	x1 := -math.F64_MAX
	y1 := -math.F64_MAX

	for &frame in state.frames {
		root_box := frame.nodes[0].box
		// Leave room for the name label above each frame.
		left := frame.x + f64(root_box.x)
		top := frame.y + f64(root_box.y) - 24
		right := frame.x + f64(root_box.x + root_box.w)
		bottom := frame.y + f64(root_box.y + root_box.h)
		if !finite(left, top, right, bottom) {
			continue
		}

		x0 = min(x0, left)
		y0 = min(y0, top)
		x1 = max(x1, right)
		y1 = max(y1, bottom)
	}

	camera_fit_box(x0, y0, x1, y1, margin)
}

camera_fit_box :: proc(x0, y0, x1, y1, margin: f64) {
	if !finite(x0, y0, x1, y1) {
		return
	}

	view_w := max(f64(state.css_w) - 2 * margin, 1)
	view_h := max(f64(state.css_h) - 2 * margin, 1)
	fit_zoom := min(view_w / (x1 - x0), view_h / (y1 - y0))
	zoom := math.clamp(fit_zoom, MIN_ZOOM, MAX_ZOOM)

	center_x := (x0 + x1) * 0.5
	center_y := (y0 + y1) * 0.5
	camera := Camera {
		center_x - f64(state.css_w) * 0.5 / zoom,
		center_y - f64(state.css_h) * 0.5 / zoom,
		zoom,
	}
	if !finite(camera.x, camera.y) {
		return
	}

	state.camera = camera
	state.dirty = true
}

finite :: proc(values: ..f64) -> bool {
	for value in values {
		if math.is_nan(value) || math.is_inf(value) {
			return false
		}
	}
	return true
}

// out = (offset_x, offset_y) + [scale xy; yx scale_y] in: for one frame, frame units to device px. Only node
// transforms scale the axes apart (scaleX) or mix them (rotate, skew); sizes that are not along an
// axis (radii, strokes, font size) take scale on a plain transform (xform_plain).
Xform :: struct {
	offset_x, offset_y, scale, scale_y: f32,
	xy, yx:                             f32,
}

XFORM_IDENTITY :: Xform{0, 0, 1, 1, 0, 0}

frame_xform :: proc(frame: ^Frame, cam := state.camera) -> Xform {
	scale := cam.zoom * f64(state.pixel_ratio)
	xform := Xform {
		offset_x = f32((frame.x - cam.x) * scale),
		offset_y = f32((frame.y - cam.y) * scale),
		scale    = f32(scale),
		scale_y  = f32(scale),
	}
	return xform
}

xform_translate :: #force_inline proc(x, y: f32) -> Xform {
	return {offset_x = x, offset_y = y, scale = 1, scale_y = 1}
}

// Axis-aligned without mirroring: rects stay rects.
xform_plain :: #force_inline proc(t: Xform) -> bool {
	return t.xy == 0 && t.yx == 0 && t.scale > 0 && t.scale_y > 0
}

xform_point :: #force_inline proc(t: Xform, x, y: f32) -> [2]f32 {
	return {t.offset_x + x * t.scale + y * t.xy, t.offset_y + x * t.yx + y * t.scale_y}
}

// The bounding box of r mapped by t.
xform_rect :: proc(t: Xform, r: Rect) -> Rect {
	if xform_plain(t) {
		return {
			t.offset_x + r.x * t.scale,
			t.offset_y + r.y * t.scale_y,
			r.w * t.scale,
			r.h * t.scale_y,
		}
	}

	top_left := xform_point(t, r.x, r.y)
	lo := top_left
	hi := top_left

	other_corners := [3][2]f32{{r.x + r.w, r.y}, {r.x, r.y + r.h}, {r.x + r.w, r.y + r.h}}
	for corner in other_corners {
		mapped := xform_point(t, corner.x, corner.y)
		lo = {min(lo.x, mapped.x), min(lo.y, mapped.y)}
		hi = {max(hi.x, mapped.x), max(hi.y, mapped.y)}
	}

	return {lo.x, lo.y, hi.x - lo.x, hi.y - lo.y}
}

// b, then a.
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

// The linear part of a transform, column-major, as instances carry it (Instance.xf).
Mat2 :: [4]f32

MAT2_IDENTITY :: Mat2{1, 0, 0, 1}

// Splits a transform that is not plain into a draw space: m, a rotation (or skew) instances apply
// on the GPU, and local, a plain transform with one scale into that space. Drawing then works as
// on a plain transform, with radii, strokes and text at their usual size.
// With stretch, axes scaled apart go to the GPU too, so that text, which takes one scale, stretches
// with them.
xform_split :: proc(t: Xform, stretch := false) -> (local: Xform, m: Mat2) {
	uniform := abs(t.scale - t.scale_y) < 1e-6 * abs(t.scale)
	if xform_plain(t) && (uniform || !stretch) do return t, MAT2_IDENTITY

	scale := math.sqrt(abs(t.scale * t.scale_y - t.xy * t.yx))
	if scale < 1e-6 do return {}, MAT2_IDENTITY

	m = {t.scale / scale, t.yx / scale, t.xy / scale, t.scale_y / scale}
	inv, _ := xform_inverse(mat2_xform(m))
	offset := xform_point(inv, t.offset_x, t.offset_y)

	local = {
		offset_x = offset.x,
		offset_y = offset.y,
		scale    = scale,
		scale_y  = scale,
	}
	return local, m
}

mat2_xform :: #force_inline proc(m: Mat2) -> Xform {
	return {scale = m[0], yx = m[1], xy = m[2], scale_y = m[3]}
}

xform_mat2 :: #force_inline proc(t: Xform) -> Mat2 {
	return {t.scale, t.yx, t.xy, t.scale_y}
}

// Where a node's box paints, in frame units: its bounding box when rotated or tilted.
paint_box :: proc(frame: ^Frame, node: ^Node) -> Rect {
	if node.projection_index == 0 do return xform_rect(node.xform, node.box)

	corners := rect_corners(node.box)
	for &corner in corners {
		corner = xform_point(node.xform, corner.x, corner.y)
	}
	box, _ := warp_bounds(frame.warps[node.projection_index - 1].projection, corners[:])
	return box
}

// Whether the frame point (px, py) is on the node's box where it paints.
node_contains :: proc(frame: ^Frame, node: ^Node, px, py: f32) -> bool {
	point := unproject(frame, node.projection_index, px, py) or_return
	if xform_plain(node.xform) {
		return rect_contains(xform_rect(node.xform, node.box), point)
	}

	inv := xform_inverse(node.xform) or_return
	return rect_contains(node.box, xform_point(inv, point.x, point.y))
}

// Whether the frame point (px, py) is in the node's bounds, which are in its parent's space.
bounds_contain :: proc(frame: ^Frame, node: ^Node, px, py: f32) -> bool {
	space := node.projection_index
	if warp := warp_of(frame, node); warp != nil {
		if warp.hidden do return false
		space = warp.above
	}

	point := unproject(frame, space, px, py) or_return
	return rect_contains(node.bounds, point)
}

node_world_rect :: proc(id: string) -> (r: [4]f64, ok: bool) {
	ref := node_ref(id) or_return
	layout_dirty_frames()

	frame := &state.frames[ref.frame]
	box := paint_box(frame, &frame.nodes[ref.node])
	return {frame.x + f64(box.x), frame.y + f64(box.y), f64(box.w), f64(box.h)}, true
}
