struct View {
	size: vec4f,
	cam: vec4f,
}
@group(0) @binding(0) var<uniform> viewport: View;
@group(0) @binding(1) var smp: sampler;
@group(0) @binding(2) var ramp: texture_2d<f32>;
@group(0) @binding(3) var t0: texture_2d<f32>;
@group(0) @binding(4) var t1: texture_2d<f32>;
@group(0) @binding(5) var t2: texture_2d<f32>;
@group(0) @binding(6) var t3: texture_2d<f32>;
@group(0) @binding(7) var t4: texture_2d<f32>;
@group(0) @binding(8) var t5: texture_2d<f32>;
@group(0) @binding(9) var t6: texture_2d<f32>;
@group(0) @binding(10) var t7: texture_2d<f32>;
@group(0) @binding(11) var t8: texture_2d<f32>;
@group(0) @binding(12) var t9: texture_2d<f32>;
@group(0) @binding(13) var t10: texture_2d<f32>;
@group(0) @binding(14) var t11: texture_2d<f32>;
@group(0) @binding(15) var t12: texture_2d<f32>;
@group(0) @binding(16) var t13: texture_2d<f32>;
@group(0) @binding(17) var t14: texture_2d<f32>;
// Glyph curves and bands (curves.odin).
@group(0) @binding(18) var<storage, read> curves: array<vec4f>;
@group(0) @binding(19) var<storage, read> bands: array<u32>;
fn curve(i: u32) -> vec4f { return curves[i]; }
fn band(i: u32) -> u32 { return bands[i]; }

const RAMP_ROWS = 1024.0;

struct Instance {
	@location(0) rect: vec4f,
	@location(1) radii: vec4f,
	@location(2) clip: vec4f,
	@location(3) clip_radii: vec4f,
	@location(4) uv: vec4f,
	@location(5) color0: vec4f,
	@location(6) color1: vec4f,
	@location(7) params: vec4f,
	@location(8) kinds: vec4u,
	@location(9) extra: vec2u,
	@location(10) xf: vec4f,
	@location(11) clip_xf: vec4f,
	@location(12) outer: vec4f,
	@location(13) radii_y: vec4f,
	@location(14) clip_radii_y: vec4f,
}

// pos.xy is in the instance's rect space and pos.zw in its clip's space: a rotated node draws in
// its own unrotated space, where the rounded rects, glyphs and gradients below stay axis-aligned.
struct Varyings {
	@builtin(position) position: vec4f,
	@location(0) pos: vec4f,
	@location(1) @interpolate(flat) rect: vec4f,
	@location(2) @interpolate(flat) radii: vec4f,
	@location(3) @interpolate(flat) clip: vec4f,
	@location(4) @interpolate(flat) clip_radii: vec4f,
	@location(5) @interpolate(flat) uv: vec4f,
	@location(6) @interpolate(flat) color0: vec4f,
	@location(7) @interpolate(flat) color1: vec4f,
	@location(8) @interpolate(flat) params: vec4f,
	@location(9) @interpolate(flat) kinds: vec4u,
	@location(10) @interpolate(flat) extra: vec2u,
	@location(11) device: vec2f,
	@location(12) @interpolate(flat) outer: vec4f,
	@location(13) @interpolate(flat) radii_y: vec4f,
	@location(14) @interpolate(flat) clip_radii_y: vec4f,
}

@vertex
fn vs(@builtin(vertex_index) vertex: u32, i: Instance) -> Varyings {
	let corner = vec2f(f32(vertex & 1u), f32(vertex >> 1u));
	let pad = i.params.x;
	var lo = i.rect.xy - pad;
	var hi = i.rect.xy + i.rect.zw + pad;
	let identity = vec4f(1.0, 0.0, 0.0, 1.0);
	if (all(i.xf == identity) && all(i.clip_xf == identity)) {
		// Clamping the quad to the clip rect keeps clipped children from costing fill rate.
		lo = max(lo, i.clip.xy);
		hi = max(min(hi, i.clip.xy + i.clip.zw), lo);
	}
	let pos = mix(lo, hi, corner);
	let device = mat2x2f(i.xf.xy, i.xf.zw) * pos;
	var screen = device;
	if (any(viewport.cam.xyz != vec3f(1.0, 0.0, 0.0))) {
		screen = device * viewport.cam.x + viewport.cam.yz;
	}
	let ndc = screen / viewport.size.xy * 2.0 - 1.0;
	let clip_pos = mat2x2f(i.clip_xf.xy, i.clip_xf.zw) * device;
	return Varyings(vec4f(ndc.x, -ndc.y, 0.0, 1.0), vec4f(pos, clip_pos), i.rect, i.radii, i.clip,
		i.clip_radii, i.uv, i.color0, i.color1, i.params, i.kinds, i.extra, device, i.outer, i.radii_y,
		i.clip_radii_y);
}

fn corner_radius(p: vec2f, r: vec4f) -> f32 {
	return select(select(r.z, r.y, p.y < 0.0), select(r.w, r.x, p.y < 0.0), p.x < 0.0);
}

fn sd_round_box(p: vec2f, half_size: vec2f, r: vec4f) -> f32 {
	let rad = min(corner_radius(p, r), min(half_size.x, half_size.y));
	let q = abs(p) - half_size + rad;
	return min(max(q.x, q.y), 0.0) + length(max(q, vec2f(0.0))) - rad;
}

fn sd_ellipse_box(p: vec2f, half_size: vec2f, r: vec4f, ry: vec4f) -> f32 {
	let vy = corner_radius(p, ry);
	if (vy <= 0.0) {
		return sd_round_box(p, half_size, r);
	}
	var rad = vec2f(min(corner_radius(p, r), half_size.x), min(vy, half_size.y));
	if (rad.x <= 0.0 || rad.y <= 0.0) {
		rad = vec2f(0.0);
	}
	let a = abs(p);
	let q = a - half_size + rad;
	if (q.x > 0.0 && q.y > 0.0) {
		let k0 = length(q / rad);
		let k1 = length(q / (rad * rad));
		return k0 * (k0 - 1.0) / k1;
	}
	let e = a - half_size;
	return max(e.x, e.y);
}

fn inner_radii_y(ry: vec4f, shrink: vec4f) -> vec4f {
	return select(vec4f(0.0), max(ry - shrink, vec4f(0.001)), ry > vec4f(0.0));
}

fn coverage(d: f32) -> f32 { return clamp(0.5 - d, 0.0, 1.0); }

fn premul(c: vec4f) -> vec4f { return vec4f(c.rgb * c.a, c.a); }

// Text coverage: outlines are drawn as designed, without the dilation Chrome on macOS adds, like
// Figma. Coverage stays linear for dark text and is lifted for light text, by the text color's
// luminance like Skia's gamma preblend.
fn text_ink(coverage: f32, color: vec4f) -> vec4f {
	let lum = dot(color.rgb, vec3f(0.2126, 0.7152, 0.0722));
	return premul(color) * pow(coverage, 1.0 - 0.45 * lum);
}

// Vector glyphs, after Eric Lengyel's Slug reference shader (MIT): curves are quadratic
// Béziers relative to the pixel; a ray along +x through the pixel's horizontal band and one along
// +y through its vertical band sum winding with analytic 1-pixel coverage at each crossing.
fn root_code(y1: f32, y2: f32, y3: f32) -> u32 {
	let i1 = bitcast<u32>(y1) >> 31u;
	let i2 = bitcast<u32>(y2) >> 30u;
	let i3 = bitcast<u32>(y3) >> 29u;
	var shift = (i2 & 2u) | (i1 & ~2u);
	shift = (i3 & 4u) | (shift & ~4u);
	return (0x2E74u >> shift) & 0x0101u;
}

// Crossings of a curve (relative to the pixel) with the ray along +x: x at both roots and
// |dx/dy| there.
fn solve_horiz(p12: vec4f, p3: vec2f) -> vec4f {
	let a = p12.xy - p12.zw * 2.0 + p3;
	let b = p12.xy - p12.zw;
	let d = sqrt(max(b.y * b.y - a.y * p12.y, 0.0));
	var t1 = (b.y - d) / a.y;
	var t2 = (b.y + d) / a.y;
	if (abs(a.y) < 1.0 / 65536.0) { t1 = p12.y * 0.5 / b.y; t2 = t1; }
	let x = vec2f((a.x * t1 - b.x * 2.0) * t1 + p12.x, (a.x * t2 - b.x * 2.0) * t2 + p12.x);
	let slope = abs(vec2f(a.x * t1 - b.x, a.x * t2 - b.x)) / max(abs(vec2f(a.y * t1, a.y * t2) - b.y), vec2f(1e-9));
	return vec4f(x, slope);
}

fn solve_vert(p12: vec4f, p3: vec2f) -> vec4f {
	let a = p12.xy - p12.zw * 2.0 + p3;
	let b = p12.xy - p12.zw;
	let d = sqrt(max(b.x * b.x - a.x * p12.x, 0.0));
	var t1 = (b.x - d) / a.x;
	var t2 = (b.x + d) / a.x;
	if (abs(a.x) < 1.0 / 65536.0) { t1 = p12.x * 0.5 / b.x; t2 = t1; }
	let y = vec2f((a.y * t1 - b.y * 2.0) * t1 + p12.y, (a.y * t2 - b.y * 2.0) * t2 + p12.y);
	let slope = abs(vec2f(a.y * t1 - b.y, a.y * t2 - b.y)) / max(abs(vec2f(a.x * t1, a.x * t2) - b.x), vec2f(1e-9));
	return vec4f(y, slope);
}

fn ramp_integral(t: f32) -> f32 {
	let c = clamp(t, 0.0, 1.0);
	return c * c * 0.5 + max(t - 1.0, 0.0);
}

// Area coverage of the pixel by a straight edge crossing the ray r px from its centre with slope
// w (px along the ray per px across): the 1-px box ramp averaged over the pixel's height, i.e.
// the bitmap atlas' exact area coverage. Steeper than 1 the other axis is more accurate.
fn edge_coverage(r: f32, w: f32) -> f32 {
	if (w < 1.0 / 256.0) { return saturate(r + 0.5); }
	// Beyond 1.5 px the result is exactly 0 or 1; clamping keeps far crossings free of rounding.
	let lo = clamp(r, -2.0, 2.0) + 0.5 - w * 0.5;
	return (ramp_integral(lo + w) - ramp_integral(lo)) / w;
}

// Adds one crossing to acc = (winding, weight). The weight prefers crossings near the pixel
// centre that cross the ray steeply, where edge_coverage is exact.
fn add_crossing(r: f32, slope: f32, sign: f32, acc: ptr<function, vec2f>) {
	let w = min(slope, 1.0);
	(*acc).x += sign * edge_coverage(r, w);
	(*acc).y = max((*acc).y, saturate(1.0 - abs(r) * 2.0) / max(slope, 1.0));
}

fn cross_h(p12: vec4f, p3: vec2f, ppe: f32, acc: ptr<function, vec2f>) {
	let code = root_code(p12.y, p12.w, p3.y);
	if (code == 0u) { return; }
	let r = solve_horiz(p12, p3);
	if ((code & 1u) != 0u) { add_crossing(r.x * ppe, r.z, 1.0, acc); }
	if (code > 1u) { add_crossing(r.y * ppe, r.w, -1.0, acc); }
}

fn cross_v(p12: vec4f, p3: vec2f, ppe: f32, acc: ptr<function, vec2f>) {
	let code = root_code(p12.x, p12.z, p3.x);
	if (code == 0u) { return; }
	let r = solve_vert(p12, p3);
	if ((code & 1u) != 0u) { add_crossing(r.x * ppe, r.z, -1.0, acc); }
	if (code > 1u) { add_crossing(r.y * ppe, r.w, 1.0, acc); }
}

// p: em position (y up), ppe: device px per em, lo/size: the glyph's em box. One ray per axis
// through the pixel centre, over the curves of the pixel's band.
fn vector_coverage(base: u32, p: vec2f, ppe: vec2f, lo: vec2f, size: vec2f) -> f32 {
	let n = band(base);
	let cell = vec2u(clamp(vec2i((p - lo) / size * f32(n)), vec2i(0), vec2i(i32(n) - 1)));

	var x = vec2f(0.0);
	let h = base + 2u + 2u * cell.y;
	let h_first = band(h);
	let h_end = h_first + band(h + 1u);
	for (var i = h_first; i < h_end; i++) {
		let at = band(i);
		let p12 = curve(at) - vec4f(p, p);
		let p3 = curve(at + 1u).xy - p;
		// Bands are sorted by max x: the rest lies left of the pixel and cannot reach it.
		if (max(max(p12.x, p12.z), p3.x) * ppe.x < -1.5) { break; }
		cross_h(p12, p3, ppe.x, &x);
	}

	var y = vec2f(0.0);
	let vb = base + 2u + 2u * n + 2u * cell.x;
	let v_first = band(vb);
	let v_end = v_first + band(vb + 1u);
	for (var i = v_first; i < v_end; i++) {
		let at = band(i);
		let p12 = curve(at) - vec4f(p, p);
		let p3 = curve(at + 1u).xy - p;
		if (max(max(p12.y, p12.w), p3.y) * ppe.y < -1.5) { break; }
		cross_v(p12, p3, ppe.y, &y);
	}
	// Nonzero winding: overlapping contours saturate instead of cancelling.
	let xcov = min(abs(x.x), 1.0);
	let ycov = min(abs(y.x), 1.0);
	let c = max((xcov * x.y + ycov * y.y) / max(x.y + y.y, 1.0 / 65536.0), min(xcov, ycov));
	return saturate(c);
}

// Color glyphs (colr.odin): the glyph's paint program, run per pixel. Layers are glyph coverage
// times a solid color or gradient, composited in order in premultiplied alpha; PUSH starts an
// empty layer (groups for composite modes and glyph masks) on a small stack.
fn word_f(i: u32) -> f32 { return bitcast<f32>(band(i)); }
fn word_v2(i: u32) -> vec2f { return vec2f(word_f(i), word_f(i + 1u)); }
fn word_v4(i: u32) -> vec4f { return vec4f(word_f(i), word_f(i + 1u), word_f(i + 2u), word_f(i + 3u)); }

fn word_affine(i: u32, p: vec2f) -> vec2f {
	return vec2f(word_f(i) * p.x + word_f(i + 2u) * p.y + word_f(i + 4u),
		word_f(i + 1u) * p.x + word_f(i + 3u) * p.y + word_f(i + 5u));
}

fn word_inside(i: u32, p: vec2f, margin: f32) -> bool {
	let b = word_v4(i);
	return all(p >= b.xy - margin) && all(p <= b.zw + margin);
}

// at: the op word of a LAYER or CLIP; band, bbox, G, lo, size and scale follow it.
fn layer_coverage(at: u32, p: vec2f, ppe: f32) -> f32 {
	let glyph = band(at + 1u);
	if (glyph == 0xffffffffu) { return 1.0; }
	let q = word_affine(at + 6u, p);
	return vector_coverage(glyph, q, ppe * word_v2(at + 16u), word_v2(at + 12u), word_v2(at + 14u));
}

fn stop_color(i: u32) -> vec4f { return premul(unpack4x8unorm(band(i))); }

// Color line at t: stops are (offset, RGBA8) pairs from at, interpolated premultiplied.
fn color_line(at: u32, n: u32, extend: u32, t_in: f32) -> vec4f {
	let lo = word_f(at);
	let hi = word_f(at + 2u * (n - 1u));
	var t = t_in;
	if (extend != 0u && hi > lo) {
		var u = (t - lo) / (hi - lo);
		if (extend == 1u) { u = fract(u); } else { u = 1.0 - abs(u - 2.0 * floor(u * 0.5) - 1.0); }
		t = lo + u * (hi - lo);
	}
	if (t <= lo) { return stop_color(at + 1u); }
	for (var i = 1u; i < n; i++) {
		let o = word_f(at + 2u * i);
		if (t <= o) {
			let p = word_f(at + 2u * i - 2u);
			let f = select((t - p) / (o - p), 1.0, o <= p);
			return mix(stop_color(at + 2u * i - 1u), stop_color(at + 2u * i + 1u), f);
		}
	}
	return stop_color(at + 2u * n - 1u);
}

// Two-point conical gradient: the largest t whose circle (r ≥ 0) passes through q; x < 0 when
// none does (transparent, like Skia).
fn radial_t(q: vec2f, c0: vec2f, r0: f32, c1: vec2f, r1: f32) -> vec2f {
	let cd = c1 - c0;
	let pd = q - c0;
	let dr = r1 - r0;
	let a = dot(cd, cd) - dr * dr;
	let b = dot(pd, cd) + r0 * dr;
	let c = dot(pd, pd) - r0 * r0;
	if (abs(a) < 1e-4 * max(dot(cd, cd) + dr * dr, 1.0)) {
		if (abs(b) < 1e-6) { return vec2f(0.0, -1.0); }
		let t = c / (2.0 * b);
		return vec2f(t, select(-1.0, 1.0, r0 + t * dr >= 0.0));
	}
	let disc = b * b - a * c;
	if (disc < 0.0) { return vec2f(0.0, -1.0); }
	let s = sqrt(disc);
	let t1 = max((b + s) / a, (b - s) / a);
	let t2 = min((b + s) / a, (b - s) / a);
	if (r0 + t1 * dr >= 0.0) { return vec2f(t1, 1.0); }
	if (r0 + t2 * dr >= 0.0) { return vec2f(t2, 1.0); }
	return vec2f(0.0, -1.0);
}

// at: the paint's first word (after the glyph words); fg: the text color.
fn paint_color(at: u32, kind: u32, extend: u32, n: u32, p: vec2f, fg: vec4f) -> vec4f {
	if (kind == 0u) { return stop_color(at); }
	if (kind == 1u) { return premul(vec4f(fg.rgb, fg.a * word_f(at))); }
	let q = word_affine(at, p);
	let g = at + 6u;
	var t = 0.0;
	if (kind == 2u) {
		t = dot(q - word_v2(g), word_v2(g + 2u));
	} else if (kind == 3u) {
		let r = radial_t(q, word_v2(g), word_f(g + 2u), word_v2(g + 3u), word_f(g + 5u));
		if (r.y < 0.0) { return vec4f(0.0); }
		t = r.x;
	} else {
		let d = q - word_v2(g);
		var angle = degrees(atan2(d.y, d.x));
		angle = select(angle, angle + 360.0, angle < 0.0);
		let a0 = word_f(g + 2u);
		let a1 = word_f(g + 3u);
		t = (angle - a0) / select(a1 - a0, 1e-6, a1 == a0);
	}
	return color_line(at + 12u, n, extend, t);
}

fn blend_channel(mode: u32, s: f32, b: f32) -> f32 {
	switch mode {
	case 13u: { return s + b - s * b; }
	case 14u: { return select(1.0 - 2.0 * (1.0 - s) * (1.0 - b), 2.0 * s * b, b <= 0.5); }
	case 15u: { return min(s, b); }
	case 16u: { return max(s, b); }
	case 17u: { return select(select(min(1.0, b / (1.0 - s)), 1.0, s >= 1.0), 0.0, b <= 0.0); }
	case 18u: { return select(select(1.0 - min(1.0, (1.0 - b) / s), 0.0, s <= 0.0), 1.0, b >= 1.0); }
	case 19u: { return select(1.0 - 2.0 * (1.0 - s) * (1.0 - b), 2.0 * s * b, s <= 0.5); }
	case 20u: {
		if (s <= 0.5) { return b - (1.0 - 2.0 * s) * b * (1.0 - b); }
		let d = select(sqrt(b), ((16.0 * b - 12.0) * b + 4.0) * b, b <= 0.25);
		return b + (2.0 * s - 1.0) * (d - b);
	}
	case 21u: { return abs(s - b); }
	case 22u: { return s + b - 2.0 * s * b; }
	case 23u: { return s * b; }
	default: { return s; }
	}
}

// COLR composite modes (Porter-Duff, then the separable blend modes) on premultiplied colors.
fn composite(mode: u32, s: vec4f, b: vec4f) -> vec4f {
	switch mode {
	case 0u: { return vec4f(0.0); }
	case 1u: { return s; }
	case 2u: { return b; }
	case 3u: { return s + b * (1.0 - s.a); }
	case 4u: { return b + s * (1.0 - b.a); }
	case 5u: { return s * b.a; }
	case 6u: { return b * s.a; }
	case 7u: { return s * (1.0 - b.a); }
	case 8u: { return b * (1.0 - s.a); }
	case 9u: { return s * b.a + b * (1.0 - s.a); }
	case 10u: { return b * s.a + s * (1.0 - b.a); }
	case 11u: { return s * (1.0 - b.a) + b * (1.0 - s.a); }
	case 12u: { return min(s + b, vec4f(1.0)); }
	default: {
		let cs = s.rgb / max(s.a, 1e-6);
		let cb = b.rgb / max(b.a, 1e-6);
		let mixed = vec3f(blend_channel(mode, cs.r, cb.r), blend_channel(mode, cs.g, cb.g), blend_channel(mode, cs.b, cb.b));
		let rgb = s.rgb * (1.0 - b.a) + b.rgb * (1.0 - s.a) + s.a * b.a * mixed;
		return vec4f(rgb, s.a + b.a - s.a * b.a);
	}
	}
}

// One LAYER op over acc. Layers reach one pixel past their bounds through antialiasing.
fn run_layer(at: u32, w: u32, p: vec2f, ppe: f32, fg: vec4f, acc: vec4f) -> vec4f {
	if (!word_inside(at + 2u, p, 1.0 / ppe)) { return acc; }
	let cov = layer_coverage(at, p, ppe);
	if (cov <= 0.0) { return acc; }
	let c = paint_color(at + 18u, (w >> 4u) & 15u, (w >> 8u) & 15u, w >> 16u, p, fg) * cov;
	return c + acc * (1.0 - c.a);
}

// Runs ops [start, end) over acc.
fn run_ops(start: u32, end: u32, p: vec2f, ppe: f32, fg: vec4f, acc_in: vec4f) -> vec4f {
	var stack: array<vec4f, 8>;
	var sp = 0u;
	var acc = acc_in;
	let margin = 1.0 / ppe;
	var at = start;
	loop {
		if (at >= end) { break; }
		let w = band(at);
		let op = w & 15u;
		if (op == 0u) {
			acc = run_layer(at, w, p, ppe, fg, acc);
			at += select(19u, 30u + 2u * (w >> 16u), ((w >> 4u) & 15u) >= 2u);
		} else if (op == 1u) {
			let jump = band(at + 1u);
			if (jump != 0u && !word_inside(at + 2u, p, margin)) {
				at = jump;
				continue;
			}
			stack[min(sp, 7u)] = acc;
			sp++;
			acc = vec4f(0.0);
			at += 6u;
		} else if (op == 2u) {
			let backdrop = stack[min(sp - 1u, 7u)];
			let parent = stack[min(sp - 2u, 7u)];
			sp -= 2u;
			let r = composite((w >> 8u) & 31u, acc, backdrop);
			acc = r + parent * (1.0 - r.a);
			at += 1u;
		} else {
			var cov = 0.0;
			if (word_inside(at + 2u, p, margin)) { cov = layer_coverage(at, p, ppe); }
			let parent = stack[min(sp - 1u, 7u)];
			sp -= 1u;
			let r = acc * cov;
			acc = r + parent * (1.0 - r.a);
			at += 18u;
		}
	}
	return acc;
}

// From 16 px per em the tile grid lists the ops that reach the pixel's tile, at every depth, so
// a glyph with thousands of tiny layers costs only those nearby; smaller glyphs run every op.
fn color_glyph(base: u32, p: vec2f, ppe: f32, fg: vec4f) -> vec4f {
	let end = band(base);
	if (ppe < 16.0) { return run_ops(base + 2u, end, p, ppe, fg, vec4f(0.0)); }
	let grid = band(base + 1u);
	let box = word_v4(grid);
	let tile = vec2u(clamp(vec2i((p - box.xy) / (box.zw - box.xy) * 16.0), vec2i(0), vec2i(15)));
	let cell = grid + 4u + 2u * (tile.y * 16u + tile.x);
	let first = band(cell);
	let count = band(cell + 1u);
	var stack: array<vec4f, 8>;
	var sp = 0u;
	var acc = vec4f(0.0);
	for (var i = 0u; i < count; i++) {
		let at = band(first + i);
		let w = band(at);
		let op = w & 15u;
		if (op == 0u) {
			acc = run_layer(at, w, p, ppe, fg, acc);
		} else if (op == 1u) {
			stack[min(sp, 7u)] = acc;
			sp++;
			acc = vec4f(0.0);
		} else if (op == 2u) {
			let backdrop = stack[min(sp - 1u, 7u)];
			let parent = stack[min(sp - 2u, 7u)];
			sp -= 2u;
			let r = composite((w >> 8u) & 31u, acc, backdrop);
			acc = r + parent * (1.0 - r.a);
		} else {
			var cov = 0.0;
			if (word_inside(at + 2u, p, 1.0 / ppe)) { cov = layer_coverage(at, p, ppe); }
			let parent = stack[min(sp - 1u, 7u)];
			sp -= 1u;
			let r = acc * cov;
			acc = r + parent * (1.0 - r.a);
		}
	}
	return acc;
}

// The slot comes from the instance, i.e. non-uniform control flow, where WGSL only allows
// sampling with explicit gradients.
fn sample_slot(s: u32, uv: vec2f, dx: vec2f, dy: vec2f) -> vec4f {
	switch s {
	case 0u: { return textureSampleGrad(t0, smp, uv, dx, dy); }
	case 1u: { return textureSampleGrad(t1, smp, uv, dx, dy); }
	case 2u: { return textureSampleGrad(t2, smp, uv, dx, dy); }
	case 3u: { return textureSampleGrad(t3, smp, uv, dx, dy); }
	case 4u: { return textureSampleGrad(t4, smp, uv, dx, dy); }
	case 5u: { return textureSampleGrad(t5, smp, uv, dx, dy); }
	case 6u: { return textureSampleGrad(t6, smp, uv, dx, dy); }
	case 7u: { return textureSampleGrad(t7, smp, uv, dx, dy); }
	case 8u: { return textureSampleGrad(t8, smp, uv, dx, dy); }
	case 9u: { return textureSampleGrad(t9, smp, uv, dx, dy); }
	case 10u: { return textureSampleGrad(t10, smp, uv, dx, dy); }
	case 11u: { return textureSampleGrad(t11, smp, uv, dx, dy); }
	case 12u: { return textureSampleGrad(t12, smp, uv, dx, dy); }
	case 13u: { return textureSampleGrad(t13, smp, uv, dx, dy); }
	default: { return textureSampleGrad(t14, smp, uv, dx, dy); }
	}
}

fn slot_size(s: u32) -> vec2f {
	switch s {
	case 0u: { return vec2f(textureDimensions(t0)); }
	case 1u: { return vec2f(textureDimensions(t1)); }
	case 2u: { return vec2f(textureDimensions(t2)); }
	case 3u: { return vec2f(textureDimensions(t3)); }
	case 4u: { return vec2f(textureDimensions(t4)); }
	case 5u: { return vec2f(textureDimensions(t5)); }
	case 6u: { return vec2f(textureDimensions(t6)); }
	case 7u: { return vec2f(textureDimensions(t7)); }
	case 8u: { return vec2f(textureDimensions(t8)); }
	case 9u: { return vec2f(textureDimensions(t9)); }
	case 10u: { return vec2f(textureDimensions(t10)); }
	case 11u: { return vec2f(textureDimensions(t11)); }
	case 12u: { return vec2f(textureDimensions(t12)); }
	case 13u: { return vec2f(textureDimensions(t13)); }
	default: { return vec2f(textureDimensions(t14)); }
	}
}

// Dashed and dotted strokes, after Blink's StyledStrokeData. style: 1 dashed, 2 dotted, plus 4
// when thinner than 3 CSS px. Dash and gap for width w: thin dashes are longer so they don't read
// as dots, and thin dots are square, a dash of w/w.
fn dash_lengths(w: f32, style: u32) -> vec2f {
	if ((style & 3u) == 2u) { return vec2f(w); }
	if ((style & 4u) == 0u) { return vec2f(2.0 * w, w); }
	return vec2f(3.0 * w, 2.0 * w);
}

// Blink's SelectBestDashGap: the gap nearest `gap` that fits whole dashes into len.
fn best_gap(len: f32, dash: f32, gap: f32, closed: bool) -> f32 {
	let n_min = floor(select(len + gap, len, closed) / (dash + gap));
	let n_max = n_min + 1.0;
	let g_min = (len - n_min * dash) / select(n_min - 1.0, n_min, closed);
	let g_max = (len - n_max * dash) / select(n_max - 1.0, n_max, closed);
	return select(g_max, g_min, g_max <= 0.0 || abs(g_min - gap) < abs(g_max - gap));
}

// Coverage at t along a stroke path of length len, `across` px off its centre line. An open path
// (one border side) has a dash or dot at both ends; a closed one wraps, centred on t = 0.
fn dash_pattern(t: f32, across: f32, len: f32, w: f32, style: u32, closed: bool) -> f32 {
	if (style == 2u) {
		let span = select(len - w, len, closed);
		let period = span / max(round(span / (2.0 * w)), 1.0);
		let at = select(t - w * 0.5, t, closed);
		let m = at - floor(at / max(period, 1e-3)) * period;
		let along = select(min(m, period - m), abs(at), span <= 0.0);
		return clamp(w * 0.5 - length(vec2f(along, across)) + 0.5, 0.0, 1.0);
	}
	var dg = dash_lengths(w, style);
	if (len <= dg.x * 2.0) { return 1.0; }
	let two = 2.0 * dg.x + dg.y * select(1.0, 2.0, closed);
	var period = dg.x + dg.y;
	if (len <= two) {
		dg *= len / two;
		period = dg.x + dg.y;
	} else {
		period = dg.x + best_gap(len, dg.x, dg.y, closed);
	}
	let at = select(t, t + dg.x * 0.5, closed);
	let m = at - floor(at / period) * period;
	let sd = select(-min(m - dg.x, period - m), min(m, dg.x - m), m <= dg.x);
	return clamp(sd + 0.5, 0.0, 1.0);
}

// Distance along the centre line of a rounded rect (half size h), clockwise from the middle of
// its top-left corner, and the line's length.
fn perimeter_pos(p: vec2f, h: vec2f, radii: vec4f) -> vec2f {
	let r = min(radii, vec4f(min(h.x, h.y)));
	let q = r * 1.5707964;
	let top = max(2.0 * h.x - r.x - r.y, 0.0);
	let right = max(2.0 * h.y - r.y - r.z, 0.0);
	let bottom = max(2.0 * h.x - r.z - r.w, 0.0);
	let left = max(2.0 * h.y - r.w - r.x, 0.0);
	let len = top + right + bottom + left + q.x + q.y + q.z + q.w;
	let rad = corner_radius(p, r);
	let c = h - rad;
	let a = abs(p);
	let v = p - select(vec2f(-1.0), vec2f(1.0), p >= vec2f(0.0)) * c;
	let quarter = 1.5707964;
	var pos: f32;
	if (rad > 0.0 && a.x > c.x && a.y > c.y) {
		if (p.y < 0.0 && p.x >= 0.0) {
			pos = top + clamp(atan2(v.x, -v.y), 0.0, quarter) * r.y;
		} else if (p.x >= 0.0) {
			pos = top + q.y + right + clamp(atan2(v.y, v.x), 0.0, quarter) * r.z;
		} else if (p.y >= 0.0) {
			pos = top + q.y + right + q.z + bottom + clamp(atan2(-v.x, v.y), 0.0, quarter) * r.w;
		} else {
			pos = len - q.x + clamp(atan2(-v.y, -v.x), 0.0, quarter) * r.x;
		}
	} else if (h.y - a.y < h.x - a.x) {
		if (p.y < 0.0) {
			pos = clamp(p.x + h.x - r.x, 0.0, top);
		} else {
			pos = top + q.y + right + q.z + clamp(h.x - r.z - p.x, 0.0, bottom);
		}
	} else if (p.x >= 0.0) {
		pos = top + q.y + clamp(p.y + h.y - r.y, 0.0, right);
	} else {
		pos = len - q.x - left + clamp(h.y - r.w - p.y, 0.0, left);
	}
	pos += q.x * 0.5;
	return vec2f(pos - floor(pos / max(len, 1e-3)) * len, len);
}

// The dash or dot pattern's coverage of a stroke band reaching `outer` px outside the box and
// `inner` inside, w wide (widths per side: [t, r, b, l]). Rounded boxes dash their centre line as
// one closed path; square ones dash each side from corner to corner, so corners stay covered.
fn dash_mask(p: vec2f, half_size: vec2f, radii: vec4f, widths: vec4f, w: f32, outer: f32, inner: f32, style: u32) -> f32 {
	if (any(radii > vec4f(0.0))) {
		let e = (outer - inner) * 0.5;
		let h = half_size + e;
		let r = select(vec4f(0.0), max(radii + e, vec4f(0.0)), radii > vec4f(0.0));
		let pos = perimeter_pos(p, h, r);
		return dash_pattern(pos.x, sd_round_box(p, h, r), pos.y, w, style, true);
	}
	let h = half_size + outer;
	let dv = h.x - abs(p.x);
	let dh = h.y - abs(p.y);
	let wv = select(widths.w, widths.y, p.x >= 0.0);
	let wh = select(widths.x, widths.z, p.y >= 0.0);
	if (dh * wv <= dv * wh) {
		return dash_pattern(p.x + h.x, dh - wh * 0.5, 2.0 * h.x, wh, style, false);
	}
	return dash_pattern(p.y + h.y, dv - wv * 0.5, 2.0 * h.y, wv, style, false);
}

// Rounded-rect gaussian shadow, after Evan Wallace's closed form: erf along x, and in y erf
// over the straight sides and 8 samples over each corner band.
fn erf2(v: vec2f) -> vec2f {
	let s = sign(v);
	let a = abs(v);
	var x = 1.0 + (0.278393 + (0.230389 + 0.078108 * (a * a)) * a) * a;
	x *= x;
	return s - s / (x * x);
}

fn gaussian(x: f32, sigma: f32) -> f32 {
	return exp(-(x * x) / (2.0 * sigma * sigma)) / (2.5066283 * sigma);
}

fn shadow_x(x: f32, y: f32, sigma: f32, corner: f32, half_size: vec2f) -> f32 {
	let delta = min(half_size.y - corner - abs(y), 0.0);
	let curved = half_size.x - corner + sqrt(max(0.0, corner * corner - delta * delta));
	let integral = 0.5 + 0.5 * erf2((x + vec2f(-curved, curved)) * (0.70710678 / sigma));
	return integral.y - integral.x;
}

fn shadow_band(p: vec2f, half_size: vec2f, sigma: f32, corner: f32, a: f32, b: f32) -> f32 {
	if (b <= a) {
		return 0.0;
	}
	let dy = (b - a) / 8.0;
	var y = a + dy * 0.5;
	var value = 0.0;
	for (var i = 0; i < 8; i++) {
		value += shadow_x(p.x, p.y - y, sigma, corner, half_size) * gaussian(y, sigma) * dy;
		y += dy;
	}
	return value;
}

fn shadow(p: vec2f, half_size: vec2f, sigma: f32, corner: f32) -> f32 {
	let first = clamp(-3.0 * sigma, p.y - half_size.y, p.y + half_size.y);
	let last = clamp(3.0 * sigma, p.y - half_size.y, p.y + half_size.y);
	let straight = half_size.y - corner;
	let lo = clamp(p.y - straight, first, last);
	let hi = clamp(p.y + straight, first, last);
	let cdf = erf2(vec2f(lo, hi) * (0.70710678 / sigma));
	var value = shadow_x(p.x, 0.0, sigma, corner, half_size) * 0.5 * (cdf.y - cdf.x);
	value += shadow_band(p, half_size, sigma, corner, first, lo);
	value += shadow_band(p, half_size, sigma, corner, hi, last);
	return value;
}

// Which side of a border p (from the box's top left) is on, 0 to 3 for top, right, bottom and
// left: the nearest relative to each side's width, so corners split from the outer corner to
// the inner one as in CSS.
fn border_side(p: vec2f, size: vec2f, widths: vec4f) -> u32 {
	let big = 1e9;
	let d = vec4f(
		select(big, p.y / widths.x, widths.x > 0.0),
		select(big, (size.x - p.x) / widths.y, widths.y > 0.0),
		select(big, (size.y - p.y) / widths.z, widths.z > 0.0),
		select(big, p.x / widths.w, widths.w > 0.0));
	var side = 0u;
	var best = d.x;
	if (d.y < best) { side = 1u; best = d.y; }
	if (d.z < best) { side = 2u; best = d.z; }
	if (d.w < best) { side = 3u; }
	return side;
}

// Coverage of a rounded rect blurred by a gaussian of sigma.
fn blurred_box(p: vec2f, half_size: vec2f, radii: vec4f, radii_y: vec4f, sigma: f32) -> f32 {
	if (sigma < 0.5) {
		return coverage(sd_ellipse_box(p, half_size, radii, radii_y));
	}
	let ry = select(radii, radii_y, radii_y > vec4f(0.0));
	let corner = min(corner_radius(p, min(radii, ry)), min(half_size.x, half_size.y));
	return shadow(p, half_size, sigma, corner);
}

// A shadow shape's corner radii: the box's grown by spread, sharper for small radii as CSS
// specifies, so a square box keeps square shadow corners.
fn spread_radii(r: vec4f, spread: f32) -> vec4f {
	if (spread <= 0.0) {
		return max(r + spread, vec4f(0.0));
	}
	let ratio = min(r / spread, vec4f(1.0)) - 1.0;
	return r + spread * (1.0 + ratio * ratio * ratio);
}

@fragment
fn fs(v: Varyings) -> @location(0) vec4f {
	let pos = v.pos.xy;
	// Texture coordinates and their gradients, taken here in uniform control flow.
	let uv = mix(v.uv.xy, v.uv.zw, (pos - v.rect.xy) / v.rect.zw);
	let uv_dx = dpdx(uv);
	let uv_dy = dpdy(uv);

	let half_size = v.rect.zw * 0.5;
	let p = pos - (v.rect.xy + half_size);
	let kind = v.kinds.x;
	var color = vec4f(0.0);

	if (kind == 2u) {
		var a = sample_slot(v.kinds.z, uv, uv_dx, uv_dy).r;
		// Magnified glyph bitmaps: treat coverage as a distance ramp so edges stay sharp.
		let sharpen = v.params.z;
		if (sharpen > 1.0) {
			a = clamp((a - 0.5) * sharpen + 0.5, 0.0, 1.0);
		}
		color = text_ink(a, v.color0);
	} else if (kind == 3u) {
		// uv is the glyph's em box (x0, y1, x1, y0), so uv here is the pixel's em position.
		let em_size = vec2f(v.uv.z - v.uv.x, v.uv.y - v.uv.w);
		let ppe = v.rect.zw / em_size;
		let a = vector_coverage(v.extra.x | (v.extra.y << 16u), uv, ppe, vec2f(v.uv.x, v.uv.w), em_size);
		color = text_ink(a, v.color0);
	} else if (kind == 4u) {
		let em_size = vec2f(v.uv.z - v.uv.x, v.uv.y - v.uv.w);
		let ppe = v.rect.z / em_size.x;
		// Like Chrome, color glyphs keep their colors and take the text color's alpha.
		color = color_glyph(v.extra.x | (v.extra.y << 16u), uv, ppe, v.color0) * v.color0.a;
	} else if (kind == 5u) {
		// Atlas cells (premultiplied) must not sample their neighbours.
		let half_texel = 0.5 / slot_size(v.kinds.z);
		let inside = clamp(uv, v.uv.xy + half_texel, v.uv.zw - half_texel);
		color = sample_slot(v.kinds.z, inside, uv_dx, uv_dy) * v.color0.a;
	} else if (kind == 6u) {
		let size = slot_size(v.kinds.z);
		color = sample_slot(v.kinds.z, uv / size, uv_dx / size, uv_dy / size);
	} else if (kind == 1u) {
		// rect is the shadow's shape and radii its box's; uv is the box, whose inside an outer
		// shadow leaves bare. An inset shadow's rect is the padding box and uv the hole in it.
		let sigma = v.params.z;
		let inset = v.kinds.w == 1u;
		let shape_r = spread_radii(v.radii, v.params.y);
		let shape_ry = select(vec4f(0.0), max(spread_radii(v.radii_y, v.params.y), vec4f(0.001)), v.radii_y > vec4f(0.0));
		var a: f32;
		if (inset) {
			let hole_half = v.uv.zw * 0.5;
			let hp = pos - (v.uv.xy + hole_half);
			var hole = 0.0;
			if (all(hole_half > vec2f(0.0))) {
				hole = blurred_box(hp, hole_half, shape_r, shape_ry, sigma);
			}
			a = coverage(sd_ellipse_box(p, half_size, v.radii, v.radii_y)) * (1.0 - hole);
		} else {
			a = blurred_box(p, half_size, shape_r, shape_ry, sigma);
			let box_half = v.uv.zw * 0.5;
			a *= 1.0 - coverage(sd_ellipse_box(pos - (v.uv.xy + box_half), box_half, v.radii, v.radii_y));
		}
		color = premul(v.color0) * a;
		// Faint wide glows band on 8 bit targets; kinds.z asks for triangular dither.
		if (v.kinds.z == 1u && color.a > 0.0) {
			let n = fract(sin(dot(pos, vec2f(12.9898, 78.233))) * 43758.5453) + fract(sin(dot(pos, vec2f(39.3468, 11.1353))) * 24634.6345) - 1.0;
			color = vec4f(max(color.rgb + vec3f(n / 255.0) * min(color.a * 255.0, 1.0), vec3f(0.0)), color.a);
		}
	} else {
		let d = sd_ellipse_box(p, half_size, v.radii, v.radii_y);
		let fill_kind = v.kinds.y;
		var fill = vec4f(0.0);
		if (fill_kind == 1u) {
			fill = premul(v.color0);
		} else if (fill_kind == 2u) {
			let lp = pos - v.rect.xy;
			let dir = v.uv.zw - v.uv.xy;
			let t = clamp(dot(lp - v.uv.xy, dir) / max(dot(dir, dir), 1e-6), 0.0, 1.0);
			let at = vec2f((t * 255.0 + 0.5) / 256.0, (f32(v.extra.x) + 0.5) / RAMP_ROWS);
			fill = textureSampleLevel(ramp, smp, at, 0.0);
		} else if (fill_kind == 3u) {
			// Atlas cells (svg rasters) must not sample their neighbours.
			let repeat = vec2<bool>((v.extra.x & 1u) != 0u, (v.extra.x & 2u) != 0u);
			let lo = select(min(v.uv.xy, v.uv.zw), vec2f(0.0), repeat);
			let hi = select(max(v.uv.xy, v.uv.zw), vec2f(1.0), repeat);
			let tiled = select(uv, fract(uv), repeat);
			let half_texel = 0.5 / slot_size(v.kinds.z);
			let inside = clamp(tiled, max(lo, vec2f(0.0)) + half_texel, min(hi, vec2f(1.0)) - half_texel);
			fill = sample_slot(v.kinds.z, inside, uv_dx, uv_dy);
			let px = vec2f(length(vec2f(uv_dx.x, uv_dy.x)), length(vec2f(uv_dx.y, uv_dy.y)));
			let in_lo = select(vec2f(1.0), clamp(uv / px + 0.5, vec2f(0.0), vec2f(1.0)), lo < vec2f(0.0));
			let in_hi = select(vec2f(1.0), clamp((1.0 - uv) / px + 0.5, vec2f(0.0), vec2f(1.0)), hi > vec2f(1.0));
			fill *= in_lo.x * in_lo.y * in_hi.x * in_hi.y;
		}
		color = fill * coverage(d);
		let stroke_width = v.params.y;
		if (stroke_width > 0.0) {
			let stroke_align = v.kinds.w;
			var s: f32;
			if (stroke_align == 3u) {
				// Per-side inside border (CSS border-*): the band between the box and the box
				// inset by [t, r, b, l], inner radii shrunk like CSS padding-box corners.
				let bw = v.uv;
				let lo = v.rect.xy + vec2f(bw.w, bw.x);
				let hi = v.rect.xy + v.rect.zw - vec2f(bw.y, bw.z);
				let shrink = vec4f(max(bw.x, bw.w), max(bw.x, bw.y), max(bw.z, bw.y), max(bw.z, bw.w));
				let ir = max(v.radii - shrink, vec4f(0.0));
				let iry = inner_radii_y(v.radii_y, shrink);
				var di = 1e9;
				if (hi.x > lo.x && hi.y > lo.y) {
					di = sd_ellipse_box(pos - (lo + hi) * 0.5, (hi - lo) * 0.5, ir, iry);
				}
				s = clamp(coverage(d) - coverage(di), 0.0, 1.0);
				let style = v.extra.y & 0xFFu;
				if (style != 0u) {
					s *= dash_mask(p, half_size, v.radii, bw, stroke_width, 0.0, stroke_width, style);
				}
				let sides = (v.extra.y >> 8u) & 0xFu;
				if (sides != 0u) {
					s *= f32((sides >> border_side(pos - v.rect.xy, v.rect.zw, bw)) & 1u);
				}
			} else {
				let inner = select(select(0.0, stroke_width * 0.5, stroke_align == 1u), stroke_width, stroke_align == 0u);
				let outer = stroke_width - inner;
				s = clamp(coverage(d - outer) - coverage(d + inner), 0.0, 1.0);
				if (v.extra.y != 0u) {
					s *= dash_mask(p, half_size, v.radii, vec4f(stroke_width), stroke_width, outer, inner, v.extra.y);
				}
			}
			let stroke = premul(v.color1) * s;
			color = stroke + color * (1.0 - stroke.a);
		}
	}

	if (v.clip.z < 1e8) {
		let clip_half = v.clip.zw * 0.5;
		color *= coverage(sd_ellipse_box(v.pos.zw - (v.clip.xy + clip_half), clip_half, v.clip_radii, v.clip_radii_y));
	}
	if (v.outer.z < 1e8) {
		let inside = min(v.device - v.outer.xy, v.outer.xy + v.outer.zw - v.device);
		color *= clamp(min(inside.x, inside.y) + 0.5, 0.0, 1.0);
	}
	return color * v.params.w;
}
