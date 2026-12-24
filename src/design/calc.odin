package design

import "core:math"
import "core:strings"

// append_math works out calc(), min(), max() and clamp() in a declaration, as themes write
// calc(var(--radius) - 4px) and agents clamp(2rem, 5vw, 4rem). They take px, rem, viewport
// units (the frame's size), percentages and plain numbers. A sum with a percentage stays as
// calc(50% - 20px) for the property to resolve; min(), max() and clamp() take one only in the
// container patterns of percent_limits. What can't be worked out is left for the property to
// reject.
// The min and max sizes percent_limits makes go to limits, for merge_limits to join with the
// element's own.
append_math :: proc(
	out, limits: ^[dynamic]Decl,
	decl: Decl,
	viewport: Dimensions,
	base: Maybe(f64) = nil,
) {
	if strings.index_byte(decl.value, '(') < 0 {
		append(out, decl)
		return
	}

	if made, ok := percent_limits(decl, viewport); ok {
		for limit in made {
			is_limit :=
				strings.has_prefix(limit.prop, "min-") || strings.has_prefix(limit.prop, "max-")
			append(limits if is_limit else out, limit)
		}
		return
	}

	append(out, math_decl(decl, viewport, base))
}

// math_decl evaluates the math functions in decl. base is what a percentage is of, when known: a
// percentage inside min(), max() or clamp() needs it.
math_decl :: proc(decl: Decl, viewport: Dimensions, base: Maybe(f64) = nil) -> Decl {
	if next_math(decl.value) < 0 do return decl

	value := decl.value
	out := strings.builder_make()

	for {
		start := next_math(value)
		if start < 0 {
			strings.write_string(&out, value)
			break
		}

		open_paren := strings.index_byte(value[start:], '(') + start
		end := closing_paren(value, open_paren)
		if end < 0 do return decl

		result, ok := eval_math(value[start:end + 1], viewport, base)
		if !ok do return decl
		if result.percent == 0 && result.value < 0 && non_negative(decl.prop) do result.value = 0

		strings.write_string(&out, value[:start])
		strings.write_string(&out, calc_css(result))
		value = value[end + 1:]
	}

	return Decl{decl.prop, strings.to_string(out)}
}

// non_negative reports a property whose math result CSS clamps at 0.
non_negative :: proc(prop: string) -> bool {
	switch prop {
	case "width",
	     "height",
	     "flex-basis",
	     "gap",
	     "row-gap",
	     "column-gap",
	     "font-size",
	     "line-height":
		return true
	}

	return(
		strings.has_prefix(prop, "min-") ||
		strings.has_prefix(prop, "max-") ||
		strings.has_prefix(prop, "padding") ||
		(strings.has_prefix(prop, "border") && strings.has_suffix(prop, "width")) \
	)
}

MATH_FUNCTIONS :: [?]string{"calc(", "min(", "max(", "clamp("}

// next_math is the index of the first math function in value, or -1.
next_math :: proc(value: string) -> int {
	for i in 0 ..< len(value) {
		// Not the end of another name, such as minmax( or a vendor -webkit-calc(.
		if i > 0 {
			previous := ascii_lower(value[i - 1])
			if is_name_byte(previous) do continue
		}

		for name in MATH_FUNCTIONS {
			fits := len(value) - i >= len(name)
			if !fits do continue

			candidate := value[i:][:len(name)]
			if strings.equal_fold(candidate, name) do return i
		}
	}
	return -1
}

ascii_lower :: proc(b: u8) -> u8 {
	if b >= 'A' && b <= 'Z' {
		return b + 32
	}

	return b
}

is_name_byte :: proc(b: u8) -> bool {
	is_lower := b >= 'a' && b <= 'z'
	is_digit := b >= '0' && b <= '9'
	return is_lower || is_digit || b == '-' || b == '_'
}

eval_math :: proc(
	expr: string,
	viewport: Dimensions,
	base: Maybe(f64) = nil,
	font: Maybe(Lengths) = nil,
) -> (
	Calc_Value,
	bool,
) {
	parser := Calc_Parser {
		source   = lower(expr),
		viewport = viewport,
		base     = base,
		font     = font,
	}

	result, ok := calc_factor(&parser)
	calc_space(&parser)

	consumed_all := parser.position == len(parser.source)
	valid := ok && consumed_all && in_range(result.value) && in_range(result.percent)
	return result, valid
}

// percent_limits turns min(), max() and clamp() between lengths and a percentage of the parent
// into a size and its limits, as containers write width: min(1200px, 100%), which is width:
// 100% with max-width: 1200px.
percent_limits :: proc(decl: Decl, viewport: Dimensions) -> ([dynamic]Decl, bool) {
	axis: string

	switch decl.prop {
	case "width", "max-width":
		axis = "width"
	case "height", "max-height":
		axis = "height"
	case:
		return nil, false
	}

	name, args, ok := css_function(strings.trim_space(decl.value))
	is_limit_function := name == "min" || name == "max" || name == "clamp"
	if !ok || !is_limit_function do return nil, false

	parts := split_top(args, ',')
	bad_clamp := name == "clamp" && len(parts) != 3
	if bad_clamp || len(parts) < 2 {
		return nil, false
	}

	percent := ""
	percent_index := -1
	lengths: [dynamic]f64
	for part, i in parts {
		length, length_ok := eval_math(strings.concatenate({"calc(", part, ")"}), viewport)
		if !length_ok do return nil, false

		if length.percent != 0 {
			if percent_index >= 0 do return nil, false

			percent = calc_css(length)
			percent_index = i
			continue
		}

		is_length := length.px || length.value == 0
		if !is_length do return nil, false

		append(&lengths, length.value)
	}

	if percent_index < 0 do return nil, false

	limit_decl :: proc(prefix, axis: string, value: f64) -> Decl {
		return Decl{strings.concatenate({prefix, axis}), css_px(round2(value))}
	}

	out: [dynamic]Decl
	if decl.prop != axis {
		if name != "min" || percent != "100%" {
			return nil, false
		}

		append(&out, limit_decl("max-", axis, min_of(lengths[:])))
		return out, true
	}

	if name != "min" || percent != "100%" || axis != "width" do return nil, false

	append(&out, Decl{axis, percent}, limit_decl("max-", axis, min_of(lengths[:])))
	return out, true
}

// limited_percent reads min(), max() and clamp() between lengths and one percentage: the
// percentage, and what they keep it between, 0 for none.
limited_percent :: proc(
	value: string,
	viewport: Dimensions,
	font: Maybe(Lengths),
) -> (
	percent: Calc_Value,
	lo, hi: f64,
	ok: bool,
) {
	name, args := css_function(strings.trim_space(value)) or_return
	parts := split_top(args, ',')

	percent_index := -1
	lengths: [dynamic]f64
	for part, i in parts {
		expr := strings.concatenate({"calc(", part, ")"})
		length := eval_math(expr, viewport, nil, font) or_return
		if length.percent == 0 {
			if !length.px && length.value != 0 do return {}, 0, 0, false

			append(&lengths, length.value)
			continue
		}
		if percent_index >= 0 do return {}, 0, 0, false

		percent = length
		percent_index = i
	}
	if percent_index < 0 || len(lengths) == 0 do return {}, 0, 0, false

	switch name {
	case "min":
		return percent, 0, round2(min_of(lengths[:])), true
	case "max":
		return percent, round2(max_of(lengths[:])), 0, true
	case "clamp":
		if len(parts) != 3 || percent_index != 1 do return {}, 0, 0, false
		return percent, round2(lengths[0]), round2(max(lengths[0], lengths[1])), true
	}

	return {}, 0, 0, false
}

// size_limited keeps a size that was a percentage between its limits.
size_limited :: proc(size: Size, px: f64) -> f64 {
	px := px
	if size.hi > 0 do px = min(px, size.hi)
	return max(px, size.lo, 0)
}

// merge_limits adds the min and max sizes append_math made after the element's declarations,
// each joined with the element's own limit on that side, wherever it was written: CSS clamps by
// both.
merge_limits :: proc(out: ^[dynamic]Decl, limits: []Decl) {
	for limit in limits {
		merged := limit
		for decl in out {
			if decl.prop != limit.prop do continue

			own, own_ok := lengths_px({}, decl.value)
			made, made_ok := lengths_px({}, limit.value)
			if !own_ok || !made_ok {
				merged = decl
				continue
			}

			value := min(own, made) if strings.has_prefix(limit.prop, "max-") else max(own, made)
			merged = Decl{limit.prop, css_px(round2(value))}
		}

		append(out, merged)
	}
}

min_of :: proc(values: []f64) -> f64 {
	smallest := math.inf_f64(1)
	for value in values {
		smallest = min(smallest, value)
	}
	return smallest
}

max_of :: proc(values: []f64) -> f64 {
	largest := math.inf_f64(-1)
	for value in values {
		largest = max(largest, value)
	}
	return largest
}

// closing_paren is the index of the parenthesis closing the one at open, or -1.
closing_paren :: proc(text: string, open: int) -> int {
	depth := 0

	for i := open; i < len(text); i += 1 {
		switch text[i] {
		case '(':
			depth += 1
		case ')':
			depth -= 1
			if depth == 0 do return i
		}
	}

	return -1
}

// A length is value px plus percent of what the property takes percentages of.
Calc_Value :: struct {
	value:   f64,
	px:      bool,
	percent: f64,
}

calc_css :: proc(calc_value: Calc_Value) -> string {
	if calc_value.percent != 0 {
		percent := css_percent(round4(calc_value.percent))
		if round2(calc_value.value) == 0 do return percent

		sign := " + " if calc_value.value > 0 else " - "
		length := css_px(round2(abs(calc_value.value)))
		return strings.concatenate({"calc(", percent, sign, length, ")"})
	}

	if calc_value.px {
		return css_px(round2(calc_value.value))
	}

	return css_format_number(round4(calc_value.value))
}

Calc_Parser :: struct {
	source:   string,
	position: int,
	viewport: Dimensions,
	depth:    int,
	base:     Maybe(f64),
	// font resolves em, ch, ex and lh; without it they are not known.
	font:     Maybe(Lengths),
}

CALC_MAX_DEPTH :: 32

calc_space :: proc(parser: ^Calc_Parser) {
	for parser.position < len(parser.source) &&
	    css_is_space(rune(parser.source[parser.position])) {
		parser.position += 1
	}
}

calc_sum :: proc(parser: ^Calc_Parser) -> (Calc_Value, bool) {
	sum, ok := calc_product(parser)

	for ok {
		calc_space(parser)
		if parser.position >= len(parser.source) {
			return sum, true
		}

		operator := parser.source[parser.position]
		if operator != '+' && operator != '-' {
			return sum, true
		}

		parser.position += 1

		term: Calc_Value
		term, ok = calc_product(parser)
		if !ok do return sum, false

		sum, ok = units_match(sum, term)
		if !ok do return sum, false

		if operator == '+' {
			sum.value += term.value
			sum.percent += term.percent
		} else {
			sum.value -= term.value
			sum.percent -= term.percent
		}
	}

	return sum, false
}

// units_match reports a and b of the same kind, length or number, and a with b's kind: 0 has
// no unit to clash with.
units_match :: proc(a, b: Calc_Value) -> (Calc_Value, bool) {
	a := a
	a_zero := a.value == 0 && a.percent == 0
	b_zero := b.value == 0 && b.percent == 0
	kinds_clash := a.px != b.px && !a_zero && !b_zero
	if kinds_clash do return a, false

	a.px = a.px || b.px
	return a, true
}

calc_product :: proc(parser: ^Calc_Parser) -> (Calc_Value, bool) {
	product, ok := calc_factor(parser)

	for ok {
		calc_space(parser)
		if parser.position >= len(parser.source) {
			return product, true
		}

		operator := parser.source[parser.position]
		if operator != '*' && operator != '/' {
			return product, true
		}

		parser.position += 1

		factor: Calc_Value
		factor, ok = calc_factor(parser)
		if !ok do return product, false

		switch {
		case operator == '*' && (!product.px || !factor.px):
			product = Calc_Value {
				value   = product.value * factor.value,
				px      = product.px || factor.px,
				percent = product.percent * factor.value + factor.percent * product.value,
			}
		case operator == '/' && !factor.px && factor.value != 0:
			product.value /= factor.value
			product.percent /= factor.value
		case:
			return product, false
		}
	}

	return product, false
}

calc_factor :: proc(parser: ^Calc_Parser) -> (Calc_Value, bool) {
	if parser.depth >= CALC_MAX_DEPTH do return {}, false

	parser.depth += 1
	defer parser.depth -= 1

	calc_space(parser)
	rest := parser.source[parser.position:]

	for name in MATH_FUNCTIONS {
		if !strings.has_prefix(rest, name) do continue

		parser.position += len(name)

		if name == "calc(" {
			parser.position -= 1
			return calc_factor(parser)
		}

		return calc_compare(parser, name)
	}

	if strings.has_prefix(rest, "(") {
		parser.position += 1
		inner, ok := calc_sum(parser)
		calc_space(parser)

		if !ok || parser.position >= len(parser.source) {
			return inner, false
		}
		if parser.source[parser.position] != ')' {
			return inner, false
		}

		parser.position += 1
		return inner, true
	}

	number_end := 0
	for number_end < len(rest) {
		c := rest[number_end]
		is_digit := c >= '0' && c <= '9'
		is_sign := number_end == 0 && (c == '-' || c == '+')
		if c != '.' && !is_digit && !is_sign {
			break
		}

		number_end += 1
	}

	number, ok := css_number(rest[:number_end])
	if !ok do return {}, false

	unit_end := number_end
	for unit_end < len(rest) {
		c := rest[unit_end]
		is_unit_byte := (c >= 'a' && c <= 'z') || c == '%'
		if !is_unit_byte do break

		unit_end += 1
	}
	parser.position += unit_end

	scale: f64
	known := true

	font, has_font := parser.font.?
	switch unit := rest[number_end:unit_end]; unit {
	case "px":
		scale = 1
	case "rem":
		scale = ROOT_FONT_SIZE
	case "em":
		scale = font.font_size
		known = has_font
	case "ch", "ex", "lh":
		scale = font_unit(font, unit)
		known = has_font
	case "pt":
		scale = 4.0 / 3
	case "pc":
		scale = 16
	case "in":
		scale = 96
	case "cm":
		scale = 96 / 2.54
	case "mm":
		scale = 96 / 25.4
	case "vw", "dvw", "svw", "lvw", "vi":
		scale = parser.viewport.w / 100
	case "vh", "dvh", "svh", "lvh", "vb":
		scale = parser.viewport.h / 100
	case "vmin":
		scale = min(parser.viewport.w, parser.viewport.h) / 100
	case "vmax":
		scale = max(parser.viewport.w, parser.viewport.h) / 100
	case:
		known = false
	}

	switch {
	case unit_end == number_end:
		return Calc_Value{value = number}, true
	case rest[number_end:unit_end] == "%":
		return Calc_Value{px = true, percent = number}, true
	case known:
		return Calc_Value{value = number * scale, px = true}, true
	}

	return {}, false
}

// calc_compare reads the arguments of min(, max( or clamp( up to its closing parenthesis.
calc_compare :: proc(parser: ^Calc_Parser, name: string) -> (Calc_Value, bool) {
	args: [dynamic]Calc_Value

	for {
		arg, ok := calc_sum(parser)
		if base, known := parser.base.?; ok && known && arg.percent != 0 {
			arg.value += arg.percent * base / 100
			arg.percent = 0
		}
		if !ok || arg.percent != 0 do return arg, false

		if len(args) > 0 {
			arg, ok = units_match(arg, args[0])
			if !ok do return arg, false

			args[0], _ = units_match(args[0], arg)
		}

		append(&args, arg)
		calc_space(parser)
		if parser.position >= len(parser.source) {
			return arg, false
		}

		if parser.source[parser.position] == ')' {
			parser.position += 1
			break
		}

		if parser.source[parser.position] != ',' {
			return arg, false
		}

		parser.position += 1
	}

	result := args[0]

	switch {
	case name == "clamp(" && len(args) == 3:
		result.value = max(args[0].value, min(args[1].value, args[2].value))
	case name == "min(":
		for other in args[1:] {
			result.value = min(result.value, other.value)
		}
	case name == "max(":
		for other in args[1:] {
			result.value = max(result.value, other.value)
		}
	case:
		return result, false
	}

	return result, true
}
