package design

import "core:math"
import "core:strconv"
import "core:strings"

// Colour spaces for color-mix(), relative colours (rgb(from var(--x) r g b / 50%)), lab(),
// lch() and color(). Colours travel as sRGB channels 0..1 and alpha; each space converts from
// and to them.

Rgba :: [4]f64

Mix_Space :: enum {
	Srgb,
	Srgb_Linear,
	Display_P3,
	Xyz_D65,
	Xyz_D50,
	Lab,
	Lch,
	Oklab,
	Oklch,
	Hsl,
	Hwb,
}

// The spaces whose third channel is a hue, and which channel holds it.
space_hue :: proc(space: Mix_Space) -> int {
	#partial switch space {
	case .Lch, .Oklch:
		return 2
	case .Hsl, .Hwb:
		return 0
	}
	return -1
}

mix_space :: proc(name: string) -> (Mix_Space, bool) {
	switch name {
	case "srgb":
		return .Srgb, true
	case "srgb-linear":
		return .Srgb_Linear, true
	case "display-p3":
		return .Display_P3, true
	case "xyz", "xyz-d65":
		return .Xyz_D65, true
	case "xyz-d50":
		return .Xyz_D50, true
	case "lab":
		return .Lab, true
	case "lch":
		return .Lch, true
	case "oklab":
		return .Oklab, true
	case "oklch":
		return .Oklch, true
	case "hsl":
		return .Hsl, true
	case "hwb":
		return .Hwb, true
	}
	return .Srgb, false
}

rgba_of :: proc(color: Color) -> Rgba {
	return {f64(color.r) / 255, f64(color.g) / 255, f64(color.b) / 255, f64(color.a) / 255}
}

color_of :: proc(rgba: Rgba) -> Color {
	return {channel(rgba[0]), channel(rgba[1]), channel(rgba[2]), channel(rgba[3])}
}

@(private = "file")
linear :: proc(v: f64) -> f64 {
	magnitude := abs(v)
	if magnitude <= 0.04045 do return v / 12.92
	return math.sign(v) * math.pow((magnitude + 0.055) / 1.055, 2.4)
}

@(private = "file")
unlinear :: proc(v: f64) -> f64 {
	magnitude := abs(v)
	if magnitude <= 0.0031308 do return v * 12.92
	return math.sign(v) * (1.055 * math.pow(magnitude, 1 / 2.4) - 0.055)
}

@(private = "file")
mat_mul :: proc(m: [9]f64, v: [3]f64) -> [3]f64 {
	return {
		m[0] * v[0] + m[1] * v[1] + m[2] * v[2],
		m[3] * v[0] + m[4] * v[1] + m[5] * v[2],
		m[6] * v[0] + m[7] * v[1] + m[8] * v[2],
	}
}

@(private = "file")
SRGB_TO_XYZ :: [9]f64 {
	0.41239079926595934,
	0.357584339383878,
	0.1804807884018343,
	0.21263900587151027,
	0.715168678767756,
	0.07219231536073371,
	0.01933081871559182,
	0.11919477979462598,
	0.9505321522496607,
}
@(private = "file")
XYZ_TO_SRGB :: [9]f64 {
	3.2409699419045226,
	-1.537383177570094,
	-0.4986107602930034,
	-0.9692436362808796,
	1.8759675015077202,
	0.04155505740717559,
	0.05563007969699366,
	-0.20397695888897652,
	1.0569715142428786,
}
@(private = "file")
P3_TO_XYZ :: [9]f64 {
	0.4865709486482162,
	0.26566769316909306,
	0.1982172852343625,
	0.2289745640697488,
	0.6917385218365064,
	0.079286914093745,
	0.0,
	0.04511338185890264,
	1.043944368900976,
}
@(private = "file")
XYZ_TO_P3 :: [9]f64 {
	2.493496911941425,
	-0.9313836179191239,
	-0.40271078445071684,
	-0.8294889695615747,
	1.7626640603183463,
	0.023624685841943577,
	0.03584583024378447,
	-0.07617238926804182,
	0.9568845240076872,
}
@(private = "file")
D65_TO_D50 :: [9]f64 {
	1.0479298208405488,
	0.022946793341019088,
	-0.05019222954313557,
	0.029627815688159344,
	0.990434484573249,
	-0.01707382502938514,
	-0.009243058152591178,
	0.015055144896577895,
	0.7518742899580008,
}
@(private = "file")
D50_TO_D65 :: [9]f64 {
	0.9554734527042182,
	-0.023098536874261423,
	0.0632593086610217,
	-0.028369706963208136,
	1.0099954580058226,
	0.021041398966943008,
	0.012314001688319899,
	-0.020507696433477912,
	1.3303659366080753,
}
@(private = "file")
D50_WHITE :: [3]f64{0.3457 / 0.3585, 1, (1 - 0.3457 - 0.3585) / 0.3585}

@(private = "file")
xyz65_of :: proc(rgb: [3]f64) -> [3]f64 {
	return mat_mul(SRGB_TO_XYZ, {linear(rgb[0]), linear(rgb[1]), linear(rgb[2])})
}

@(private = "file")
rgb_of_xyz65 :: proc(xyz: [3]f64) -> [3]f64 {
	l := mat_mul(XYZ_TO_SRGB, xyz)
	return {unlinear(l[0]), unlinear(l[1]), unlinear(l[2])}
}

@(private = "file")
to_polar :: proc(v: [3]f64) -> [3]f64 {
	hue := math.atan2(v[2], v[1]) * 180 / math.PI
	if hue < 0 do hue += 360
	return {v[0], math.hypot(v[1], v[2]), hue}
}

@(private = "file")
from_polar :: proc(v: [3]f64) -> [3]f64 {
	radians := v[2] * math.PI / 180
	return {v[0], v[1] * math.cos(radians), v[1] * math.sin(radians)}
}

@(private = "file")
rgb_to_hsl :: proc(rgb: [3]f64) -> [3]f64 {
	hi := max(rgb[0], rgb[1], rgb[2])
	lo := min(rgb[0], rgb[1], rgb[2])
	l := (hi + lo) / 2
	d := hi - lo
	h, s: f64
	if d > 0 {
		s = 0 if l == 0 || l == 1 else (hi - l) / min(l, 1 - l)
		switch hi {
		case rgb[0]:
			h = (rgb[1] - rgb[2]) / d + (6 if rgb[1] < rgb[2] else 0)
		case rgb[1]:
			h = (rgb[2] - rgb[0]) / d + 2
		case:
			h = (rgb[0] - rgb[1]) / d + 4
		}
		h *= 60
	}
	return {h, s * 100, l * 100}
}

// into converts sRGB channels into a space, in the units its CSS function takes (hsl's s and
// l 0..100, lab's l 0..100, oklab's l 0..1).
into :: proc(rgb: [3]f64, space: Mix_Space) -> [3]f64 {
	switch space {
	case .Srgb:
		return rgb
	case .Srgb_Linear:
		return {linear(rgb[0]), linear(rgb[1]), linear(rgb[2])}
	case .Display_P3:
		p3 := mat_mul(XYZ_TO_P3, xyz65_of(rgb))
		return {unlinear(p3[0]), unlinear(p3[1]), unlinear(p3[2])}
	case .Xyz_D65:
		return xyz65_of(rgb)
	case .Xyz_D50:
		return mat_mul(D65_TO_D50, xyz65_of(rgb))
	case .Lab, .Lch:
		xyz := mat_mul(D65_TO_D50, xyz65_of(rgb))
		f :: proc(t: f64) -> f64 {
			if t > 216.0 / 24389 do return math.cbrt(t)
			return (24389.0 / 27 * t + 16) / 116
		}
		fx, fy, fz := f(xyz[0] / D50_WHITE[0]), f(xyz[1] / D50_WHITE[1]), f(xyz[2] / D50_WHITE[2])
		lab := [3]f64{116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz)}
		return to_polar(lab) if space == .Lch else lab
	case .Oklab, .Oklch:
		l := [3]f64{linear(rgb[0]), linear(rgb[1]), linear(rgb[2])}
		lms := [3]f64 {
			math.cbrt(0.4122214708 * l[0] + 0.5363325363 * l[1] + 0.0514459929 * l[2]),
			math.cbrt(0.2119034982 * l[0] + 0.6806995451 * l[1] + 0.1073969566 * l[2]),
			math.cbrt(0.0883024619 * l[0] + 0.2817188376 * l[1] + 0.6299787005 * l[2]),
		}
		lab := [3]f64 {
			0.2104542553 * lms[0] + 0.7936177850 * lms[1] - 0.0040720468 * lms[2],
			1.9779984951 * lms[0] - 2.4285922050 * lms[1] + 0.4505937099 * lms[2],
			0.0259040371 * lms[0] + 0.7827717662 * lms[1] - 0.8086757660 * lms[2],
		}
		return to_polar(lab) if space == .Oklch else lab
	case .Hsl:
		return rgb_to_hsl(rgb)
	case .Hwb:
		hsl := rgb_to_hsl(rgb)
		return {hsl[0], min(rgb[0], rgb[1], rgb[2]) * 100, (1 - max(rgb[0], rgb[1], rgb[2])) * 100}
	}
	return rgb
}

// out_of converts a space's channels back to sRGB.
out_of :: proc(v: [3]f64, space: Mix_Space) -> [3]f64 {
	switch space {
	case .Srgb:
		return v
	case .Srgb_Linear:
		return {unlinear(v[0]), unlinear(v[1]), unlinear(v[2])}
	case .Display_P3:
		return rgb_of_xyz65(mat_mul(P3_TO_XYZ, {linear(v[0]), linear(v[1]), linear(v[2])}))
	case .Xyz_D65:
		return rgb_of_xyz65(v)
	case .Xyz_D50:
		return rgb_of_xyz65(mat_mul(D50_TO_D65, v))
	case .Lab, .Lch:
		lab := from_polar(v) if space == .Lch else v
		fy := (lab[0] + 16) / 116
		fx := fy + lab[1] / 500
		fz := fy - lab[2] / 200
		finv :: proc(f: f64) -> f64 {
			if f * f * f > 216.0 / 24389 do return f * f * f
			return (116 * f - 16) / (24389.0 / 27)
		}
		y := finv(fy) if lab[0] > 8 else lab[0] / (24389.0 / 27)
		xyz := [3]f64{finv(fx) * D50_WHITE[0], y * D50_WHITE[1], finv(fz) * D50_WHITE[2]}
		return rgb_of_xyz65(mat_mul(D50_TO_D65, xyz))
	case .Oklab, .Oklch:
		lab := from_polar(v) if space == .Oklch else v
		r, g, b := oklab_to_rgb(lab[0], lab[1], lab[2])
		return {r, g, b}
	case .Hsl:
		r, g, b := hsl_to_rgb(math.mod(math.mod(v[0], 360) + 360, 360), v[1] / 100, v[2] / 100)
		return {r, g, b}
	case .Hwb:
		r, g, b := hwb_to_rgb(math.mod(math.mod(v[0], 360) + 360, 360), v[1] / 100, v[2] / 100)
		return {r, g, b}
	}
	return v
}

// color_mix reads the arguments of color-mix(in SPACE [HUE hue], A [P%], B [P%]).
color_mix :: proc(args: string) -> (Rgba, bool) {
	parts := split_top(args, ',')
	if len(parts) != 3 do return {}, false

	words := strings.fields(lower(parts[0]), context.temp_allocator)
	if len(words) < 2 || words[0] != "in" do return {}, false

	space, space_ok := mix_space(words[1])
	if !space_ok do return {}, false

	hue_method := "shorter"
	if len(words) == 4 && words[3] == "hue" && space_hue(space) >= 0 {
		hue_method = words[2]
	} else if len(words) != 2 {
		return {}, false
	}

	colors: [2]Rgba
	weights: [2]Maybe(f64)
	for i in 0 ..< 2 {
		tokens := split_top(parts[i + 1], ' ')
		found := false
		for token in tokens {
			if percent, is_pct := is_percent(token); is_pct {
				if percent < 0 || percent > 100 do return {}, false
				weights[i] = percent / 100
				continue
			}

			color, is_color := parse_color(token)
			if !is_color || found do return {}, false
			colors[i] = rgba_of(color)
			found = true
		}
		if !found do return {}, false
	}

	p1, has_p1 := weights[0].?
	p2, has_p2 := weights[1].?
	switch {
	case !has_p1 && !has_p2:
		p1, p2 = 0.5, 0.5
	case !has_p1:
		p1 = 1 - p2
	case !has_p2:
		p2 = 1 - p1
	}

	total := p1 + p2
	if total <= 0 do return {}, false

	alpha_scale := min(total, 1)
	p1 /= total
	p2 /= total

	a := into({colors[0][0], colors[0][1], colors[0][2]}, space)
	b := into({colors[1][0], colors[1][1], colors[1][2]}, space)
	alpha_a, alpha_b := colors[0][3], colors[1][3]
	hue_at := space_hue(space)
	if hue_at >= 0 {
		chroma_at := 1 if hue_at == 2 else -1
		// A grey has no hue: it takes the other colour's.
		if chroma_at >= 0 {
			if a[chroma_at] < 1e-6 do a[hue_at] = b[hue_at]
			if b[chroma_at] < 1e-6 do b[hue_at] = a[hue_at]
		} else {
			if a[1] < 1e-6 do a[hue_at] = b[hue_at]
			if b[1] < 1e-6 do b[hue_at] = a[hue_at]
		}
		delta := b[hue_at] - a[hue_at]
		switch hue_method {
		case "shorter":
			if delta > 180 do a[hue_at] += 360
			if delta < -180 do b[hue_at] += 360
		case "longer":
			if 0 < delta && delta < 180 do a[hue_at] += 360
			if -180 < delta && delta <= 0 do b[hue_at] += 360
		case "increasing":
			if delta < 0 do b[hue_at] += 360
		case "decreasing":
			if delta > 0 do a[hue_at] += 360
		case:
			return {}, false
		}
	}

	alpha := alpha_a * p1 + alpha_b * p2
	mixed: [3]f64
	for i in 0 ..< 3 {
		if i == hue_at {
			mixed[i] = a[i] * p1 + b[i] * p2
		} else if alpha > 0 {
			mixed[i] = (a[i] * alpha_a * p1 + b[i] * alpha_b * p2) / alpha
		}
	}

	rgb := out_of(mixed, space)
	return {rgb[0], rgb[1], rgb[2], alpha * alpha_scale}, true
}

// relative_color reads FUNCTION(from COLOR c1 c2 c3 [/ alpha]), whose channels may name the
// origin colour's (r g b, h s l, l c h...) and calc() them.
relative_color :: proc(function_name, args: string) -> (Rgba, bool) {
	space: Mix_Space
	names: [3]string
	scale := [3]f64{1, 1, 1}
	rest := strings.trim_space(args[len("from"):])

	switch function_name {
	case "rgb", "rgba":
		space = .Srgb
		names = {"r", "g", "b"}
		scale = {255, 255, 255}
	case "hsl", "hsla":
		space = .Hsl
		names = {"h", "s", "l"}
	case "hwb":
		space = .Hwb
		names = {"h", "w", "b"}
	case "lab":
		space = .Lab
		names = {"l", "a", "b"}
	case "lch":
		space = .Lch
		names = {"l", "c", "h"}
	case "oklab":
		space = .Oklab
		names = {"l", "a", "b"}
	case "oklch":
		space = .Oklch
		names = {"l", "c", "h"}
	case "color":
	case:
		return {}, false
	}

	spaced, _ := strings.replace_all(rest, "/", " / ", context.temp_allocator)
	tokens := split_top(spaced, ' ')[:]
	if len(tokens) < 4 do return {}, false

	origin, origin_ok := parse_color(tokens[0])
	if !origin_ok do return {}, false

	tokens = tokens[1:]
	if function_name == "color" {
		name := lower(tokens[0])
		color_space, color_space_ok := mix_space(name)
		if !color_space_ok || space_hue(color_space) >= 0 do return {}, false
		#partial switch color_space {
		case .Lab, .Oklab:
			return {}, false
		}
		space = color_space
		switch color_space {
		case .Xyz_D50, .Xyz_D65:
			names = {"x", "y", "z"}
		case .Srgb, .Srgb_Linear, .Display_P3, .Lab, .Lch, .Oklab, .Oklch, .Hsl, .Hwb:
			names = {"r", "g", "b"}
		}
		tokens = tokens[1:]
	}

	alpha_text := "alpha"
	channel_tokens := tokens
	if len(tokens) == 5 && tokens[3] == "/" {
		alpha_text = tokens[4]
		channel_tokens = tokens[:3]
	} else if len(tokens) != 3 {
		return {}, false
	}

	origin_rgba := rgba_of(origin)
	values := into({origin_rgba[0], origin_rgba[1], origin_rgba[2]}, space)
	vars: [4]Channel_Var
	for name, i in names {
		vars[i] = {name, values[i] * scale[i]}
	}
	vars[3] = {"alpha", origin_rgba[3]}

	out: [3]f64
	for token, i in channel_tokens {
		value, ok := channel_value(token, vars[:], space, i)
		if !ok do return {}, false
		out[i] = value / scale[i]
	}

	alpha, alpha_ok := channel_value(alpha_text, vars[:], space, 3)
	if !alpha_ok do return {}, false

	rgb := out_of(out, space)
	return {rgb[0], rgb[1], rgb[2], min(max(alpha, 0), 1)}, true
}

Channel_Var :: struct {
	name:  string,
	value: f64,
}

// channel_value reads one channel of a relative colour: a channel name, a number, a
// percentage of the channel's range, an angle for a hue, none, or calc() of those.
channel_value :: proc(
	token: string,
	vars: []Channel_Var,
	space: Mix_Space,
	index: int,
) -> (
	f64,
	bool,
) {
	text := lower(strings.trim_space(token))
	if text == "none" do return 0, true

	for v in vars {
		if v.name == text do return v.value, true
	}

	if percent, ok := is_percent(text); ok {
		return percent / 100 * channel_range(space, index), true
	}

	if index == space_hue(space) {
		if degrees, is_angle := angle(text); is_angle do return degrees, true
	}

	if number, ok := css_number(text); ok do return number, true

	name, args, is_function := css_function(text)
	if !is_function || name != "calc" do return 0, false

	parser := Channel_Parser {
		text  = args,
		vars  = vars,
		space = space,
		index = index,
	}
	value, ok := channel_sum(&parser)
	channel_skip(&parser)
	return value, ok && parser.at == len(parser.text)
}

// The value 100% stands for in a channel of a space's CSS function.
channel_range :: proc(space: Mix_Space, index: int) -> f64 {
	if index == 3 do return 1

	switch space {
	case .Srgb:
		return 255
	case .Hsl, .Hwb:
		return 100
	case .Lab:
		ranges := [3]f64{100, 125, 125}
		return ranges[index]
	case .Lch:
		ranges := [3]f64{100, 150, 1}
		return ranges[index]
	case .Oklab:
		ranges := [3]f64{1, 0.4, 0.4}
		return ranges[index]
	case .Oklch:
		ranges := [3]f64{1, 0.4, 1}
		return ranges[index]
	case .Srgb_Linear, .Display_P3, .Xyz_D50, .Xyz_D65:
	}
	return 1
}

@(private = "file")
Channel_Parser :: struct {
	text:  string,
	at:    int,
	vars:  []Channel_Var,
	space: Mix_Space,
	index: int,
}

@(private = "file")
channel_skip :: proc(parser: ^Channel_Parser) {
	for parser.at < len(parser.text) && parser.text[parser.at] == ' ' do parser.at += 1
}

@(private = "file")
channel_sum :: proc(parser: ^Channel_Parser) -> (value: f64, ok: bool) {
	value = channel_product(parser) or_return
	for {
		channel_skip(parser)
		if parser.at >= len(parser.text) do return value, true

		op := parser.text[parser.at]
		if op != '+' && op != '-' do return value, true

		parser.at += 1
		right := channel_product(parser) or_return
		value = value + right if op == '+' else value - right
	}
}

@(private = "file")
channel_product :: proc(parser: ^Channel_Parser) -> (value: f64, ok: bool) {
	value = channel_factor(parser) or_return
	for {
		channel_skip(parser)
		if parser.at >= len(parser.text) do return value, true

		op := parser.text[parser.at]
		if op != '*' && op != '/' do return value, true

		parser.at += 1
		right := channel_factor(parser) or_return
		if op == '/' && right == 0 do return 0, false
		value = value * right if op == '*' else value / right
	}
}

@(private = "file")
channel_factor :: proc(parser: ^Channel_Parser) -> (value: f64, ok: bool) {
	channel_skip(parser)
	if parser.at >= len(parser.text) do return 0, false

	if parser.text[parser.at] == '(' {
		parser.at += 1
		value = channel_sum(parser) or_return
		channel_skip(parser)
		if parser.at >= len(parser.text) || parser.text[parser.at] != ')' do return 0, false
		parser.at += 1
		return value, true
	}

	if parser.text[parser.at] == '-' {
		parser.at += 1
		value = channel_factor(parser) or_return
		return -value, true
	}

	start := parser.at
	for parser.at < len(parser.text) {
		c := parser.text[parser.at]
		is_word :=
			c == '.' || c == '%' || c == '-' || ('0' <= c && c <= '9') || ('a' <= c && c <= 'z')
		if !is_word do break
		if c == '-' && parser.at > start {
			previous := parser.text[parser.at - 1]
			if previous != 'e' do break
		}
		parser.at += 1
	}
	if parser.at == start do return 0, false

	word := parser.text[start:parser.at]
	for v in parser.vars {
		if v.name == word do return v.value, true
	}
	if number, ok := strconv.parse_f64(word); ok do return number, true

	return channel_value(word, parser.vars, parser.space, parser.index)
}

// color_function reads lab(), lch() and color(SPACE r g b [/ a]).
color_function :: proc(function_name, args: string) -> (Rgba, bool) {
	space: Mix_Space
	rest := args
	switch function_name {
	case "lab":
		space = .Lab
	case "lch":
		space = .Lch
	case "color":
		words := strings.fields(args, context.temp_allocator)
		if len(words) == 0 do return {}, false
		color_space, ok := mix_space(lower(words[0]))
		if !ok || space_hue(color_space) >= 0 do return {}, false
		#partial switch color_space {
		case .Lab, .Oklab:
			return {}, false
		}
		space = color_space
		rest = strings.trim_space(args[len(words[0]):])
	case:
		return {}, false
	}

	channels, alpha, ok := color_args(rest)
	if !ok || len(channels) != 3 do return {}, false

	values: [3]f64
	for text, i in channels {
		value, value_ok := channel_value(text, nil, space, i)
		if !value_ok do return {}, false
		values[i] = value
	}

	rgb := out_of(values, space)
	return {rgb[0], rgb[1], rgb[2], alpha}, true
}
