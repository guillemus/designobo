package design

import "core:math"
import "core:strings"

// transform_decl reads transform, translate, rotate, scale, transform-origin and the 3D
// properties: perspective, perspective-origin, backface-visibility and transform-style.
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
		style.translate = nil
		if value == "none" do return true

		parts := split_top(value, ' ')
		translate, depth, ok := translate_fn(computer, parts[:], 3)
		if !ok || depth.percent {
			warn_unsupported(
				computer,
				decl,
				"use one to three lengths, such as 0 -2px or -50% -50%",
			)
			return false
		}
		if translate.x.value != 0 || translate.y.value != 0 {
			append(&style.translate, translate)
		}
		if depth.value != 0 {
			append(&style.translate, Transform_Fn{kind = .Translate_Z, x = depth})
		}

	case "rotate":
		style.rotate = nil
		if value == "none" do return true

		// An angle, or an axis (x, y, z or three numbers) and then an angle.
		words := strings.fields(value)
		axis := [3]f64{0, 0, 1}
		ok := true
		switch len(words) {
		case 1:
		case 2:
			switch words[0] {
			case "x":
				axis = {1, 0, 0}
			case "y":
				axis = {0, 1, 0}
			case "z":
			case:
				ok = false
			}
		case 4:
			for i in 0 ..< 3 {
				if !ok do break
				axis[i], ok = css_number(words[i])
			}
		case:
			ok = false
		}

		rotation: f64
		if ok do rotation, ok = degrees(words[len(words) - 1])
		if !ok {
			warn_unsupported(
				computer,
				decl,
				"use an angle, such as 45deg, or an axis and an angle",
			)
			return false
		}
		if function, kept := rotate_fn(axis, rotation); kept {
			append(&style.rotate, function)
		}

	case "scale":
		style.scale = nil
		if value == "none" do return true

		parts := split_top(value, ' ')
		scale, depth, ok := scale_fn(parts[:], 3)
		if !ok {
			warn_unsupported(computer, decl, "use one to three positive numbers, such as 0.98")
			return false
		}
		append(&style.scale, scale)
		if depth != 1 {
			append(&style.scale, Transform_Fn{kind = .Scale_Z, x = Length{value = depth}})
		}

	case "transform-origin":
		origin, ok := transform_origin(computer, value)
		if !ok {
			warn_unsupported(
				computer,
				decl,
				"use keywords, lengths or percentages, such as top left or 0 50%",
			)
			return false
		}
		style.origin = origin

	case "perspective":
		if value == "none" {
			style.perspective = 0
			return true
		}

		// Below 1px CSS draws as at 1px.
		px, ok := lengths_px(computer.font, value)
		if !ok || px < 0 {
			warn_unsupported(computer, decl, "use a length, such as 800px")
			return false
		}
		style.perspective = max(round2(px), 1)

	case "perspective-origin":
		origin, ok := transform_origin(computer, value)
		if !ok {
			warn_unsupported(
				computer,
				decl,
				"use keywords, lengths or percentages, such as 50% 50%",
			)
			return false
		}
		style.perspective_origin = origin

	case "backface-visibility":
		switch value {
		case "visible", "hidden":
			style.backface_hidden = value == "hidden"
		case:
			warn_unsupported(computer, decl, "use visible or hidden")
			return false
		}

	case "transform-style":
		switch value {
		case "flat":
		case "preserve-3d":
			warn(
				computer.scope,
				decl.prop,
				decl.value,
				"children are flattened into the parent's plane",
				"",
			)
		case:
			warn_unsupported(computer, decl, "use flat")
			return false
		}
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

			depth: Length
			function, depth, ok = translate_fn(computer, values, arity)
			switch name {
			case "translatey":
				function.y = function.x
				function.x = Length{}
			case "translate3d":
				ok = ok && len(values) == 3 && !depth.percent
				if !ok do break

				if function.x.value != 0 || function.y.value != 0 {
					append(&functions, function)
				}
				if depth.value != 0 {
					append(&functions, Transform_Fn{kind = .Translate_Z, x = depth})
				}
				continue
			}

		case "scale", "scalex", "scaley", "scale3d":
			arity := 2
			switch name {
			case "scalex", "scaley":
				arity = 1
			case "scale3d":
				arity = 3
			}

			depth: f64
			function, depth, ok = scale_fn(values, arity)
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
				if !ok do break

				append(&functions, function)
				if depth != 1 {
					append(&functions, Transform_Fn{kind = .Scale_Z, x = Length{value = depth}})
				}
				continue
			}

		case "scalez":
			function, _, ok = scale_fn(values, 1)
			if ok && function.x.value == 1 do continue

			function.kind = .Scale_Z
			function.y = {}

		case "translatez":
			length, length_ok := translate_length(computer, strings.trim_space(args))
			ok = length_ok && !length.percent && len(values) == 1
			if ok && length.value == 0 do continue

			function = Transform_Fn {
				kind = .Translate_Z,
				x    = length,
			}

		case "rotate", "rotatez", "rotatex", "rotatey", "rotate3d":
			axis := [3]f64{0, 0, 1}
			switch name {
			case "rotatex":
				axis = {1, 0, 0}
			case "rotatey":
				axis = {0, 1, 0}
			}

			angle_at := 0
			if name == "rotate3d" {
				ok = len(values) == 4
				for i in 0 ..< 3 {
					if !ok do break
					axis[i], ok = css_number(strings.trim_space(values[i]))
				}
				angle_at = 3
			} else {
				ok = len(values) == 1
			}

			rotation: f64
			if ok do rotation, ok = degrees(values[angle_at])
			if !ok do break

			kept: bool
			function, kept = rotate_fn(axis, rotation)
			if !kept do continue

		case "skew", "skewx", "skewy":
			function, ok = skew_fn(values, name)

		case "matrix":
			ok = matrix_fns(values, &functions)
			if ok do continue

		case "perspective":
			if strings.trim_space(args) == "none" do continue

			// Below 1px CSS draws as at 1px.
			px, px_ok := lengths_px(computer.font, strings.trim_space(args))
			ok = px_ok && len(values) == 1 && px >= 0
			function = Transform_Fn {
				kind = .Perspective,
				x = Length{value = max(round2(px), 1)},
			}

		case:
			if identity_fn(values) do continue

			warn(
				computer.scope,
				decl.prop,
				part,
				strings.concatenate({name, "() is not supported"}),
				"use translate(), rotate(), scale(), skew(), their 3D forms and perspective()",
			)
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

// matrix_fns writes matrix() as the translation, turn, skew and scale it is made of.
matrix_fns :: proc(values: []string, functions: ^[dynamic]Transform_Fn) -> bool {
	if len(values) != 6 do return false

	m: [6]f64
	for value, i in values {
		m[i] = css_number(strings.trim_space(value)) or_return
	}

	scale_x := math.sqrt(m[0] * m[0] + m[1] * m[1])
	if scale_x < 1e-6 do return false

	scale_y := (m[0] * m[3] - m[1] * m[2]) / scale_x
	if abs(scale_y) < 1e-6 do return false

	turn := math.to_degrees(math.atan2(m[1], m[0]))
	skew := math.to_degrees(math.atan((m[0] * m[2] + m[1] * m[3]) / (scale_x * scale_y)))
	if abs(skew) > 89 do return false

	if m[4] != 0 || m[5] != 0 {
		shift := Transform_Fn {
			kind = .Translate,
			x = Length{value = round2(m[4])},
			y = Length{value = round2(m[5])},
		}
		append(functions, shift)
	}
	if abs(turn) > 1e-4 {
		append(functions, Transform_Fn{kind = .Rotate, x = Length{value = round4(turn)}})
	}
	if abs(skew) > 1e-4 {
		append(functions, Transform_Fn{kind = .Skew, x = Length{value = round4(skew)}})
	}
	if abs(scale_x - 1) > 1e-6 || abs(scale_y - 1) > 1e-6 {
		scale := Transform_Fn {
			kind = .Scale,
			x = Length{value = round4(scale_x)},
			y = Length{value = round4(scale_y)},
		}
		append(functions, scale)
	}

	return true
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
		if !ok || number != 0 do return false
	}

	return len(args) > 0
}

// translate_fn reads up to arity lengths, x then y, and the third as depth (z).
translate_fn :: proc(
	computer: ^Computer,
	values: []string,
	arity: int,
) -> (
	translate: Transform_Fn,
	depth: Length,
	ok: bool,
) {
	if len(values) == 0 || len(values) > arity {
		return {}, {}, false
	}

	translate.kind = .Translate
	for value, i in values {
		length := translate_length(computer, value) or_return

		switch i {
		case 0:
			translate.x = length
		case 1:
			translate.y = length
		case 2:
			depth = length
		}
	}

	return translate, depth, true
}

translate_length :: proc(computer: ^Computer, value: string) -> (Length, bool) {
	if percent, ok := is_percent(value); ok {
		return Length{round2(percent), true}, in_range(percent)
	}

	px, ok := lengths_px(computer.font, value)
	return Length{value = px}, ok
}

// scale_fn reads up to arity factors, numbers or percentages, x, y and then depth (z); one
// scales both axes. Negative factors mirror.
scale_fn :: proc(values: []string, arity: int) -> (scale: Transform_Fn, depth: f64, ok: bool) {
	MAX_SCALE_FACTOR :: 1000

	if len(values) == 0 || len(values) > arity {
		return {}, 1, false
	}

	factors := [3]f64{1, 1, 1}
	for value, i in values {
		factor, is_number := css_number(value)
		if percent, has_percent := is_percent(value); has_percent {
			factor = percent / 100
			is_number = true
		}

		out_of_range := abs(factor) > MAX_SCALE_FACTOR
		if !is_number || out_of_range do return {}, 1, false

		factors[i] = round4(factor)
	}

	if len(values) == 1 do factors[1] = factors[0]

	scale = Transform_Fn {
		kind = .Scale,
		x = Length{value = factors[0]},
		y = Length{value = factors[1]},
	}
	return scale, factors[2], true
}

// rotate_fn is a turn by angle degrees about axis; false for none. The axes x, y and z have their
// own kinds.
rotate_fn :: proc(axis: [3]f64, angle: f64) -> (Transform_Fn, bool) {
	length := math.sqrt(axis.x * axis.x + axis.y * axis.y + axis.z * axis.z)
	if length < 1e-9 || angle == 0 do return {}, false

	unit := axis / length
	switch {
	case unit.x == 0 && unit.y == 0:
		return Transform_Fn{kind = .Rotate, x = Length{value = math.sign(unit.z) * angle}}, true
	case unit.y == 0 && unit.z == 0:
		return Transform_Fn{kind = .Rotate_X, x = Length{value = math.sign(unit.x) * angle}}, true
	case unit.x == 0 && unit.z == 0:
		return Transform_Fn{kind = .Rotate_Y, x = Length{value = math.sign(unit.y) * angle}}, true
	}

	rotation := Transform_Fn {
		kind = .Rotate_3D,
		x = Length{value = round4(unit.x)},
		y = Length{value = round4(unit.y)},
		z = round4(unit.z),
		angle = angle,
	}
	return rotation, true
}

// degrees reads a transform angle.
degrees :: proc(value: string) -> (f64, bool) {
	trimmed := trim_lower(value)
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

	skew := Transform_Fn {
		kind = .Skew,
		x = Length{value = skew_degrees[0]},
		y = Length{value = skew_degrees[1]},
	}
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
	if !first_ok do return {}, false

	if len(words) == 1 {
		first_index := max(first_axis, 0)
		origin[first_index] = first
		return origin, true
	}

	second, second_axis, second_ok := read_origin_word(computer, words[1])
	same_axis := first_axis >= 0 && first_axis == second_axis
	if !second_ok || same_axis do return {}, false

	if first_axis == 1 || second_axis == 0 {
		return Origin{second, first}, true
	}

	return Origin{first, second}, true
}

// style_transforms is the node's transform list: the translate, rotate and scale properties
// apply before transform, in that order, as in CSS.
style_transforms :: proc(style: ^Style) -> [dynamic]Transform_Fn {
	functions: [dynamic]Transform_Fn
	append(&functions, ..style.translate[:])
	append(&functions, ..style.rotate[:])
	append(&functions, ..style.scale[:])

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

		case .Perspective:
			parts[i] = strings.concatenate({"perspective(", length_css(function.x), ")"})

		case .Rotate_X:
			parts[i] = strings.concatenate({"rotateX(", factor_css(function.x.value), "deg)"})

		case .Rotate_Y:
			parts[i] = strings.concatenate({"rotateY(", factor_css(function.x.value), "deg)"})

		case .Translate_Z:
			parts[i] = strings.concatenate({"translateZ(", length_css(function.x), ")"})

		case .Scale_Z:
			parts[i] = strings.concatenate({"scaleZ(", factor_css(function.x.value), ")"})

		case .Rotate_3D:
			axis := []string {
				factor_css(function.x.value),
				factor_css(function.y.value),
				factor_css(function.z),
			}
			parts[i] = strings.concatenate(
				{"rotate3d(", strings.join(axis, ", "), ", ", factor_css(function.angle), "deg)"},
			)
		}
	}

	return strings.join(parts, " ")
}

origin_css :: proc(origin: Origin) -> string {
	return strings.concatenate({length_css(origin[0]), " ", length_css(origin[1])})
}

length_css :: proc(length: Length) -> string {
	if length.percent do return css_percent(length.value)

	return css_px(length.value)
}

factor_css :: proc(factor: f64) -> string {
	return css_format_float(round4(factor))
}
