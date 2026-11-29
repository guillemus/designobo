package motion

import "app:render"
import "app:theme"
import "core:math"

Color :: render.Color

Rect :: render.Rect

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
	x, y:        f32,
	scale:       f32,
	pixel_ratio: f32,
	w, h:        f32,
	clip:        [4]f32,
	round:       f32,
	camera:      [3]f32,
	alpha:       f32,
}

Saved_Clip :: struct {
	clip:  [4]f32,
	round: f32,
}

view: View
camera_stack: [dynamic][3]f32
alpha_stack: [dynamic]f32
clip_stack: [dynamic]Saved_Clip
waiting: bool

set_view :: proc(x, y, scale, pixel_ratio, w, h: f32) {
	view = {
		x           = x,
		y           = y,
		scale       = scale,
		pixel_ratio = pixel_ratio,
		w           = w,
		h           = h,
		camera      = {0, 0, 1},
		alpha       = 1,
		clip        = {
			x * pixel_ratio,
			y * pixel_ratio,
			w * scale * pixel_ratio,
			h * scale * pixel_ratio,
		},
	}
	clear(&camera_stack)
	clear(&alpha_stack)
	clear(&clip_stack)
}

push_camera :: proc(cx, cy, zoom: f32) {
	append(&camera_stack, view.camera)

	camera := view.camera
	zoomed_x := camera.x + cx * (1 - zoom) * camera.z
	zoomed_y := camera.y + cy * (1 - zoom) * camera.z
	view.camera = {zoomed_x, zoomed_y, camera.z * zoom}
}

push_offset :: proc(dx, dy: f32) {
	append(&camera_stack, view.camera)

	camera := view.camera
	view.camera = {camera.x + dx * camera.z, camera.y + dy * camera.z, camera.z}
}

pop_camera :: proc() {
	if len(camera_stack) > 0 {
		view.camera = pop(&camera_stack)
	}
}

push_alpha :: proc(alpha: f32) {
	append(&alpha_stack, view.alpha)
	view.alpha *= clamp01(alpha)
}

pop_alpha :: proc() {
	if len(alpha_stack) > 0 {
		view.alpha = pop(&alpha_stack)
	}
}

push_clip :: proc(area: Rect, radius: f32 = 0) {
	append(&clip_stack, Saved_Clip{view.clip, view.round})

	top_left := device_point(area.x, area.y)
	pixels_per_unit := unit()
	outer := view.clip
	left := max(top_left.x, outer.x)
	top := max(top_left.y, outer.y)
	right := min(top_left.x + area.w * pixels_per_unit, outer.x + outer.z)
	bottom := min(top_left.y + area.h * pixels_per_unit, outer.y + outer.w)

	view.clip = {left, top, max(right - left, 0), max(bottom - top, 0)}
	view.round = radius * pixels_per_unit
}

pop_clip :: proc() {
	if len(clip_stack) > 0 {
		saved := pop(&clip_stack)
		view.clip = saved.clip
		view.round = saved.round
	}
}

device_point :: proc(x, y: f32) -> [2]f32 {
	camera := view.camera
	device_scale := view.scale * view.pixel_ratio
	device_x := view.x * view.pixel_ratio + (x * camera.z + camera.x) * device_scale
	device_y := view.y * view.pixel_ratio + (y * camera.z + camera.y) * device_scale
	return {device_x, device_y}
}

unit :: proc() -> f32 {
	return view.camera.z * view.scale * view.pixel_ratio
}

rgb :: proc(hex: u32, alpha: f32 = 1) -> Color {
	return {u8(hex >> 16), u8(hex >> 8), u8(hex), u8(clamp01(alpha) * 255 + 0.5)}
}

fade :: proc(color: Color, alpha: f32) -> Color {
	color := color
	color.a = u8(f32(color.a) * clamp01(alpha) + 0.5)
	return color
}

color_mix :: proc(from, to: Color, amount: f32) -> Color {
	amount := clamp01(amount)
	if amount == 0 {
		return from
	}
	if amount == 1 {
		return to
	}

	from_lab := oklab(from)
	to_lab := oklab(to)
	mixed_lab := from_lab + (to_lab - from_lab) * amount
	mixed_alpha := lerp(f32(from.a), f32(to.a), amount)
	return from_oklab(mixed_lab, mixed_alpha)
}

@(private = "file")
linear :: proc(channel: u8) -> f32 {
	x := f32(channel) / 255
	if x <= 0.04045 {
		return x / 12.92
	}

	return math.pow((x + 0.055) / 1.055, 2.4)
}

@(private = "file")
gamma :: proc(x: f32) -> u8 {
	x := clamp01(x)

	encoded: f32
	if x <= 0.0031308 {
		encoded = x * 12.92
	} else {
		encoded = 1.055 * math.pow(x, 1 / 2.4) - 0.055
	}

	return u8(clamp01(encoded) * 255 + 0.5)
}

@(private = "file")
oklab :: proc(color: Color) -> [3]f32 {
	r := linear(color.r)
	g := linear(color.g)
	b := linear(color.b)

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
from_oklab :: proc(lab: [3]f32, alpha: f32) -> Color {
	l := lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z
	m := lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z
	s := lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z

	l = l * l * l
	m = m * m * m
	s = s * s * s

	return {
		gamma(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
		gamma(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
		gamma(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s),
		u8(clamp(alpha, 0, 255) + 0.5),
	}
}

rrect :: proc(area: Rect, radius: f32, color: Color) {
	color := fade(color, view.alpha)
	if color.a == 0 {
		return
	}

	top_left := device_point(area.x, area.y)
	pixels_per_unit := unit()
	instance := render.Instance {
		rect       = {top_left.x, top_left.y, area.w * pixels_per_unit, area.h * pixels_per_unit},
		radii      = radius * pixels_per_unit,
		clip       = view.clip,
		clip_radii = view.round,
		color0     = color,
		params     = {1, 0, 0, 1},
		meta       = {u8(render.Instance_Kind.Rect), u8(render.Instance_Fill.Solid), 0, 0},
	}
	render.batch_push(&render.state.batch, instance)
}

circle :: proc(cx, cy, radius: f32, color: Color) {
	rrect({cx - radius, cy - radius, radius * 2, radius * 2}, radius, color)
}

pen_line :: proc(points: [][2]f32, width: f32, color: Color) {
	if len(points) == 0 {
		return
	}

	radius := width / 2
	last := points[len(points) - 1]
	for i in 0 ..< len(points) - 1 {
		from := points[i]
		to := points[i + 1]
		length := pen_length(to - from)
		if length == 0 {
			continue
		}

		before := points[max(i - 1, 0)]
		after := points[min(i + 2, len(points) - 1)]
		from_tangent := pen_tangent(to - before, length)
		to_tangent := pen_tangent(after - from, length)

		steps := max(int(math.ceil(length / (radius * 0.4))), 1)
		for step in 0 ..< steps {
			t := f32(step) / f32(steps)
			t2 := t * t
			t3 := t * t * t
			point :=
				from * (2 * t3 - 3 * t2 + 1) +
				from_tangent * (t3 - 2 * t2 + t) +
				to * (3 * t2 - 2 * t3) +
				to_tangent * (t3 - t2)
			circle(point.x, point.y, radius, color)
		}
	}

	circle(last.x, last.y, radius, color)
}

@(private = "file")
pen_length :: proc(delta: [2]f32) -> f32 {
	return math.sqrt(delta.x * delta.x + delta.y * delta.y)
}

@(private = "file")
pen_tangent :: proc(direction: [2]f32, length: f32) -> [2]f32 {
	direction_length := pen_length(direction)
	if direction_length == 0 {
		return {}
	}

	return direction / direction_length * length
}

stroke :: proc(area: Rect, radius, width: f32, color: Color) {
	color := fade(color, view.alpha)
	if color.a == 0 {
		return
	}

	top_left := device_point(area.x, area.y)
	pixels_per_unit := unit()
	instance := render.Instance {
		rect       = {top_left.x, top_left.y, area.w * pixels_per_unit, area.h * pixels_per_unit},
		radii      = radius * pixels_per_unit,
		clip       = view.clip,
		clip_radii = view.round,
		color1     = color,
		params     = {1, width * pixels_per_unit, 0, 1},
		meta       = {
			u8(render.Instance_Kind.Rect),
			u8(render.Instance_Fill.None),
			0,
			u8(render.Stroke_Align.Inside),
		},
	}
	render.batch_push(&render.state.batch, instance)
}

shadow :: proc(area: Rect, radius: f32, offset: [2]f32, blur: f32, color: Color) {
	color := fade(color, view.alpha)
	if color.a == 0 {
		return
	}

	top_left := device_point(area.x, area.y)
	pixels_per_unit := unit()
	sigma := blur * 0.5 * pixels_per_unit
	box := [4]f32{top_left.x, top_left.y, area.w * pixels_per_unit, area.h * pixels_per_unit}
	shifted_x := box.x + offset.x * pixels_per_unit
	shifted_y := box.y + offset.y * pixels_per_unit

	instance := render.Instance {
		rect       = {shifted_x, shifted_y, box.z, box.w},
		radii      = radius * pixels_per_unit,
		clip       = view.clip,
		clip_radii = view.round,
		uv         = box,
		color0     = color,
		params     = {3 * sigma + 1, 0, sigma, 1},
		meta       = {u8(render.Instance_Kind.Shadow), 0, 1, 0},
	}
	render.batch_push(&render.state.batch, instance)
}

glow :: proc(cx, cy, w, h, blur: f32, color: Color) {
	color := fade(color, view.alpha)
	if color.a == 0 {
		return
	}

	top_left := device_point(cx - w / 2, cy - h / 2)
	pixels_per_unit := unit()
	sigma := blur * 0.5 * pixels_per_unit
	instance := render.Instance {
		rect       = {top_left.x, top_left.y, w * pixels_per_unit, h * pixels_per_unit},
		radii      = min(w, h) * 0.5 * pixels_per_unit,
		clip       = view.clip,
		clip_radii = view.round,
		uv         = {-1e6, -1e6, 0, 0},
		color0     = color,
		params     = {3 * sigma + 1, 0, sigma, 1},
		meta       = {u8(render.Instance_Kind.Shadow), 0, 1, 0},
	}
	render.batch_push(&render.state.batch, instance)
}

gradient :: proc(area: Rect, radius, angle: f32, from, to: Color, alpha: f32 = 1) {
	opacity := clamp01(alpha) * view.alpha
	if opacity <= 0 {
		return
	}

	top_left := device_point(area.x, area.y)
	pixels_per_unit := unit()
	width := area.w * pixels_per_unit
	height := area.h * pixels_per_unit

	ramp := render.Gradient {
		angle = angle,
		count = 2,
	}
	ramp.stops[0] = {0, from}
	ramp.stops[1] = {1, to}

	instance := render.Instance {
		rect       = {top_left.x, top_left.y, width, height},
		radii      = radius * pixels_per_unit,
		clip       = view.clip,
		clip_radii = view.round,
		uv         = render.gradient_line(angle, width, height),
		params     = {1, 0, 0, opacity},
		meta       = {u8(render.Instance_Kind.Rect), u8(render.Instance_Fill.Gradient), 0, 0},
		extra      = {render.ramp_row(&render.state.ramps, &ramp), 0},
	}
	render.batch_push(&render.state.batch, instance)
}

font :: proc(family: Family, weight: Weight) -> int {
	font_name := "Inter"
	if family == .Display {
		font_name = theme.FONT
	}

	return render.font_intern(font_name, i32(weight), false)
}

measure :: proc(
	content: string,
	size: f32,
	family := Family.Display,
	weight := Weight.Regular,
) -> f32 {
	if content == "" {
		return 0
	}

	shaped := render.shape_plain(font(family, weight), content)
	width: f32
	for glyph in render.shaped_glyphs(shaped) {
		width += glyph.advance * size
	}

	return width
}

text :: proc(
	x, y: f32,
	content: string,
	size: f32,
	color: Color,
	family := Family.Display,
	weight := Weight.Regular,
) -> f32 {
	if content == "" {
		return 0
	}

	font_id := font(family, weight)
	color := fade(color, view.alpha)
	if color.a == 0 {
		return measure(content, size, family, weight)
	}
	if !render.font_drawable(font_id) {
		waiting = true
		return measure(content, size, family, weight)
	}

	pixels_per_unit := unit()
	pixel_size := size * pixels_per_unit
	clip_frame := render.Clip_Frame {
		clip    = view.clip,
		radii   = view.round,
		opacity = 1,
	}
	origin := device_point(x, y)
	pen_x := origin.x

	shaped := render.shape_plain(font_id, content)
	for glyph in render.shaped_glyphs(shaped) {
		glyph_shows := .Hidden not_in glyph.flags && .Space not_in glyph.flags
		if glyph_shows {
			glyph_x := pen_x + glyph.offset_x * pixel_size
			glyph_y := origin.y - glyph.offset_y * pixel_size
			render.push_glyph(
				int(glyph.font),
				glyph.id,
				pixel_size,
				glyph_x,
				glyph_y,
				color,
				&clip_frame,
				1,
			)
		}
		pen_x += glyph.advance * pixel_size
	}

	return (pen_x - origin.x) / pixels_per_unit
}

text_mid :: proc(
	cx, y: f32,
	content: string,
	size: f32,
	color: Color,
	family := Family.Display,
	weight := Weight.Regular,
) {
	width := measure(content, size, family, weight)
	text(cx - width / 2, y, content, size, color, family, weight)
}
