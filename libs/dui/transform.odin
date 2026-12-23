package dui

import "core:math"

// A box's visual transform, like CSS's: drawing and pointer input follow it, layout doesn't. It
// applies about `origin` in this order: perspective, rotate_x, rotate_y, rotate, translate_z, skew,
// scale. Children inherit it, each flattened into its parent's plane like CSS's default
// transform-style. Zero fields change nothing; a zero scale axis is 1.
Transform :: struct {
	scale:           Vec2,
	// Radians, clockwise.
	rotate:          f32,
	// Radians: x leans the vertical edges, y the horizontal ones.
	skew:            Vec2,
	// Radians about the horizontal axis: positive tips the top edge away.
	rotate_x:        f32,
	// Radians about the vertical axis: positive turns the right edge away.
	rotate_y:        f32,
	// Px toward the viewer; in perspective the box grows as it comes closer.
	translate_z:     f32,
	// How far the viewer is, in px: smaller is stronger. 0 is none, so 3D turns look flat.
	perspective:     f32,
	// From the box's centre as a fraction of its size: {-0.5, -0.5} is the top-left corner.
	origin:          Vec2,
	// Hides the box and what is inside it while its back faces the viewer, as for a card's sides:
	// it isn't drawn, takes no input or focus, and screen readers skip it.
	backface_hidden: bool,
	// A matrix of your own about origin, in px; when set it replaces scale through perspective.
	mat:             Mat3,
}

// A 2D projective transform by rows: (x, y) goes to (m0 x + m1 y + m2, m3 x + m4 y + m5) / w, with
// w = m6 x + m7 y + m8.
Mat3 :: [9]f32

MAT3_IDENTITY :: Mat3{1, 0, 0, 0, 1, 0, 0, 0, 1}

@(private)
Mat4 :: [16]f32

@(private)
MAT4_IDENTITY :: Mat4{1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1}

// Whether t changes anything.
transform_set :: proc(t: Transform) -> bool {
	plain := t
	plain.origin = {}
	plain.backface_hidden = false
	if plain.scale == {1, 1} do plain.scale = {}
	return plain != {}
}

// The matrix t makes for a box at rect, in the coordinates rect is in, and whether its back faces
// the viewer (CSS's test: the inverse's z scale is negative).
transform_matrix :: proc(t: Transform, rect: Rect) -> (m: Mat3, back: bool) {
	o := Vec2{rect.x + rect.w * (0.5 + t.origin.x), rect.y + rect.h * (0.5 + t.origin.y)}

	local := MAT4_IDENTITY
	if t.mat != {} {
		local = {
			t.mat[0],
			t.mat[1],
			0,
			t.mat[2],
			t.mat[3],
			t.mat[4],
			0,
			t.mat[5],
			0,
			0,
			1,
			0,
			t.mat[6],
			t.mat[7],
			0,
			t.mat[8],
		}
	} else {
		if t.perspective > 0 {
			p := MAT4_IDENTITY
			p[14] = -1 / t.perspective
			local = mat4_mul(local, p)
		}
		if t.rotate_x != 0 {
			c, s := math.cos(t.rotate_x), math.sin(t.rotate_x)
			local = mat4_mul(local, {1, 0, 0, 0, 0, c, -s, 0, 0, s, c, 0, 0, 0, 0, 1})
		}
		if t.rotate_y != 0 {
			c, s := math.cos(t.rotate_y), math.sin(t.rotate_y)
			local = mat4_mul(local, {c, 0, s, 0, 0, 1, 0, 0, -s, 0, c, 0, 0, 0, 0, 1})
		}
		if t.rotate != 0 {
			c, s := math.cos(t.rotate), math.sin(t.rotate)
			local = mat4_mul(local, {c, -s, 0, 0, s, c, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1})
		}
		if t.translate_z != 0 {
			z := MAT4_IDENTITY
			z[11] = t.translate_z
			local = mat4_mul(local, z)
		}
		if t.skew != {} {
			k := MAT4_IDENTITY
			k[1] = math.tan(t.skew.x)
			k[4] = math.tan(t.skew.y)
			local = mat4_mul(local, k)
		}
		sx := t.scale.x if t.scale.x != 0 else 1
		sy := t.scale.y if t.scale.y != 0 else 1
		if sx != 1 || sy != 1 {
			s := MAT4_IDENTITY
			s[0], s[5] = sx, sy
			local = mat4_mul(local, s)
		}
	}

	to := MAT4_IDENTITY
	to[3], to[7] = o.x, o.y
	from := MAT4_IDENTITY
	from[3], from[7] = -o.x, -o.y
	full := mat4_mul(mat4_mul(to, local), from)

	// Acting on the plane z = 0, seen from the front: rows and columns x, y and w.
	m = {full[0], full[1], full[3], full[4], full[5], full[7], full[12], full[13], full[15]}
	if t.mat == {} && t.perspective <= 0 {
		invariant(mat3_affine(m), "dui: transform without perspective is not affine")
	}
	// The inverse's z scale is det(m) / det(full).
	back = t.backface_hidden && mat3_det(m) * mat4_det(full) < 0
	return m, back
}

// Whether t hides its box by turning its back to the viewer, which no rect changes.
@(private)
turned_away :: proc(t: Transform) -> bool {
	// The web host draws no transforms yet, so there the box shows.
	if ODIN_OS == .JS || !t.backface_hidden do return false

	_, back := transform_matrix(t, {})
	return back
}

mat3_mul :: proc(a, b: Mat3) -> Mat3 {
	out: Mat3
	for row in 0 ..< 3 {
		for col in 0 ..< 3 {
			out[row * 3 + col] =
				a[row * 3] * b[col] + a[row * 3 + 1] * b[3 + col] + a[row * 3 + 2] * b[6 + col]
		}
	}
	return out
}

mat3_det :: proc(m: Mat3) -> f32 {
	return(
		m[0] * (m[4] * m[8] - m[5] * m[7]) -
		m[1] * (m[3] * m[8] - m[5] * m[6]) +
		m[2] * (m[3] * m[7] - m[4] * m[6]) \
	)
}

mat3_inverse :: proc(m: Mat3) -> (Mat3, bool) {
	det := mat3_det(m)
	if abs(det) < 1e-12 || math.is_nan(det) || math.is_inf(det) do return MAT3_IDENTITY, false

	inv := 1 / det
	return {
			(m[4] * m[8] - m[5] * m[7]) * inv,
			(m[2] * m[7] - m[1] * m[8]) * inv,
			(m[1] * m[5] - m[2] * m[4]) * inv,
			(m[5] * m[6] - m[3] * m[8]) * inv,
			(m[0] * m[8] - m[2] * m[6]) * inv,
			(m[2] * m[3] - m[0] * m[5]) * inv,
			(m[3] * m[7] - m[4] * m[6]) * inv,
			(m[1] * m[6] - m[0] * m[7]) * inv,
			(m[0] * m[4] - m[1] * m[3]) * inv,
		},
		true
}

// Where m takes p; false when p lands at or behind the viewer.
mat3_point :: proc(m: Mat3, p: Vec2) -> (Vec2, bool) {
	w := m[6] * p.x + m[7] * p.y + m[8]
	if w <= 1e-6 do return {}, false

	return {(m[0] * p.x + m[1] * p.y + m[2]) / w, (m[3] * p.x + m[4] * p.y + m[5]) / w}, true
}

// Whether m keeps parallel lines parallel: no perspective.
mat3_affine :: proc(m: Mat3) -> bool {
	return abs(m[6]) < 1e-9 && abs(m[7]) < 1e-9 && abs(m[8] - 1) < 1e-6
}

mat3_translate :: proc(x, y: f32) -> Mat3 {
	return {1, 0, x, 0, 1, y, 0, 0, 1}
}

mat3_scale :: proc(x, y: f32) -> Mat3 {
	return {x, 0, 0, 0, y, 0, 0, 0, 1}
}

// The upright bounds of r through m; false when part of it lands at or behind the viewer.
mat3_bounds :: proc(m: Mat3, r: Rect) -> (bounds: Rect, ok: bool) {
	corners := [4]Vec2{{r.x, r.y}, {r.x + r.w, r.y}, {r.x, r.y + r.h}, {r.x + r.w, r.y + r.h}}
	lo := Vec2{max(f32), max(f32)}
	hi := Vec2{min(f32), min(f32)}
	for corner in corners {
		p := mat3_point(m, corner) or_return
		lo = {min(lo.x, p.x), min(lo.y, p.y)}
		hi = {max(hi.x, p.x), max(hi.y, p.y)}
	}
	return {lo.x, lo.y, hi.x - lo.x, hi.y - lo.y}, true
}

@(private)
mat4_mul :: proc(a, b: Mat4) -> Mat4 {
	out: Mat4
	for row in 0 ..< 4 {
		for col in 0 ..< 4 {
			sum: f32
			for k in 0 ..< 4 {
				sum += a[row * 4 + k] * b[k * 4 + col]
			}
			out[row * 4 + col] = sum
		}
	}
	return out
}

@(private)
mat4_det :: proc(m: Mat4) -> f32 {
	det: f32
	for col in 0 ..< 4 {
		minor: Mat3
		at := 0
		for row in 1 ..< 4 {
			for c in 0 ..< 4 {
				if c == col do continue
				minor[at] = m[row * 4 + c]
				at += 1
			}
		}
		sign: f32 = 1 if col % 2 == 0 else -1
		det += sign * m[col] * mat3_det(minor)
	}
	return det
}
