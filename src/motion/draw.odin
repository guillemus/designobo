package motion

import r "../render"
import "core:math"

Color :: r.Color

Rect :: struct {
	x, y, w, h: f32,
}

Family :: enum {
	Sans,
	Display,
}

Weight :: enum i32 {
	Regular  = 400,
	Medium   = 500,
	Semibold = 600,
	Bold     = 700,
}

View :: struct {
	x, y:  f32,
	scale: f32,
	dpr:   f32,
	w, h:  f32,
	clip:  [4]f32,
	round: f32,
	cam:   [3]f32,
	alpha: f32,
}

Saved_Clip :: struct {
	clip:  [4]f32,
	round: f32,
}

view: View
cams: [dynamic][3]f32
alphas: [dynamic]f32
clips: [dynamic]Saved_Clip
waiting: bool

set_view :: proc(x, y, scale, dpr, w, h: f32) {
	view = {
		x     = x,
		y     = y,
		scale = scale,
		dpr   = dpr,
		w     = w,
		h     = h,
		cam   = {0, 0, 1},
		alpha = 1,
		clip  = {x * dpr, y * dpr, w * scale * dpr, h * scale * dpr},
	}
	clear(&cams)
	clear(&alphas)
	clear(&clips)
}

push_camera :: proc(cx, cy, zoom: f32) {
	append(&cams, view.cam)
	c := view.cam
	view.cam = {c.x + cx * (1 - zoom) * c.z, c.y + cy * (1 - zoom) * c.z, c.z * zoom}
}

push_offset :: proc(dx, dy: f32) {
	append(&cams, view.cam)
	c := view.cam
	view.cam = {c.x + dx * c.z, c.y + dy * c.z, c.z}
}

pop_camera :: proc() {
	if len(cams) > 0 do view.cam = pop(&cams)
}

push_alpha :: proc(a: f32) {
	append(&alphas, view.alpha)
	view.alpha *= clamp01(a)
}

pop_alpha :: proc() {
	if len(alphas) > 0 do view.alpha = pop(&alphas)
}

push_clip :: proc(a: Rect, radius: f32 = 0) {
	append(&clips, Saved_Clip{view.clip, view.round})
	p, k := dev(a.x, a.y), unit()
	c := view.clip
	x0, y0 := max(p.x, c.x), max(p.y, c.y)
	x1, y1 := min(p.x + a.w * k, c.x + c.z), min(p.y + a.h * k, c.y + c.w)
	view.clip = {x0, y0, max(x1 - x0, 0), max(y1 - y0, 0)}
	view.round = radius * k
}

pop_clip :: proc() {
	if len(clips) > 0 {
		c := pop(&clips)
		view.clip, view.round = c.clip, c.round
	}
}

@(private = "file")
dev :: proc(x, y: f32) -> [2]f32 {
	c := view.cam
	k := view.scale * view.dpr
	return {view.x * view.dpr + (x * c.z + c.x) * k, view.y * view.dpr + (y * c.z + c.y) * k}
}

@(private = "file")
unit :: proc() -> f32 {
	return view.cam.z * view.scale * view.dpr
}

rgb :: proc(hex: u32, alpha: f32 = 1) -> Color {
	return {u8(hex >> 16), u8(hex >> 8), u8(hex), u8(clamp01(alpha) * 255 + 0.5)}
}

fade :: proc(c: Color, alpha: f32) -> Color {
	c := c
	c.a = u8(f32(c.a) * clamp01(alpha) + 0.5)
	return c
}

mix :: proc(a, b: Color, k: f32) -> Color {
	k := clamp01(k)
	if k == 0 do return a
	if k == 1 do return b
	la, lb := oklab(a), oklab(b)
	c := la + (lb - la) * k
	return from_oklab(c, lerp(f32(a.a), f32(b.a), k))
}

@(private = "file")
linear :: proc(c: u8) -> f32 {
	x := f32(c) / 255
	return x <= 0.04045 ? x / 12.92 : math.pow((x + 0.055) / 1.055, 2.4)
}

@(private = "file")
gamma :: proc(x: f32) -> u8 {
	x := clamp01(x)
	y := x <= 0.0031308 ? x * 12.92 : 1.055 * math.pow(x, 1 / 2.4) - 0.055
	return u8(clamp01(y) * 255 + 0.5)
}

@(private = "file")
oklab :: proc(c: Color) -> [3]f32 {
	r, g, b := linear(c.r), linear(c.g), linear(c.b)
	l := math.pow(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b, 1.0 / 3)
	m := math.pow(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b, 1.0 / 3)
	s := math.pow(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b, 1.0 / 3)
	return {
		0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
		1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
		0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s,
	}
}

@(private = "file")
from_oklab :: proc(c: [3]f32, alpha: f32) -> Color {
	l := c.x + 0.3963377774 * c.y + 0.2158037573 * c.z
	m := c.x - 0.1055613458 * c.y - 0.0638541728 * c.z
	s := c.x - 0.0894841775 * c.y - 1.2914855480 * c.z
	l, m, s = l * l * l, m * m * m, s * s * s
	return {
		gamma(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
		gamma(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
		gamma(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s),
		u8(clamp(alpha, 0, 255) + 0.5),
	}
}

rrect :: proc(a: Rect, radius: f32, color: Color) {
	color := fade(color, view.alpha)
	if color.a == 0 do return
	p, k := dev(a.x, a.y), unit()
	r.batch_push(
		&r.st.batch,
		r.Instance {
			rect = {p.x, p.y, a.w * k, a.h * k},
			radii = radius * k,
			clip = view.clip,
			clip_radii = view.round,
			color0 = color,
			params = {1, 0, 0, 1},
			meta = {u8(r.Instance_Kind.Rect), u8(r.Instance_Fill.Solid), 0, 0},
		},
	)
}

circle :: proc(cx, cy, radius: f32, color: Color) {
	rrect({cx - radius, cy - radius, radius * 2, radius * 2}, radius, color)
}

pen_line :: proc(points: [][2]f32, width: f32, color: Color) {
	if len(points) == 0 do return
	radius := width / 2
	last := points[len(points) - 1]
	for i in 0 ..< len(points) - 1 {
		a, b := points[i], points[i + 1]
		length := pen_length(b - a)
		if length == 0 do continue
		ta := pen_tangent(b - points[max(i - 1, 0)], length)
		tb := pen_tangent(points[min(i + 2, len(points) - 1)] - a, length)
		steps := max(int(math.ceil(length / (radius * 0.4))), 1)
		for s in 0 ..< steps {
			t := f32(s) / f32(steps)
			t2, t3 := t * t, t * t * t
			p := a * (2 * t3 - 3 * t2 + 1) + ta * (t3 - 2 * t2 + t) + b * (3 * t2 - 2 * t3) + tb * (t3 - t2)
			circle(p.x, p.y, radius, color)
		}
	}
	circle(last.x, last.y, radius, color)
}

@(private = "file")
pen_length :: proc(d: [2]f32) -> f32 {
	return math.sqrt(d.x * d.x + d.y * d.y)
}

@(private = "file")
pen_tangent :: proc(d: [2]f32, length: f32) -> [2]f32 {
	n := pen_length(d)
	return n == 0 ? {} : d / n * length
}

stroke :: proc(a: Rect, radius, width: f32, color: Color) {
	color := fade(color, view.alpha)
	if color.a == 0 do return
	p, k := dev(a.x, a.y), unit()
	r.batch_push(
		&r.st.batch,
		r.Instance {
			rect = {p.x, p.y, a.w * k, a.h * k},
			radii = radius * k,
			clip = view.clip,
			clip_radii = view.round,
			color1 = color,
			params = {1, width * k, 0, 1},
			meta = {u8(r.Instance_Kind.Rect), u8(r.Instance_Fill.None), 0, u8(r.Stroke_Align.Inside)},
		},
	)
}

shadow :: proc(a: Rect, radius: f32, offset: [2]f32, blur: f32, color: Color) {
	color := fade(color, view.alpha)
	if color.a == 0 do return
	p, k := dev(a.x, a.y), unit()
	sigma := blur * 0.5 * k
	box := [4]f32{p.x, p.y, a.w * k, a.h * k}
	r.batch_push(
		&r.st.batch,
		r.Instance {
			rect = {box.x + offset.x * k, box.y + offset.y * k, box.z, box.w},
			radii = radius * k,
			clip = view.clip,
			clip_radii = view.round,
			uv = box,
			color0 = color,
			params = {3 * sigma + 1, 0, sigma, 1},
			meta = {u8(r.Instance_Kind.Shadow), 0, 0, 0},
		},
	)
}

glow :: proc(cx, cy, w, h, blur: f32, color: Color) {
	color := fade(color, view.alpha)
	if color.a == 0 do return
	p, k := dev(cx - w / 2, cy - h / 2), unit()
	sigma := blur * 0.5 * k
	r.batch_push(
		&r.st.batch,
		r.Instance {
			rect = {p.x, p.y, w * k, h * k},
			radii = min(w, h) * 0.5 * k,
			clip = view.clip,
			clip_radii = view.round,
			uv = {-1e6, -1e6, 0, 0},
			color0 = color,
			params = {3 * sigma + 1, 0, sigma, 1},
			meta = {u8(r.Instance_Kind.Shadow), 0, 0, 0},
		},
	)
}

gradient :: proc(a: Rect, radius, angle: f32, from, to: Color, alpha: f32 = 1) {
	opacity := clamp01(alpha) * view.alpha
	if opacity <= 0 do return
	p, k := dev(a.x, a.y), unit()
	g := r.Gradient {
		angle = angle,
		count = 2,
	}
	g.stops[0] = {0, from}
	g.stops[1] = {1, to}
	r.batch_push(
		&r.st.batch,
		r.Instance {
			rect = {p.x, p.y, a.w * k, a.h * k},
			radii = radius * k,
			clip = view.clip,
			clip_radii = view.round,
			uv = r.gradient_line(angle, a.w * k, a.h * k),
			params = {1, 0, 0, opacity},
			meta = {u8(r.Instance_Kind.Rect), u8(r.Instance_Fill.Gradient), 0, 0},
			extra = {r.ramp_row(&r.st.ramps, &g), 0},
		},
	)
}

font :: proc(family: Family, weight: Weight) -> int {
	return r.font_intern(family == .Display ? "Funnel Display" : "Inter", i32(weight), false)
}

measure :: proc(s: string, size: f32, family := Family.Sans, weight := Weight.Regular) -> f32 {
	if s == "" do return 0
	w: f32
	for g in r.shaped_glyphs(r.shape_plain(font(family, weight), s)) do w += g.adv * size
	return w
}

text :: proc(x, y: f32, s: string, size: f32, color: Color, family := Family.Sans, weight := Weight.Regular) -> f32 {
	if s == "" do return 0
	f := font(family, weight)
	color := fade(color, view.alpha)
	if color.a == 0 do return measure(s, size, family, weight)
	if !r.font_drawable(f) {
		waiting = true
		return measure(s, size, family, weight)
	}
	k := unit()
	px := size * k
	cur := r.Clip_Frame {
		clip    = view.clip,
		radii   = view.round,
		opacity = 1,
	}
	p := dev(x, y)
	pen := p.x
	for g in r.shaped_glyphs(r.shape_plain(f, s)) {
		if .Hidden not_in g.flags && .Space not_in g.flags {
			r.push_glyph(int(g.font), g.id, px, pen + g.ox * px, p.y - g.oy * px, color, &cur, 1)
		}
		pen += g.adv * px
	}
	return (pen - p.x) / k
}

text_mid :: proc(cx, y: f32, s: string, size: f32, color: Color, family := Family.Sans, weight := Weight.Regular) {
	text(cx - measure(s, size, family, weight) / 2, y, s, size, color, family, weight)
}
