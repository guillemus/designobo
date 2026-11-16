#+feature dynamic-literals
package design

import "core:math"
import "core:strings"

// math_decls works out calc(), min(), max() and clamp() in a declaration, as themes write
// calc(var(--radius) - 4px) and agents clamp(2rem, 5vw, 4rem). They take px, rem, viewport
// units (the frame's size) and plain numbers. A percentage only works in the container
// patterns of percent_limits; what can't be worked out is left for the property to reject.
math_decls :: proc(d: Decl, vp: Dimensions) -> [dynamic]Decl {
	if out, ok := percent_limits(d, vp); ok do return out
	out: [dynamic]Decl
	append(&out, math_decl(d, vp))
	return out
}

math_decl :: proc(d: Decl, vp: Dimensions) -> Decl {
	value := d.value
	out := strings.builder_make()
	for {
		start := next_math(value)
		if start < 0 {
			strings.write_string(&out, value)
			break
		}
		end := closing_paren(value, index_byte(value[start:], '(') + start)
		if end < 0 do return d
		v, ok := eval_math(value[start:end + 1], vp)
		if !ok do return d
		strings.write_string(&out, value[:start])
		strings.write_string(&out, calc_css(v))
		value = value[end + 1:]
	}
	return Decl{d.prop, strings.to_string(out)}
}

MATH_FUNCTIONS :: [?]string{"calc(", "min(", "max(", "clamp("}

// next_math is the index of the first math function in value, or -1.
next_math :: proc(value: string) -> int {
	low := lower(value)
	first := -1
	for name in MATH_FUNCTIONS {
		from := 0
		for {
			i := index(low[from:], name)
			if i < 0 do break
			i += from
			// Not the end of another name, such as minmax( or a vendor -webkit-calc(.
			if i == 0 || !is_name_byte(low[i - 1]) {
				if first < 0 || i < first do first = i
				break
			}
			from = i + 1
		}
	}
	return first
}

is_name_byte :: proc(b: u8) -> bool {
	return b >= 'a' && b <= 'z' || b >= '0' && b <= '9' || b == '-' || b == '_'
}

eval_math :: proc(expr: string, vp: Dimensions) -> (Calc_Value, bool) {
	p := Calc_Parser {
		s  = lower(expr),
		vp = vp,
	}
	v, ok := calc_factor(&p)
	calc_space(&p)
	return v, ok && p.i == len(p.s) && in_range(v.n)
}

// percent_limits turns min(), max() and clamp() between lengths and a percentage of the parent
// into a size and its limits, as containers write width: min(1200px, 100%), which is width:
// 100% with max-width: 1200px.
percent_limits :: proc(d: Decl, vp: Dimensions) -> ([dynamic]Decl, bool) {
	axis: string
	switch d.prop {
	case "width", "max-width":
		axis = "width"
	case "height", "max-height":
		axis = "height"
	case:
		return nil, false
	}
	name, args, ok := css_function(trim_space(d.value))
	if !ok || name != "min" && name != "max" && name != "clamp" do return nil, false
	parts := split_top(args, ',')
	if name == "clamp" && len(parts) != 3 || len(parts) < 2 do return nil, false

	percent, at := "", -1
	lens: [dynamic]f64
	for part, i in parts {
		if _, is_pct := is_percent(part); is_pct && at < 0 {
			percent, at = trim_space(part), i
			continue
		}
		v, vok := eval_math(concat("calc(", part, ")"), vp)
		if !vok || !v.px && v.n != 0 do return nil, false
		append(&lens, v.n)
	}
	if at < 0 do return nil, false

	limit :: proc(prefix, axis: string, v: f64) -> Decl {
		return Decl{concat(prefix, axis), px(round2(v))}
	}
	out: [dynamic]Decl
	if d.prop != axis {
		if name != "min" || percent != "100%" do return nil, false
		append(&out, limit("max-", axis, min_of(lens[:])))
		return out, true
	}
	switch name {
	case "min":
		append(&out, Decl{axis, percent}, limit("max-", axis, min_of(lens[:])))
		return out, true
	case "max":
		append(&out, Decl{axis, percent}, limit("min-", axis, max_of(lens[:])))
		return out, true
	}
	if at != 1 do return nil, false
	append(&out, Decl{axis, percent}, limit("min-", axis, lens[0]), limit("max-", axis, lens[1]))
	return out, true
}

min_of :: proc(values: []f64) -> f64 {
	out := math.inf_f64(1)
	for v in values do out = min(out, v)
	return out
}

max_of :: proc(values: []f64) -> f64 {
	out := math.inf_f64(-1)
	for v in values do out = max(out, v)
	return out
}

// has_viewport_unit reports a length in vw, vh, vmin or vmax, which change with the frame's size.
has_viewport_unit :: proc(value: string) -> bool {
	tokens := fields_func(lower(value), proc(r: rune) -> bool {
		return r == ' ' || r == ',' || r == '/' || r == '(' || r == ')' || r == '*' || r == '+'
	})
	for token in tokens {
		for unit in ([]string{"vw", "vh", "vmin", "vmax"}) {
			if number, ok := cut_suffix(token, unit); ok {
				if _, is_number := parse_number(number); is_number do return true
			}
		}
	}
	return false
}

// closing_paren is the index of the parenthesis closing the one at open, or -1.
closing_paren :: proc(s: string, open: int) -> int {
	depth := 0
	for i := open; i < len(s); i += 1 {
		switch s[i] {
		case '(':
			depth += 1
		case ')':
			depth -= 1
			if depth == 0 do return i
		}
	}
	return -1
}

Calc_Value :: struct {
	n:  f64,
	px: bool,
}

calc_css :: proc(v: Calc_Value) -> string {
	if v.px do return px(round2(v.n))
	return format_number(round4(v.n))
}

Calc_Parser :: struct {
	s:  string,
	i:  int,
	vp: Dimensions,
}

calc_space :: proc(p: ^Calc_Parser) {
	for p.i < len(p.s) && is_space(rune(p.s[p.i])) do p.i += 1
}

calc_sum :: proc(p: ^Calc_Parser) -> (Calc_Value, bool) {
	v, ok := calc_product(p)
	for ok {
		calc_space(p)
		if p.i >= len(p.s) || (p.s[p.i] != '+' && p.s[p.i] != '-') do return v, true
		op := p.s[p.i]
		p.i += 1
		w: Calc_Value
		if w, ok = calc_product(p); !ok do return v, false
		if v, ok = units_match(v, w); !ok do return v, false
		if op == '+' do v.n += w.n
		else do v.n -= w.n
	}
	return v, false
}

// units_match reports a and b of the same kind, length or number, and a with b's kind: 0 has
// no unit to clash with.
units_match :: proc(a, b: Calc_Value) -> (Calc_Value, bool) {
	a := a
	if a.px != b.px && a.n != 0 && b.n != 0 do return a, false
	a.px = a.px || b.px
	return a, true
}

calc_product :: proc(p: ^Calc_Parser) -> (Calc_Value, bool) {
	v, ok := calc_factor(p)
	for ok {
		calc_space(p)
		if p.i >= len(p.s) || (p.s[p.i] != '*' && p.s[p.i] != '/') do return v, true
		op := p.s[p.i]
		p.i += 1
		w: Calc_Value
		if w, ok = calc_factor(p); !ok do return v, false
		switch {
		case op == '*' && (!v.px || !w.px):
			v = Calc_Value{v.n * w.n, v.px || w.px}
		case op == '/' && !w.px && w.n != 0:
			v.n /= w.n
		case:
			return v, false
		}
	}
	return v, false
}

calc_factor :: proc(p: ^Calc_Parser) -> (Calc_Value, bool) {
	calc_space(p)
	rest := p.s[p.i:]
	for name in MATH_FUNCTIONS {
		if !has_prefix(rest, name) do continue
		p.i += len(name)
		if name == "calc(" {
			p.i -= 1
			return calc_factor(p)
		}
		return calc_compare(p, name)
	}
	if has_prefix(rest, "(") {
		p.i += 1
		v, ok := calc_sum(p)
		calc_space(p)
		if !ok || p.i >= len(p.s) || p.s[p.i] != ')' do return v, false
		p.i += 1
		return v, true
	}

	end := 0
	for end < len(rest) && (rest[end] == '.' || rest[end] >= '0' && rest[end] <= '9' || end == 0 && (rest[end] == '-' || rest[end] == '+')) do end += 1
	n, ok := parse_float(rest[:end])
	if !ok do return {}, false
	unit_end := end
	for unit_end < len(rest) && (rest[unit_end] >= 'a' && rest[unit_end] <= 'z' || rest[unit_end] == '%') do unit_end += 1
	p.i += unit_end
	scale: f64
	known := true
	switch rest[end:unit_end] {
	case "px":
		scale = 1
	case "rem":
		scale = ROOT_FONT_SIZE
	case "vw":
		scale = p.vp.w / 100
	case "vh":
		scale = p.vp.h / 100
	case "vmin":
		scale = min(p.vp.w, p.vp.h) / 100
	case "vmax":
		scale = max(p.vp.w, p.vp.h) / 100
	case:
		known = false
	}
	switch {
	case unit_end == end:
		return Calc_Value{n = n}, true
	case known:
		return Calc_Value{n * scale, true}, true
	}
	return {}, false
}

// calc_compare reads the arguments of min(, max( or clamp( up to its closing parenthesis.
calc_compare :: proc(p: ^Calc_Parser, name: string) -> (Calc_Value, bool) {
	args: [dynamic]Calc_Value
	for {
		v, ok := calc_sum(p)
		if !ok do return v, false
		if len(args) > 0 {
			if v, ok = units_match(v, args[0]); !ok do return v, false
			args[0], _ = units_match(args[0], v)
		}
		append(&args, v)
		calc_space(p)
		if p.i >= len(p.s) do return v, false
		if p.s[p.i] == ')' {
			p.i += 1
			break
		}
		if p.s[p.i] != ',' do return v, false
		p.i += 1
	}
	out := args[0]
	switch {
	case name == "clamp(" && len(args) == 3:
		out.n = max(args[0].n, min(args[1].n, args[2].n))
	case name == "min(":
		for a in args[1:] do out.n = min(out.n, a.n)
	case name == "max(":
		for a in args[1:] do out.n = max(out.n, a.n)
	case:
		return out, false
	}
	return out, true
}
