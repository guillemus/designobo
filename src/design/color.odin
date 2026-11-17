#+feature dynamic-literals
package design

import "core:fmt"
import "core:math"
import "core:strings"

color_hex :: proc(c: Color) -> string {
	if c.a == 255 do return fmt.aprintf("#%02x%02x%02x", c.r, c.g, c.b)
	return fmt.aprintf("#%02x%02x%02x%02x", c.r, c.g, c.b, c.a)
}

// color_css is how the HTML format writes the colour: hex when opaque, rgba() otherwise.
color_css :: proc(c: Color) -> string {
	if c.a == 255 do return color_hex(c)
	alpha := css_format_float(math.round(f64(c.a) / 255 * 1000) / 1000)
	return fmt.aprintf("rgba(%d, %d, %d, %s)", c.r, c.g, c.b, alpha)
}

// parse_color reads every common CSS colour form: hex, named colours, rgb(), hsl(), hwb(),
// oklab() and oklch(), in legacy comma and modern space syntax.
parse_color :: proc(value: string) -> (Color, bool) {
	value := lower(strings.trim_space(value))
	if value == "" do return {}, false
	if hex, ok := cut_prefix(value, "#"); ok do return parse_hex(hex)
	if named, ok := named_color(value); ok do return named, true

	name, args, ok := css_function(value)
	if !ok do return {}, false
	channels, alpha, ok2 := color_args(args)
	if !ok2 || len(channels) != 3 do return {}, false

	r, g, b: f64
	switch name {
	case "rgb", "rgba":
		v: [3]f64
		for part, i in channels {
			n, nok := color_number(part, 255)
			if !nok do return {}, false
			v[i] = n / 255
		}
		r, g, b = v[0], v[1], v[2]

	case "hsl", "hsla":
		h, ok_h := hue(channels[0])
		s, ok_s := color_number(channels[1], 100)
		l, ok_l := color_number(channels[2], 100)
		if !ok_h || !ok_s || !ok_l do return {}, false
		r, g, b = hsl_to_rgb(h, s / 100, l / 100)

	case "hwb":
		h, ok_h := hue(channels[0])
		w, ok_w := color_number(channels[1], 100)
		bl, ok_b := color_number(channels[2], 100)
		if !ok_h || !ok_w || !ok_b do return {}, false
		r, g, b = hwb_to_rgb(h, w / 100, bl / 100)

	case "oklab":
		l, ok_l := color_number(channels[0], 1)
		a, ok_a := color_number(channels[1], 0.4)
		bb, ok_b := color_number(channels[2], 0.4)
		if !ok_l || !ok_a || !ok_b do return {}, false
		r, g, b = oklab_to_rgb(l, a, bb)

	case "oklch":
		l, ok_l := color_number(channels[0], 1)
		c, ok_c := color_number(channels[1], 0.4)
		h, ok_h := hue(channels[2])
		if !ok_l || !ok_c || !ok_h do return {}, false
		rad := h * math.PI / 180
		r, g, b = oklab_to_rgb(l, c * math.cos(rad), c * math.sin(rad))
	case:
		return {}, false
	}

	return Color{channel(r), channel(g), channel(b), channel(alpha)}, true
}

channel :: proc(v: f64) -> u8 {
	if math.is_nan(v) do return 0
	return u8(math.round(min(max(v, 0), 1) * 255))
}

parse_hex :: proc(hex: string) -> (Color, bool) {
	digits := make([]u8, len(hex))
	for i in 0 ..< len(hex) {
		c := hex[i]
		switch c {
		case '0' ..= '9':
			digits[i] = c - '0'
		case 'a' ..= 'f':
			digits[i] = c - 'a' + 10
		case 'A' ..= 'F':
			digits[i] = c - 'A' + 10
		case:
			return {}, false
		}
	}

	switch len(digits) {
	case 3, 4:
		c := Color {
			a = 255,
		}
		c.r, c.g, c.b = digits[0] * 17, digits[1] * 17, digits[2] * 17
		if len(digits) == 4 do c.a = digits[3] * 17
		return c, true

	case 6, 8:
		c := Color {
			a = 255,
		}
		c.r, c.g, c.b = digits[0] << 4 | digits[1], digits[2] << 4 | digits[3], digits[4] << 4 | digits[5]
		if len(digits) == 8 do c.a = digits[6] << 4 | digits[7]
		return c, true
	}
	return {}, false
}

// color_args splits "1 2 3 / 0.5" or "1, 2, 3, 0.5" into channels and alpha (0..1).
color_args :: proc(args: string) -> ([dynamic]string, f64, bool) {
	parts: [dynamic]string
	alpha := "1"

	if strings.contains(args, ",") {
		for part in strings.split(args, ",") do append(&parts, strings.trim_space(part))
		if len(parts) == 4 {
			alpha = parts[3]
			resize(&parts, 3)
		}
	} else {
		main, a, has_alpha := cut(args, "/")
		append(&parts, ..strings.fields(main, context.temp_allocator))
		if has_alpha do alpha = strings.trim_space(a)
	}

	a, ok := color_number(alpha, 1)
	if !ok do return nil, 0, false
	return parts, a, true
}

// color_number reads a number or a percentage of full; "none" is 0.
color_number :: proc(s: string, full: f64) -> (f64, bool) {
	if s == "none" do return 0, true

	if pct, ok := cut_suffix(s, "%"); ok {
		v, vok := css_number(pct)
		if !vok do return 0, false
		return v / 100 * full, true
	}

	return css_number(s)
}

go_mod :: proc(x, y: f64) -> f64 {
	return math.mod(x, y)
}

hue :: proc(s: string) -> (f64, bool) {
	if s == "none" do return 0, true
	v, ok := angle(s)
	if !ok {
		number, is_number := css_number(s)
		if !is_number do return 0, false
		v = number
	}

	return math.mod(math.mod(v, 360) + 360, 360), true
}

// angle reads a CSS angle in degrees.
angle :: proc(s: string) -> (f64, bool) {
	Unit :: struct {
		suffix: string,
		scale:  f64,
	}
	units := [?]Unit{{"deg", 1}, {"grad", 0.9}, {"rad", 180 / math.PI}, {"turn", 360}}

	for unit in units {
		if number, ok := cut_suffix(s, unit.suffix); ok {
			v, vok := css_number(number)
			if !vok || math.is_inf(v * unit.scale) do return 0, false
			return v * unit.scale, true
		}
	}

	if s == "0" do return 0, true
	return 0, false
}

hsl_to_rgb :: proc(h, s, l: f64) -> (f64, f64, f64) {
	f :: proc(n, h, s, l: f64) -> f64 {
		k := math.mod(n + h / 30, 12)
		a := s * min(l, 1 - l)
		return l - a * max(-1, min(k - 3, 9 - k, 1))
	}
	return f(0, h, s, l), f(8, h, s, l), f(4, h, s, l)
}

hwb_to_rgb :: proc(h, w, b: f64) -> (f64, f64, f64) {
	if w + b >= 1 {
		gray := w / (w + b)
		return gray, gray, gray
	}
	r, g, bl := hsl_to_rgb(h, 1, 0.5)
	scale :: proc(v, w, b: f64) -> f64 {return v * (1 - w - b) + w}
	return scale(r, w, b), scale(g, w, b), scale(bl, w, b)
}

oklab_to_rgb :: proc(l, a, b: f64) -> (f64, f64, f64) {
	lp := l + 0.3963377774 * a + 0.2158037573 * b
	mp := l - 0.1055613458 * a - 0.0638541728 * b
	sp := l - 0.0894841775 * a - 1.2914855480 * b
	lc, mc, sc := lp * lp * lp, mp * mp * mp, sp * sp * sp

	r := 4.0767416621 * lc - 3.3077115913 * mc + 0.2309699292 * sc
	g := -1.2684380046 * lc + 2.6097574011 * mc - 0.3413193965 * sc
	bl := -0.0041960863 * lc - 0.7034186147 * mc + 1.7076147010 * sc
	return gamma(r), gamma(g), gamma(bl)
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
