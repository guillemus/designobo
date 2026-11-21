package design

import "core:math"
import "core:strings"

// transform_decl reads transform, translate, rotate, scale and transform-origin.
transform_decl :: proc(computer: ^Computer, decl: Decl) -> bool {
	style := computer.style
	value := keyword(decl)
	switch decl.prop {
	case "transform":
		if value == "none" {
			style.transform = nil
			return true
		}

		functions := transform_fns(computer, decl) or_return
		style.transform = functions

	case "translate":
		if value == "none" {
			style.translate = nil
			return true
		}

		parts := split_top(value, ' ')
		translate, ok := translate_fn(computer, parts[:], 3)
		if !ok {
			warn_unsupported(computer, decl, "use one or two lengths, such as 0 -2px or -50% -50%")
			return false
		}
		style.translate = translate

	case "rotate":
		if value == "none" {
			style.rotate = nil
			return true
		}

		rotation, ok := degrees(strings.trim_prefix(value, "z "))
		if !ok {
			warn_unsupported(computer, decl, "use an angle around z, such as 45deg")
			return false
		}
		style.rotate = Transform_Fn {
			kind = .Rotate,
			x = Length{value = rotation},
		}

	case "scale":
		if value == "none" {
			style.scale = nil
			return true
		}

		parts := split_top(value, ' ')
		scale, ok := scale_fn(parts[:], 3)
		if !ok {
			warn_unsupported(computer, decl, "use one or two positive numbers, such as 0.98")
			return false
		}
		style.scale = scale

	case "transform-origin":
		origin, ok := transform_origin(computer, value)
		if !ok {
			warn_unsupported(computer, decl, "use keywords, lengths or percentages, such as top left or 0 50%")
			return false
		}
		style.origin = origin
	}

	return true
}

// transform_fns reads a CSS transform list. Functions with no visible effect in 2D, such as
// translateZ(0), are dropped; ones the renderer cannot draw are reported and dropped, keeping
// the rest.
transform_fns :: proc(computer: ^Computer, decl: Decl) -> ([dynamic]Transform_Fn, bool) {
	functions: [dynamic]Transform_Fn
	for part in split_top(keyword(decl), ' ') {
		name, args, ok := css_function(part)
		if !ok {
			warn_unsupported(
				computer,
				decl,
				"use translate(), rotate(), scale() and skew(), such as translate(-50%, -50%)",
			)
			return nil, false
		}
		values := split_top(args, ',')[:]

		function: Transform_Fn
		switch name {
		case "translate", "translatex", "translatey", "translate3d":
			arity := 2
			switch name {
			case "translatex", "translatey":
				arity = 1
			case "translate3d":
				arity = 3
			}

			function, ok = translate_fn(computer, values, arity)
			switch name {
			case "translatey":
				function.y = function.x
				function.x = Length{}
			case "translate3d":
				ok = ok && len(values) == 3
			}

		case "scale", "scalex", "scaley", "scale3d":
			arity := 2
			switch name {
			case "scalex", "scaley":
				arity = 1
			case "scale3d":
				arity = 3
			}

			function, ok = scale_fn(values, arity)
			switch name {
			case "scalex":
				function.y = Length {
					value = 1,
				}
			case "scaley":
				function.y = function.x
				function.x = Length {
					value = 1,
				}
			case "scale3d":
				ok = ok && len(values) == 3
			}

		case "rotate", "rotatez":
			function.kind = .Rotate
			ok = len(values) == 1
			if ok {
				function.x.value, ok = degrees(values[0])
			}

		case "skew", "skewx", "skewy":
			function, ok = skew_fn(values, name)

		case "translatez", "scalez":
			continue

		case:
			if identity_fn(values) {
				continue
			}

			problem := strings.concatenate({name, "() is not supported"})
			if strings.has_prefix(name, "rotate") || name == "perspective" {
				problem = "3D transforms are not supported"
			}
			warn(computer.scope, decl.prop, part, problem, "use translate(), rotate(), scale() and skew()")
			continue
		}

		if !ok {
			warn_unsupported(
				computer,
				decl,
				"use translate() with lengths or percentages, scale() with positive numbers and rotate() or skew() with angles",
			)
			return nil, false
		}

		append(&functions, function)
	}

	return functions, true
}

// identity_fn reports a 3D rotation or a matrix of zeros, which agents write to reset a
// transform.
identity_fn :: proc(args: []string) -> bool {
	for arg in args {
		unitless := arg
		for unit in ([]string{"deg", "grad", "rad", "turn"}) {
			unitless = strings.trim_suffix(unitless, unit)
		}

		number, ok := css_number(unitless)
		if !ok || number != 0 {
			return false
		}
	}

	return len(args) > 0
}

// translate_fn reads up to arity lengths, x then y; a third (z) has no 2D effect.
translate_fn :: proc(computer: ^Computer, values: []string, arity: int) -> (Transform_Fn, bool) {
	if len(values) == 0 || len(values) > arity {
		return {}, false
	}

	translate := Transform_Fn {
		kind = .Translate,
	}

	axis_count := min(len(values), 2)
	for value, i in values[:axis_count] {
		length, ok := translate_length(computer, value)
		if !ok {
			return {}, false
		}

		if i == 0 {
			translate.x = length
		} else {
			translate.y = length
		}
	}

	return translate, true
}

translate_length :: proc(computer: ^Computer, value: string) -> (Length, bool) {
	if percent, ok := is_percent(value); ok {
		return Length{round2(percent), true}, in_range(percent)
	}

	px, ok := lengths_px(computer.font, value)
	return Length{value = px}, ok
}

// scale_fn reads up to arity factors, numbers or percentages; one scales both axes. Negative
// factors (mirroring) are not supported.
scale_fn :: proc(values: []string, arity: int) -> (Transform_Fn, bool) {
	MAX_SCALE_FACTOR :: 1000

	if len(values) == 0 || len(values) > arity {
		return {}, false
	}
	factors: [2]f64

	axis_count := min(len(values), 2)
	for value, i in values[:axis_count] {
		factor, ok := css_number(value)
		if percent, has_percent := is_percent(value); has_percent {
			factor = percent / 100
			ok = true
		}

		out_of_range := factor < 0 || factor > MAX_SCALE_FACTOR
		if !ok || out_of_range {
			return {}, false
		}
		factors[i] = round4(factor)
	}

	if len(values) == 1 {
		factors[1] = factors[0]
	}

	scale := Transform_Fn{.Scale, Length{value = factors[0]}, Length{value = factors[1]}}
	return scale, true
}

// degrees reads a transform angle.
degrees :: proc(value: string) -> (f64, bool) {
	trimmed := lower(strings.trim_space(value))
	rotation, ok := angle(trimmed)

	return round4(rotation), ok && in_range(rotation)
}

// skew_fn reads skew(x[, y]), skewX(x) or skewY(y). Angles near 90deg, an infinite skew, are
// rejected.
skew_fn :: proc(values: []string, name: string) -> (Transform_Fn, bool) {
	MAX_SKEW_DEGREES :: 89

	no_values := len(values) == 0
	too_many_values := len(values) > 2
	one_axis_needs_one_value := name != "skew" && len(values) != 1
	if no_values || too_many_values || one_axis_needs_one_value {
		return {}, false
	}
	skew_degrees: [2]f64

	for value, i in values {
		skew, ok := degrees(value)
		if !ok || abs(math.remainder(skew, 180)) > MAX_SKEW_DEGREES {
			return {}, false
		}
		skew_degrees[i] = skew
	}

	if name == "skewy" {
		skew_degrees[1] = skew_degrees[0]
		skew_degrees[0] = 0
	}

	skew := Transform_Fn{.Skew, Length{value = skew_degrees[0]}, Length{value = skew_degrees[1]}}
	return skew, true
}

// transform_origin reads one to three values (z is ignored), keywords in either order.
transform_origin :: proc(computer: ^Computer, value: string) -> (Origin, bool) {
	words := strings.fields(value)[:]
	if len(words) == 0 || len(words) > 3 {
		return {}, false
	}
	words = words[:min(len(words), 2)]

	center := Length{50, true}
	origin := Origin{center, center}

	read_origin_word :: proc(computer: ^Computer, word: string) -> (Length, int, bool) {
		switch word {
		case "left":
			return Length{percent = true}, 0, true
		case "top":
			return Length{percent = true}, 1, true
		case "right":
			return Length{100, true}, 0, true
		case "bottom":
			return Length{100, true}, 1, true
		case "center":
			return Length{50, true}, -1, true
		}

		length, ok := translate_length(computer, word)
		return length, -1, ok
	}

	first, first_axis, first_ok := read_origin_word(computer, words[0])
	if !first_ok {
		return {}, false
	}

	if len(words) == 1 {
		first_index := max(first_axis, 0)
		origin[first_index] = first
		return origin, true
	}

	second, second_axis, second_ok := read_origin_word(computer, words[1])
	same_axis := first_axis >= 0 && first_axis == second_axis
	if !second_ok || same_axis {
		return {}, false
	}

	if first_axis == 1 || second_axis == 0 {
		return Origin{second, first}, true
	}

	return Origin{first, second}, true
}

// style_transforms is the node's transform list: the translate, rotate and scale properties
// apply before transform, in that order, as in CSS.
style_transforms :: proc(style: ^Style) -> [dynamic]Transform_Fn {
	functions: [dynamic]Transform_Fn
	for prop in ([]Maybe(Transform_Fn){style.translate, style.rotate, style.scale}) {
		if function, ok := prop.?; ok {
			append(&functions, function)
		}
	}

	append(&functions, ..style.transform[:])

	return functions
}

transform_css :: proc(functions: []Transform_Fn) -> string {
	parts := make([]string, len(functions))
	for function, i in functions {
		switch function.kind {
		case .Translate:
			switch {
			case function.y.value == 0:
				parts[i] = strings.concatenate({"translateX(", length_css(function.x), ")"})
			case function.x.value == 0:
				parts[i] = strings.concatenate({"translateY(", length_css(function.y), ")"})
			case:
				parts[i] = strings.concatenate(
					{"translate(", length_css(function.x), ", ", length_css(function.y), ")"},
				)
			}

		case .Scale:
			parts[i] = strings.concatenate({"scale(", factor_css(function.x.value), ")"})
			if function.x != function.y {
				x_factor := factor_css(function.x.value)
				y_factor := factor_css(function.y.value)
				parts[i] = strings.concatenate({"scale(", x_factor, ", ", y_factor, ")"})
			}

		case .Rotate:
			parts[i] = strings.concatenate({"rotate(", factor_css(function.x.value), "deg)"})

		case .Skew:
			switch {
			case function.y.value == 0:
				parts[i] = strings.concatenate({"skewX(", factor_css(function.x.value), "deg)"})
			case function.x.value == 0:
				parts[i] = strings.concatenate({"skewY(", factor_css(function.y.value), "deg)"})
			case:
				x_skew := factor_css(function.x.value)
				y_skew := factor_css(function.y.value)
				parts[i] = strings.concatenate({"skew(", x_skew, "deg, ", y_skew, "deg)"})
			}
		}
	}

	return strings.join(parts, " ")
}

origin_css :: proc(origin: Origin) -> string {
	return strings.concatenate({length_css(origin[0]), " ", length_css(origin[1])})
}

length_css :: proc(length: Length) -> string {
	if length.percent {
		return strings.concatenate({css_format_number(length.value), "%"})
	}

	return css_px(length.value)
}

factor_css :: proc(factor: f64) -> string {
	return css_format_float(round4(factor))
}
