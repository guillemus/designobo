package renderer

import "core:math"

MIN_ZOOM :: 0.02
MAX_ZOOM :: 64.0

// Screen (CSS px) = (world - {x, y}) * zoom. Kept in f64: world coordinates of far-away frames
// times a 64x zoom would lose sub-pixel precision in f32.
Camera :: struct {
	x, y, zoom: f64,
}

camera_set_view :: proc(x, y, zoom: f64) {
	st.cam = {x, y, math.clamp(zoom, MIN_ZOOM, MAX_ZOOM)}
	st.dirty = true
}

camera_pan_by :: proc(dx, dy: f64) {
	st.cam.x -= dx / st.cam.zoom
	st.cam.y -= dy / st.cam.zoom
	st.dirty = true
}

camera_zoom :: proc(factor, sx, sy: f64) {
	wx := st.cam.x + sx / st.cam.zoom
	wy := st.cam.y + sy / st.cam.zoom
	zoom := math.clamp(st.cam.zoom * factor, MIN_ZOOM, MAX_ZOOM)
	st.cam = {wx - sx / zoom, wy - sy / zoom, zoom}
	st.dirty = true
}

camera_fit_all :: proc(margin: f64) {
	layout_dirty_frames()
	if len(st.frames) == 0 {
		return
	}
	x0, y0 := math.F64_MAX, math.F64_MAX
	x1, y1 := -math.F64_MAX, -math.F64_MAX
	for &fr in st.frames {
		b := fr.nodes[0].box
		// Leave room for the name label above each frame.
		x0 = min(x0, fr.x + f64(b.x))
		y0 = min(y0, fr.y + f64(b.y) - 24)
		x1 = max(x1, fr.x + f64(b.x + b.w))
		y1 = max(y1, fr.y + f64(b.y + b.h))
	}
	vw := max(f64(st.css_w) - 2 * margin, 1)
	vh := max(f64(st.css_h) - 2 * margin, 1)
	zoom := math.clamp(min(vw / (x1 - x0), vh / (y1 - y0)), MIN_ZOOM, MAX_ZOOM)
	cx, cy := (x0 + x1) * 0.5, (y0 + y1) * 0.5
	st.cam = {cx - f64(st.css_w) * 0.5 / zoom, cy - f64(st.css_h) * 0.5 / zoom, zoom}
	st.dirty = true
}

// out = (ox, oy) + [scale xy; yx scale_y] in: for one frame, frame units to device px. Only node
// transforms scale the axes apart (scaleX) or mix them (rotate, skew); sizes that are not along an
// axis (radii, strokes, font size) take scale on a plain transform (xform_plain).
Xform :: struct {
	ox, oy, scale, scale_y: f32,
	xy, yx:                 f32,
}

XFORM_IDENTITY :: Xform{0, 0, 1, 1, 0, 0}

frame_xform :: proc(fr: ^Frame) -> Xform {
	s := st.cam.zoom * f64(st.dpr)
	return {ox = f32((fr.x - st.cam.x) * s), oy = f32((fr.y - st.cam.y) * s), scale = f32(s), scale_y = f32(s)}
}

xform_translate :: #force_inline proc(x, y: f32) -> Xform {
	return {ox = x, oy = y, scale = 1, scale_y = 1}
}

// Axis-aligned without mirroring: rects stay rects.
xform_plain :: #force_inline proc(t: Xform) -> bool {
	return t.xy == 0 && t.yx == 0 && t.scale > 0 && t.scale_y > 0
}

xform_point :: #force_inline proc(t: Xform, x, y: f32) -> [2]f32 {
	return {t.ox + x * t.scale + y * t.xy, t.oy + x * t.yx + y * t.scale_y}
}

// The bounding box of r mapped by t.
xform_rect :: proc(t: Xform, r: Rect) -> Rect {
	if xform_plain(t) {
		return {t.ox + r.x * t.scale, t.oy + r.y * t.scale_y, r.w * t.scale, r.h * t.scale_y}
	}
	p := xform_point(t, r.x, r.y)
	lo, hi := p, p
	for c in ([3][2]f32{{r.x + r.w, r.y}, {r.x, r.y + r.h}, {r.x + r.w, r.y + r.h}}) {
		q := xform_point(t, c.x, c.y)
		lo, hi = {min(lo.x, q.x), min(lo.y, q.y)}, {max(hi.x, q.x), max(hi.y, q.y)}
	}
	return {lo.x, lo.y, hi.x - lo.x, hi.y - lo.y}
}

// b, then a.
xform_mul :: #force_inline proc(a, b: Xform) -> Xform {
	return {
		ox = a.ox + b.ox * a.scale + b.oy * a.xy,
		oy = a.oy + b.ox * a.yx + b.oy * a.scale_y,
		scale = a.scale * b.scale + a.xy * b.yx,
		xy = a.scale * b.xy + a.xy * b.scale_y,
		yx = a.yx * b.scale + a.scale_y * b.yx,
		scale_y = a.yx * b.xy + a.scale_y * b.scale_y,
	}
}

xform_inverse :: proc(t: Xform) -> (inv: Xform, ok: bool) {
	det := t.scale * t.scale_y - t.xy * t.yx
	if abs(det) < 1e-12 {
		return {}, false
	}
	inv = {
		scale   = t.scale_y / det,
		xy      = -t.xy / det,
		yx      = -t.yx / det,
		scale_y = t.scale / det,
	}
	inv.ox = -(inv.scale * t.ox + inv.xy * t.oy)
	inv.oy = -(inv.yx * t.ox + inv.scale_y * t.oy)
	return inv, true
}

// The linear part of a transform, column-major, as instances carry it (Instance.xf).
Mat2 :: [4]f32

MAT2_IDENTITY :: Mat2{1, 0, 0, 1}

// Splits a transform that is not plain into a draw space: m, a rotation (or skew) instances apply
// on the GPU, and local, a plain transform with one scale into that space. Drawing then works as
// on a plain transform, with radii, strokes and text at their usual size.
xform_split :: proc(t: Xform) -> (local: Xform, m: Mat2) {
	if xform_plain(t) {
		return t, MAT2_IDENTITY
	}
	s := math.sqrt(abs(t.scale * t.scale_y - t.xy * t.yx))
	if s < 1e-6 {
		return {}, MAT2_IDENTITY
	}
	m = {t.scale / s, t.yx / s, t.xy / s, t.scale_y / s}
	inv, _ := xform_inverse(mat2_xform(m))
	o := xform_point(inv, t.ox, t.oy)
	return {ox = o.x, oy = o.y, scale = s, scale_y = s}, m
}

mat2_xform :: #force_inline proc(m: Mat2) -> Xform {
	return {scale = m[0], yx = m[1], xy = m[2], scale_y = m[3]}
}

xform_mat2 :: #force_inline proc(t: Xform) -> Mat2 {
	return {t.scale, t.yx, t.xy, t.scale_y}
}

// Where a node's box paints, in frame units: its bounding box when rotated.
paint_box :: #force_inline proc(n: ^Node) -> Rect {
	return xform_rect(n.xf, n.box)
}

// Whether the frame point (px, py) is on the node's box where it paints.
node_contains :: proc(n: ^Node, px, py: f32) -> bool {
	if xform_plain(n.xf) {
		return rect_contains(paint_box(n), px, py)
	}
	inv := xform_inverse(n.xf) or_return
	p := xform_point(inv, px, py)
	return rect_contains(n.box, p.x, p.y)
}

node_world_rect :: proc(id: string) -> (r: [4]f64, ok: bool) {
	ref := st.node_ids[id] or_return
	layout_dirty_frames()
	fr := &st.frames[ref.frame]
	b := paint_box(&fr.nodes[ref.node])
	return {fr.x + f64(b.x), fr.y + f64(b.y), f64(b.w), f64(b.h)}, true
}

// Screenshot focus: the node's top-left lands exactly on (padding, padding) CSS px.
camera_focus :: proc(id: string, padding, zoom: f64) -> bool {
	r := node_world_rect(id) or_return
	z := math.clamp(zoom, MIN_ZOOM, MAX_ZOOM)
	st.cam = {r[0] - padding / z, r[1] - padding / z, z}
	st.dirty = true
	return true
}
