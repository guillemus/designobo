#+feature dynamic-literals
package design

import "core:math"
import "core:strings"

// transform_decl reads transform, translate, rotate, scale and transform-origin.
transform_decl :: proc(c: ^Computer, d: Decl) -> bool {
	st := c.st
	v := keyword(d)
	switch d.prop {
	case "transform":
		if v == "none" {
			st.transform = nil
			return true
		}

		fns, ok := transform_fns(c, d)
		if !ok do return false
		st.transform = fns

	case "translate":
		if v == "none" {
			st.translate = nil
			return true
		}

		fn, ok := translate_fn(c, split_top(v, ' ')[:], 3)
		if !ok {
			bad(c, d, "use one or two lengths, such as 0 -2px or -50% -50%")
			return false
		}
		st.translate = fn

	case "rotate":
		if v == "none" {
			st.rotate = nil
			return true
		}

		deg, ok := degrees(strings.trim_prefix(v, "z "))
		if !ok {
			bad(c, d, "use an angle around z, such as 45deg")
			return false
		}
		st.rotate = Transform_Fn {
			kind = .Rotate,
			x = Length{value = deg},
		}

	case "scale":
		if v == "none" {
			st.scale = nil
			return true
		}

		fn, ok := scale_fn(split_top(v, ' ')[:], 3)
		if !ok {
			bad(c, d, "use one or two positive numbers, such as 0.98")
			return false
		}
		st.scale = fn

	case "transform-origin":
		origin, ok := transform_origin(c, v)
		if !ok {
			bad(c, d, "use keywords, lengths or percentages, such as top left or 0 50%")
			return false
		}
		st.origin = origin
	}
	return true
}

// transform_fns reads a CSS transform list. Functions with no visible effect in 2D, such as
// translateZ(0), are dropped; ones the renderer cannot draw are reported and dropped, keeping
// the rest.
transform_fns :: proc(c: ^Computer, d: Decl) -> ([dynamic]Transform_Fn, bool) {
	fns: [dynamic]Transform_Fn
	for part in split_top(keyword(d), ' ') {
		name, args, ok := css_function(part)
		if !ok {
			bad(c, d, "use translate(), rotate(), scale() and skew(), such as translate(-50%, -50%)")
			return nil, false
		}
		values := split_top(args, ',')[:]

		fn: Transform_Fn
		switch name {
		case "translate", "translatex", "translatey", "translate3d":
			arity := 2
			switch name {
			case "translatex", "translatey":
				arity = 1
			case "translate3d":
				arity = 3
			}
			fn, ok = translate_fn(c, values, arity)
			switch name {
			case "translatey":
				fn.x, fn.y = Length{}, fn.x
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
			fn, ok = scale_fn(values, arity)
			switch name {
			case "scalex":
				fn.y = Length {
					value = 1,
				}
			case "scaley":
				fn.x, fn.y = Length {
						value = 1,
					}, fn.x
			case "scale3d":
				ok = ok && len(values) == 3
			}

		case "rotate", "rotatez":
			fn.kind, ok = .Rotate, len(values) == 1
			if ok do fn.x.value, ok = degrees(values[0])
		case "skew", "skewx", "skewy":
			fn, ok = skew_fn(values, name)
		case "translatez", "scalez":
			continue

		case:
			if identity_fn(values) do continue
			problem := strings.concatenate({name, "() is not supported"})
			if strings.has_prefix(name, "rotate") || name == "perspective" do problem = "3D transforms are not supported"
			warn(c.sc, d.prop, part, problem, "use translate(), rotate(), scale() and skew()")
			continue
		}

		if !ok {
			bad(
				c,
				d,
				"use translate() with lengths or percentages, scale() with positive numbers and rotate() or skew() with angles",
			)
			return nil, false
		}

		append(&fns, fn)
	}
	return fns, true
}

// identity_fn reports a 3D rotation or a matrix of zeros, which agents write to reset a
// transform.
identity_fn :: proc(args: []string) -> bool {
	for arg in args {
		number := arg
		for unit in ([]string{"deg", "grad", "rad", "turn"}) do number = strings.trim_suffix(number, unit)
		if v, ok := css_number(number); !ok || v != 0 do return false
	}
	return len(args) > 0
}

// translate_fn reads up to arity lengths, x then y; a third (z) has no 2D effect.
translate_fn :: proc(c: ^Computer, values: []string, arity: int) -> (Transform_Fn, bool) {
	if len(values) == 0 || len(values) > arity do return {}, false

	fn := Transform_Fn {
		kind = .Translate,
	}

	for value, i in values[:min(len(values), 2)] {
		l, ok := translate_length(c, value)
		if !ok do return {}, false
		if i == 0 do fn.x = l
		else do fn.y = l
	}

	return fn, true
}

translate_length :: proc(c: ^Computer, value: string) -> (Length, bool) {
	if pct, ok := is_percent(value); ok do return Length{round2(pct), true}, in_range(pct)
	v, ok := lengths_px(c.font, value)
	return Length{value = v}, ok
}

// scale_fn reads up to arity factors, numbers or percentages; one scales both axes. Negative
// factors (mirroring) are not supported.
scale_fn :: proc(values: []string, arity: int) -> (Transform_Fn, bool) {
	if len(values) == 0 || len(values) > arity do return {}, false
	factors: [2]f64

	for value, i in values[:min(len(values), 2)] {
		v, ok := css_number(value)
		if pct, is_pct := is_percent(value); is_pct do v, ok = pct / 100, true
		if !ok || v < 0 || v > 1000 do return {}, false
		factors[i] = round4(v)
	}

	if len(values) == 1 do factors[1] = factors[0]
	return Transform_Fn{.Scale, Length{value = factors[0]}, Length{value = factors[1]}}, true
}

// degrees reads a transform angle.
degrees :: proc(value: string) -> (f64, bool) {
	v, ok := angle(lower(strings.trim_space(value)))
	return round4(v), ok && in_range(v)
}

// skew_fn reads skew(x[, y]), skewX(x) or skewY(y). Angles near 90deg, an infinite skew, are
// rejected.
skew_fn :: proc(values: []string, name: string) -> (Transform_Fn, bool) {
	if len(values) == 0 || len(values) > 2 || (name != "skew" && len(values) != 1) do return {}, false
	degs: [2]f64

	for value, i in values {
		v, ok := degrees(value)
		if !ok || abs(math.remainder(v, 180)) > 89 do return {}, false
		degs[i] = v
	}

	if name == "skewy" do degs[0], degs[1] = 0, degs[0]
	return Transform_Fn{.Skew, Length{value = degs[0]}, Length{value = degs[1]}}, true
}

// transform_origin reads one to three values (z is ignored), keywords in either order.
transform_origin :: proc(c: ^Computer, v: string) -> (Origin, bool) {
	words := strings.fields(v)[:]
	if len(words) == 0 || len(words) > 3 do return {}, false
	words = words[:min(len(words), 2)]

	center := Length{50, true}
	origin := Origin{center, center}

	read :: proc(c: ^Computer, word: string) -> (l: Length, axis: int, ok: bool) {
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

		l, ok = translate_length(c, word)
		return l, -1, ok
	}

	first, first_axis, ok := read(c, words[0])
	if !ok do return {}, false

	if len(words) == 1 {
		origin[max(first_axis, 0)] = first
		return origin, true
	}

	second, second_axis, ok2 := read(c, words[1])
	if !ok2 || (first_axis >= 0 && first_axis == second_axis) do return {}, false
	if first_axis == 1 || second_axis == 0 do return Origin{second, first}, true
	return Origin{first, second}, true
}

// style_transforms is the node's transform list: the translate, rotate and scale properties
// apply before transform, in that order, as in CSS.
style_transforms :: proc(st: ^Style) -> [dynamic]Transform_Fn {
	fns: [dynamic]Transform_Fn
	for prop in ([]Maybe(Transform_Fn){st.translate, st.rotate, st.scale}) {
		if fn, ok := prop.?; ok do append(&fns, fn)
	}

	append(&fns, ..st.transform[:])
	return fns
}

transform_css :: proc(fns: []Transform_Fn) -> string {
	parts := make([]string, len(fns))
	for fn, i in fns {
		switch fn.kind {
		case .Translate:
			switch {
			case fn.y.value == 0:
				parts[i] = strings.concatenate({"translateX(", length_css(fn.x), ")"})
			case fn.x.value == 0:
				parts[i] = strings.concatenate({"translateY(", length_css(fn.y), ")"})
			case:
				parts[i] = strings.concatenate({"translate(", length_css(fn.x), ", ", length_css(fn.y), ")"})
			}

		case .Scale:
			parts[i] = strings.concatenate({"scale(", factor_css(fn.x.value), ")"})
			if fn.x != fn.y do parts[i] = strings.concatenate({"scale(", factor_css(fn.x.value), ", ", factor_css(fn.y.value), ")"})

		case .Rotate:
			parts[i] = strings.concatenate({"rotate(", factor_css(fn.x.value), "deg)"})

		case .Skew:
			switch {
			case fn.y.value == 0:
				parts[i] = strings.concatenate({"skewX(", factor_css(fn.x.value), "deg)"})
			case fn.x.value == 0:
				parts[i] = strings.concatenate({"skewY(", factor_css(fn.y.value), "deg)"})
			case:
				parts[i] = strings.concatenate(
					{"skew(", factor_css(fn.x.value), "deg, ", factor_css(fn.y.value), "deg)"},
				)
			}
		}
	}
	return strings.join(parts, " ")
}

origin_css :: proc(o: Origin) -> string {return strings.concatenate({length_css(o[0]), " ", length_css(o[1])})}

length_css :: proc(l: Length) -> string {
	if l.percent do return strings.concatenate({css_format_number(l.value), "%"})
	return css_px(l.value)
}

factor_css :: proc(v: f64) -> string {return css_format_float(round4(v))}
