#+feature dynamic-literals
package design

import "core:fmt"
import "core:math"
import "core:strings"

color_hex :: proc(color: Color) -> string {
	if color.a == 255 {
		return fmt.aprintf("#%02x%02x%02x", color.r, color.g, color.b)
	}

	return fmt.aprintf("#%02x%02x%02x%02x", color.r, color.g, color.b, color.a)
}

// color_css is how the HTML format writes the colour: hex when opaque, rgba() otherwise.
color_css :: proc(color: Color) -> string {
	if color.a == 255 do return color_hex(color)

	rounded_alpha := math.round(f64(color.a) / 255 * 1000) / 1000
	alpha := css_format_float(rounded_alpha)
	return fmt.aprintf("rgba(%d, %d, %d, %s)", color.r, color.g, color.b, alpha)
}

// parse_color reads every common CSS colour form: hex, named colours, rgb(), hsl(), hwb(),
// lab(), lch(), oklab(), oklch() and color(), in legacy comma and modern space syntax, relative
// ones (rgb(from ...)) and color-mix().
parse_color :: proc(value: string) -> (Color, bool) {
	value := trim_lower(value)
	if value == "" do return {}, false

	if hex, ok := cut_prefix(value, "#"); ok {
		return parse_hex(hex)
	}

	if named, ok := named_color(value); ok {
		return named, true
	}

	function_name, args, is_function := css_function(value)
	if !is_function do return {}, false

	if function_name == "color-mix" {
		mixed, mixed_ok := color_mix(args)
		return color_of(mixed), mixed_ok
	}

	if strings.has_prefix(args, "from ") {
		relative, relative_ok := relative_color(function_name, args)
		return color_of(relative), relative_ok
	}

	switch function_name {
	case "lab", "lch", "color":
		converted, converted_ok := color_function(function_name, args)
		return color_of(converted), converted_ok
	}

	channels, alpha, args_ok := color_args(args)
	if !args_ok || len(channels) != 3 {
		return {}, false
	}

	red, green, blue: f64
	switch function_name {
	case "rgb", "rgba":
		rgb: [3]f64
		for part, i in channels {
			number, number_ok := color_number(part, 255)
			if !number_ok do return {}, false

			rgb[i] = number / 255
		}

		red = rgb[0]
		green = rgb[1]
		blue = rgb[2]

	case "hsl", "hsla":
		hue_degrees, hue_ok := hue(channels[0])
		saturation, saturation_ok := color_number(channels[1], 100)
		lightness, lightness_ok := color_number(channels[2], 100)
		if !hue_ok || !saturation_ok || !lightness_ok {
			return {}, false
		}

		red, green, blue = hsl_to_rgb(hue_degrees, saturation / 100, lightness / 100)

	case "hwb":
		hue_degrees, hue_ok := hue(channels[0])
		whiteness, whiteness_ok := color_number(channels[1], 100)
		blackness, blackness_ok := color_number(channels[2], 100)
		if !hue_ok || !whiteness_ok || !blackness_ok {
			return {}, false
		}

		red, green, blue = hwb_to_rgb(hue_degrees, whiteness / 100, blackness / 100)

	case "oklab":
		lightness, lightness_ok := color_number(channels[0], 1)
		a_axis, a_axis_ok := color_number(channels[1], 0.4)
		b_axis, b_axis_ok := color_number(channels[2], 0.4)
		if !lightness_ok || !a_axis_ok || !b_axis_ok {
			return {}, false
		}

		red, green, blue = oklab_to_rgb(lightness, a_axis, b_axis)

	case "oklch":
		lightness, lightness_ok := color_number(channels[0], 1)
		chroma, chroma_ok := color_number(channels[1], 0.4)
		hue_degrees, hue_ok := hue(channels[2])
		if !lightness_ok || !chroma_ok || !hue_ok {
			return {}, false
		}

		hue_radians := hue_degrees * math.PI / 180
		a_axis := chroma * math.cos(hue_radians)
		b_axis := chroma * math.sin(hue_radians)
		red, green, blue = oklab_to_rgb(lightness, a_axis, b_axis)
	case:
		return {}, false
	}

	color := Color{channel(red), channel(green), channel(blue), channel(alpha)}
	return color, true
}

channel :: proc(value: f64) -> u8 {
	if math.is_nan(value) do return 0

	clamped := min(max(value, 0), 1)
	return u8(math.round(clamped * 255))
}

parse_hex :: proc(hex: string) -> (Color, bool) {
	digits := make([]u8, len(hex))
	for i in 0 ..< len(hex) {
		hex_char := hex[i]
		switch hex_char {
		case '0' ..= '9':
			digits[i] = hex_char - '0'
		case 'a' ..= 'f':
			digits[i] = hex_char - 'a' + 10
		case 'A' ..= 'F':
			digits[i] = hex_char - 'A' + 10
		case:
			return {}, false
		}
	}

	switch len(digits) {
	case 3, 4:
		color := Color {
			a = 255,
		}
		color.r = digits[0] * 17
		color.g = digits[1] * 17
		color.b = digits[2] * 17
		if len(digits) == 4 {
			color.a = digits[3] * 17
		}

		return color, true

	case 6, 8:
		color := Color {
			a = 255,
		}
		color.r = digits[0] << 4 | digits[1]
		color.g = digits[2] << 4 | digits[3]
		color.b = digits[4] << 4 | digits[5]
		if len(digits) == 8 {
			color.a = digits[6] << 4 | digits[7]
		}

		return color, true
	}

	return {}, false
}

// color_args splits "1 2 3 / 0.5" or "1, 2, 3, 0.5" into channels and alpha (0..1).
color_args :: proc(args: string) -> ([dynamic]string, f64, bool) {
	parts: [dynamic]string
	alpha_text := "1"

	if strings.contains(args, ",") {
		for part in strings.split(args, ",") {
			append(&parts, strings.trim_space(part))
		}

		if len(parts) == 4 {
			alpha_text = parts[3]
			resize(&parts, 3)
		}
	} else {
		channels_text, after_slash, has_alpha := cut(args, "/")
		append(&parts, ..strings.fields(channels_text, context.temp_allocator))
		if has_alpha do alpha_text = strings.trim_space(after_slash)
	}

	alpha, alpha_ok := color_number(alpha_text, 1)
	if !alpha_ok do return nil, 0, false

	return parts, alpha, true
}

// color_number reads a number or a percentage of full; "none" is 0.
color_number :: proc(text: string, full: f64) -> (f64, bool) {
	if text == "none" do return 0, true

	if percent_text, ok := cut_suffix(text, "%"); ok {
		percent, percent_ok := css_number(percent_text)
		if !percent_ok do return 0, false

		return percent / 100 * full, true
	}

	return css_number(text)
}

go_mod :: proc(x, y: f64) -> f64 {
	return math.mod(x, y)
}

hue :: proc(text: string) -> (f64, bool) {
	if text == "none" do return 0, true

	hue_degrees, is_angle := angle(text)
	if !is_angle {
		number, is_number := css_number(text)
		if !is_number do return 0, false

		hue_degrees = number
	}

	return math.mod(math.mod(hue_degrees, 360) + 360, 360), true
}

// angle reads a CSS angle in degrees.
angle :: proc(text: string) -> (f64, bool) {
	Unit :: struct {
		suffix: string,
		scale:  f64,
	}
	units := [?]Unit{{"deg", 1}, {"grad", 0.9}, {"rad", 180 / math.PI}, {"turn", 360}}

	for unit in units {
		if number_text, ok := cut_suffix(text, unit.suffix); ok {
			number, number_ok := css_number(number_text)
			angle_degrees := number * unit.scale
			if !number_ok || math.is_inf(angle_degrees) {
				return 0, false
			}

			return angle_degrees, true
		}
	}

	if text == "0" do return 0, true

	return 0, false
}

hsl_to_rgb :: proc(h, s, l: f64) -> (f64, f64, f64) {
	hsl_channel :: proc(n, h, s, l: f64) -> f64 {
		k := math.mod(n + h / 30, 12)
		a := s * min(l, 1 - l)
		return l - a * max(-1, min(k - 3, 9 - k, 1))
	}

	return hsl_channel(0, h, s, l), hsl_channel(8, h, s, l), hsl_channel(4, h, s, l)
}

hwb_to_rgb :: proc(h, w, b: f64) -> (f64, f64, f64) {
	if w + b >= 1 {
		gray := w / (w + b)
		return gray, gray, gray
	}

	red, green, blue := hsl_to_rgb(h, 1, 0.5)

	scale_channel :: proc(v, w, b: f64) -> f64 {
		return v * (1 - w - b) + w
	}

	return scale_channel(red, w, b), scale_channel(green, w, b), scale_channel(blue, w, b)
}

oklab_to_rgb :: proc(l, a, b: f64) -> (f64, f64, f64) {
	lp := l + 0.3963377774 * a + 0.2158037573 * b
	mp := l - 0.1055613458 * a - 0.0638541728 * b
	sp := l - 0.0894841775 * a - 1.2914855480 * b

	lc := lp * lp * lp
	mc := mp * mp * mp
	sc := sp * sp * sp

	red := 4.0767416621 * lc - 3.3077115913 * mc + 0.2309699292 * sc
	green := -1.2684380046 * lc + 2.6097574011 * mc - 0.3413193965 * sc
	blue := -0.0041960863 * lc - 0.7034186147 * mc + 1.7076147010 * sc
	return gamma(red), gamma(green), gamma(blue)
}

gamma :: proc(v: f64) -> f64 {
	if v <= 0.0031308 do return 12.92 * v

	return 1.055 * math.pow(v, 1 / 2.4) - 0.055
}

named_color :: proc(name: string) -> (Color, bool) {
	if name == "transparent" do return {}, true

	hex, ok := NAMED_COLORS[name]
	if !ok do return {}, false

	return parse_hex(hex)
}

@(private = "file")
NAMED_COLORS := map[string]string {
	"aliceblue"            = "f0f8ff",
	"antiquewhite"         = "faebd7",
	"aqua"                 = "00ffff",
	"aquamarine"           = "7fffd4",
	"azure"                = "f0ffff",
	"beige"                = "f5f5dc",
	"bisque"               = "ffe4c4",
	"black"                = "000000",
	"blanchedalmond"       = "ffebcd",
	"blue"                 = "0000ff",
	"blueviolet"           = "8a2be2",
	"brown"                = "a52a2a",
	"burlywood"            = "deb887",
	"cadetblue"            = "5f9ea0",
	"chartreuse"           = "7fff00",
	"chocolate"            = "d2691e",
	"coral"                = "ff7f50",
	"cornflowerblue"       = "6495ed",
	"cornsilk"             = "fff8dc",
	"crimson"              = "dc143c",
	"cyan"                 = "00ffff",
	"darkblue"             = "00008b",
	"darkcyan"             = "008b8b",
	"darkgoldenrod"        = "b8860b",
	"darkgray"             = "a9a9a9",
	"darkgreen"            = "006400",
	"darkgrey"             = "a9a9a9",
	"darkkhaki"            = "bdb76b",
	"darkmagenta"          = "8b008b",
	"darkolivegreen"       = "556b2f",
	"darkorange"           = "ff8c00",
	"darkorchid"           = "9932cc",
	"darkred"              = "8b0000",
	"darksalmon"           = "e9967a",
	"darkseagreen"         = "8fbc8f",
	"darkslateblue"        = "483d8b",
	"darkslategray"        = "2f4f4f",
	"darkslategrey"        = "2f4f4f",
	"darkturquoise"        = "00ced1",
	"darkviolet"           = "9400d3",
	"deeppink"             = "ff1493",
	"deepskyblue"          = "00bfff",
	"dimgray"              = "696969",
	"dimgrey"              = "696969",
	"dodgerblue"           = "1e90ff",
	"firebrick"            = "b22222",
	"floralwhite"          = "fffaf0",
	"forestgreen"          = "228b22",
	"fuchsia"              = "ff00ff",
	"gainsboro"            = "dcdcdc",
	"ghostwhite"           = "f8f8ff",
	"gold"                 = "ffd700",
	"goldenrod"            = "daa520",
	"gray"                 = "808080",
	"green"                = "008000",
	"greenyellow"          = "adff2f",
	"grey"                 = "808080",
	"honeydew"             = "f0fff0",
	"hotpink"              = "ff69b4",
	"indianred"            = "cd5c5c",
	"indigo"               = "4b0082",
	"ivory"                = "fffff0",
	"khaki"                = "f0e68c",
	"lavender"             = "e6e6fa",
	"lavenderblush"        = "fff0f5",
	"lawngreen"            = "7cfc00",
	"lemonchiffon"         = "fffacd",
	"lightblue"            = "add8e6",
	"lightcoral"           = "f08080",
	"lightcyan"            = "e0ffff",
	"lightgoldenrodyellow" = "fafad2",
	"lightgray"            = "d3d3d3",
	"lightgreen"           = "90ee90",
	"lightgrey"            = "d3d3d3",
	"lightpink"            = "ffb6c1",
	"lightsalmon"          = "ffa07a",
	"lightseagreen"        = "20b2aa",
	"lightskyblue"         = "87cefa",
	"lightslategray"       = "778899",
	"lightslategrey"       = "778899",
	"lightsteelblue"       = "b0c4de",
	"lightyellow"          = "ffffe0",
	"lime"                 = "00ff00",
	"limegreen"            = "32cd32",
	"linen"                = "faf0e6",
	"magenta"              = "ff00ff",
	"maroon"               = "800000",
	"mediumaquamarine"     = "66cdaa",
	"mediumblue"           = "0000cd",
	"mediumorchid"         = "ba55d3",
	"mediumpurple"         = "9370db",
	"mediumseagreen"       = "3cb371",
	"mediumslateblue"      = "7b68ee",
	"mediumspringgreen"    = "00fa9a",
	"mediumturquoise"      = "48d1cc",
	"mediumvioletred"      = "c71585",
	"midnightblue"         = "191970",
	"mintcream"            = "f5fffa",
	"mistyrose"            = "ffe4e1",
	"moccasin"             = "ffe4b5",
	"navajowhite"          = "ffdead",
	"navy"                 = "000080",
	"oldlace"              = "fdf5e6",
	"olive"                = "808000",
	"olivedrab"            = "6b8e23",
	"orange"               = "ffa500",
	"orangered"            = "ff4500",
	"orchid"               = "da70d6",
	"palegoldenrod"        = "eee8aa",
	"palegreen"            = "98fb98",
	"paleturquoise"        = "afeeee",
	"palevioletred"        = "db7093",
	"papayawhip"           = "ffefd5",
	"peachpuff"            = "ffdab9",
	"peru"                 = "cd853f",
	"pink"                 = "ffc0cb",
	"plum"                 = "dda0dd",
	"powderblue"           = "b0e0e6",
	"purple"               = "800080",
	"rebeccapurple"        = "663399",
	"red"                  = "ff0000",
	"rosybrown"            = "bc8f8f",
	"royalblue"            = "4169e1",
	"saddlebrown"          = "8b4513",
	"salmon"               = "fa8072",
	"sandybrown"           = "f4a460",
	"seagreen"             = "2e8b57",
	"seashell"             = "fff5ee",
	"sienna"               = "a0522d",
	"silver"               = "c0c0c0",
	"skyblue"              = "87ceeb",
	"slateblue"            = "6a5acd",
	"slategray"            = "708090",
	"slategrey"            = "708090",
	"snow"                 = "fffafa",
	"springgreen"          = "00ff7f",
	"steelblue"            = "4682b4",
	"tan"                  = "d2b48c",
	"teal"                 = "008080",
	"thistle"              = "d8bfd8",
	"tomato"               = "ff6347",
	"turquoise"            = "40e0d0",
	"violet"               = "ee82ee",
	"wheat"                = "f5deb3",
	"white"                = "ffffff",
	"whitesmoke"           = "f5f5f5",
	"yellow"               = "ffff00",
	"yellowgreen"          = "9acd32",
}
