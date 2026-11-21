package design

import "base:intrinsics"
import "core:math"
import "core:simd"
import "core:strings"
import "core:unicode/utf8"

Decl :: struct {
	prop, value: string,
}

// parse_style_attr splits an inline style into declarations, respecting quotes and parentheses
// (data: URLs contain semicolons) and dropping comments and !important.
parse_style_attr :: proc(style: string) -> [dynamic]Decl {
	style := strip_comments(style)
	n := 0
	rest := style
	for _ in next_top(&rest, ';') do n += 1
	if n == 0 do return nil

	decls := make([dynamic]Decl, 0, n)
	rest = style
	for part in next_top(&rest, ';') {
		prop, value, ok := cut(part, ":")
		if !ok do continue
		prop = lower(strings.trim_space(prop))
		value = strings.trim_space(value)
		if len(value) >= len(IMPORTANT) && strings.equal_fold(value[len(value) - len(IMPORTANT):], IMPORTANT) {
			value = strings.trim_space(value[:len(value) - len(IMPORTANT)])
		}
		if prop == "" do continue
		append(&decls, Decl{prop, value})
	}
	return decls
}

@(private = "file")
IMPORTANT :: "!important"

strip_comments :: proc(s: string) -> string {
	if !strings.contains(s, "/*") do return s
	s := s
	out := strings.builder_make()

	for {
		start := strings.index(s, "/*")
		if start < 0 {
			strings.write_string(&out, s)
			return strings.to_string(out)
		}
		end := strings.index(s[start + 2:], "*/")
		if end < 0 {
			strings.write_string(&out, s[:start])
			return strings.to_string(out)
		}
		strings.write_string(&out, s[:start])
		strings.write_byte(&out, ' ')
		s = s[start + 2 + end + 2:]
	}
}

// split_top splits s on sep outside quotes and parentheses; sep ' ' splits on any whitespace.
split_top :: proc(s: string, sep: rune) -> [dynamic]string {
	n := 0
	rest := s
	for _ in next_top(&rest, sep) do n += 1
	if n == 0 do return nil

	parts := make([dynamic]string, 0, n)
	rest = s
	for part in next_top(&rest, sep) do append(&parts, part)
	return parts
}

// next_top takes the next part of rest up to sep outside quotes and parentheses, trimmed and
// not empty.
next_top :: proc(rest: ^string, sep: rune) -> (string, bool) {
	assert(sep < 0x80)
	sb := u8(sep)
	space := sep == ' '
	for len(rest^) > 0 {
		s := rest^
		end, next := len(s), len(s)
		depth := 0
		i := 0
		for {
			i = top_skip(s, i, sb, space)
			if i >= len(s) do break
			c := s[i]
			if c == '"' || c == '\'' {
				j := strings.index_byte(s[i + 1:], c)
				i = j < 0 ? len(s) : i + j + 2
				continue
			}
			if c == '(' {
				depth += 1
			} else if c == ')' {
				depth = max(depth - 1, 0)
			} else if depth == 0 {
				end, next = i, i + 1
				break
			}
			i += 1
		}
		rest^ = s[next:]
		if part := strings.trim_space(s[:end]); part != "" do return part, true
	}
	return "", false
}

@(private = "file")
U8x16 :: #simd[16]u8

@(private = "file")
LANES :: U8x16{0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15}

@(private = "file")
splat :: #force_inline proc "contextless" (c: u8) -> U8x16 {
	v: U8x16 = c
	return v
}

// top_skip is the index of the first byte from i on that next_top must look at (a quote, a
// parenthesis, sep or, when sep is ' ', a CSS space), or len(s). They are all ASCII, so bytes
// find the same places as runes.
@(private = "file")
top_skip :: #force_inline proc(s: string, i: int, sep: u8, space: bool) -> int {
	i := i
	p := raw_data(s)
	for i + 16 <= len(s) {
		v := intrinsics.unaligned_load((^U8x16)(&p[i]))
		m :=
			simd.lanes_eq(v, splat('"')) |
			simd.lanes_eq(v, splat('\'')) |
			simd.lanes_eq(v, splat('(')) |
			simd.lanes_eq(v, splat(')')) |
			simd.lanes_eq(v, splat(sep))
		if space {
			m |=
				simd.lanes_eq(v, splat(' ')) |
				simd.lanes_eq(v, splat('\t')) |
				simd.lanes_eq(v, splat('\n')) |
				simd.lanes_eq(v | splat(1), splat('\r'))
		}
		if simd.reduce_or(m) != 0 do return i + int(simd.reduce_min(simd.select(m, LANES, splat(0xff))))
		i += 16
	}
	for ; i < len(s); i += 1 {
		c := s[i]
		if c == '"' || c == '\'' || c == '(' || c == ')' || c == sep || space && css_is_space(rune(c)) do break
	}
	return i
}

// tag_skip is the index of the first quote, < or > from i on, or len(s).
tag_skip :: #force_inline proc(s: string, i: int) -> int {
	i := i
	p := raw_data(s)
	for i + 16 <= len(s) {
		v := intrinsics.unaligned_load((^U8x16)(&p[i]))
		m :=
			simd.lanes_eq(v, splat('"')) |
			simd.lanes_eq(v, splat('\'')) |
			simd.lanes_eq(v, splat('<')) |
			simd.lanes_eq(v, splat('>'))
		if simd.reduce_or(m) != 0 do return i + int(simd.reduce_min(simd.select(m, LANES, splat(0xff))))
		i += 16
	}
	for ; i < len(s); i += 1 {
		c := s[i]
		if c == '"' || c == '\'' || c == '<' || c == '>' do break
	}
	return i
}

// cut_top cuts s around the first sep outside quotes and parentheses.
cut_top :: proc(s: string, sep: rune) -> (before, after: string, found: bool) {
	depth := 0
	quote: rune
	for r, i in s {
		switch {
		case quote != 0:
			if r == quote do quote = 0
		case r == '"' || r == '\'':
			quote = r
		case r == '(':
			depth += 1
		case r == ')':
			depth = max(depth - 1, 0)
		case r == sep && depth == 0:
			return s[:i], s[i + utf8.rune_size(r):], true
		}
	}
	return s, "", false
}

// css_function splits "name(args)" when the whole value is one function call.
css_function :: proc(value: string) -> (name, args: string, ok: bool) {
	open := strings.index_byte(value, '(')
	if open <= 0 || !strings.has_suffix(value, ")") do return "", "", false
	if len(split_top(value, ' ')) != 1 do return "", "", false
	return lower(strings.trim_space(value[:open])), strings.trim_space(value[open + 1:len(value) - 1]), true
}

// Lengths resolves CSS lengths to px for one element.
Lengths :: struct {
	font_size: f64,
	viewport:  Dimensions,
	// percent is the base that % resolves against, when known.
	percent:   Maybe(f64),
}

ROOT_FONT_SIZE :: 16

// MAX_LENGTH bounds every length in px, far past any frame, so arithmetic on nodes stays finite.
MAX_LENGTH :: 1e6

in_range :: proc(v: f64) -> bool {
	return abs(v) <= MAX_LENGTH
}

// too_big reports a number in value beyond MAX_LENGTH, such as the 1e300 of "width: 1e300px".
too_big :: proc(value: string) -> bool {
	if strings.contains(value, "url(") || strings.contains(value, "data:") do return false
	rest := value
	for len(rest) > 0 {
		i := strings.index_any(rest, " ,/()")
		token := i < 0 ? rest : rest[:i]
		rest = i < 0 ? "" : rest[i + 1:]
		end := len(token)
		for end > 0 && (token[end - 1] >= 'a' && token[end - 1] <= 'z' || token[end - 1] == '%') do end -= 1
		if v, ok := css_number(token[:end]); ok && !in_range(v) do return true
	}
	return false
}

// lengths_px resolves a length. Bare numbers are read as px, the way agents mean them.
lengths_px :: proc(l: Lengths, value: string) -> (f64, bool) {
	v, ok := lengths_raw_px(l, value)
	return v, ok && in_range(v)
}

lengths_raw_px :: proc(l: Lengths, value: string) -> (f64, bool) {
	value := lower(strings.trim_space(value))
	Unit :: struct {
		suffix: string,
		scale:  f64,
	}
	units := [?]Unit {
		{"px", 1},
		{"rem", ROOT_FONT_SIZE},
		{"em", l.font_size},
		{"vw", l.viewport.w / 100},
		{"vh", l.viewport.h / 100},
		{"vmin", min(l.viewport.w, l.viewport.h) / 100},
		{"vmax", max(l.viewport.w, l.viewport.h) / 100},
		{"pt", 4.0 / 3},
		{"pc", 16},
		{"in", 96},
		{"cm", 96 / 2.54},
		{"mm", 96 / 25.4},
	}

	for unit in units {
		number, ok := cut_suffix(value, unit.suffix)
		if !ok do continue
		v, vok := css_number(number)
		if !vok do return 0, false
		return round2(v * unit.scale), true
	}

	if number, ok := cut_suffix(value, "%"); ok {
		base, known := l.percent.?
		v, vok := css_number(number)
		if !known || !vok do return 0, false
		return round2(v / 100 * base), true
	}

	return css_number(value)
}

// parse_position reads a CSS background-position or object-position in keywords and percentages.
parse_position :: proc(value: string) -> (Position, bool) {
	words := strings.fields(lower(value))
	if len(words) == 0 || len(words) > 2 do return {}, false

	Axis_Value :: struct {
		v:    f64,
		axis: int, // 0 x, 1 y, -1 either
	}
	read :: proc(word: string) -> (Axis_Value, bool) {
		switch word {
		case "left":
			return {0, 0}, true
		case "right":
			return {1, 0}, true
		case "top":
			return {0, 1}, true
		case "bottom":
			return {1, 1}, true
		case "center":
			return {0.5, -1}, true
		}
		if pct, ok := is_percent(word); ok do return {pct / 100, -1}, true
		if v, ok := css_number(word); ok && v == 0 do return {0, -1}, true
		return {}, false
	}

	first, ok := read(words[0])
	if !ok do return {}, false
	if len(words) == 1 {
		if first.axis == 1 do return {0.5, first.v}, true
		return {first.v, 0.5}, true
	}

	second, ok2 := read(words[1])
	if !ok2 || (first.axis >= 0 && first.axis == second.axis) do return {}, false

	// Keywords may come in either order ("top left"); other values are x then y.
	if first.axis == 1 || second.axis == 0 {
		if _, is_pct := is_percent(words[0]); is_pct do return {}, false
		return {second.v, first.v}, true
	}

	return {first.v, second.v}, true
}

// position_css writes a position with keywords where they are exact.
position_css :: proc(p: Position) -> string {
	word :: proc(v: f64, low, high: string) -> string {
		switch v {
		case 0:
			return low
		case 0.5:
			return "center"
		case 1:
			return high
		}
		return strings.concatenate({css_format_number(v * 100), "%"})
	}

	if p == POSITION_CENTER do return "center"
	return strings.concatenate({word(p[0], "left", "right"), " ", word(p[1], "top", "bottom")})
}

is_percent :: proc(value: string) -> (f64, bool) {
	number, ok := cut_suffix(strings.trim_space(value), "%")
	if !ok do return 0, false
	return css_number(number)
}

// boxes expands 1–4 CSS box values to top, right, bottom, left.
boxes :: proc(values: []string) -> ([4]string, bool) {
	switch len(values) {
	case 1:
		return {values[0], values[0], values[0], values[0]}, true
	case 2:
		return {values[0], values[1], values[0], values[1]}, true
	case 3:
		return {values[0], values[1], values[2], values[1]}, true
	case 4:
		return {values[0], values[1], values[2], values[3]}, true
	}
	return {}, false
}

// parse_gradient reads linear-gradient(); box is the node's size when it is fixed, to resolve
// corner directions and px stop positions like CSS does.
parse_gradient :: proc(value: string, box: Maybe(Dimensions), current: Color) -> (Linear_Gradient, string, bool) {
	name, args, ok := css_function(value)
	if !ok || name != "linear-gradient" do return {}, "", false
	parts := split_top(args, ',')[:]
	if len(parts) == 0 do return {}, "", false

	gradient := Linear_Gradient {
		angle = 180,
	}
	first := lower(parts[0])
	if direction, is := cut_prefix(first, "to "); is {
		a, aok := direction_angle(strings.fields(direction)[:], box)
		if !aok do return {}, "", false
		gradient.angle = a
		parts = parts[1:]
	} else if a, aok := angle(first); aok {
		gradient.angle = round2(a)
		parts = parts[1:]
	}

	length: Maybe(f64)
	if size, known := box.?; known {
		rad := gradient.angle * math.PI / 180
		length = abs(size.w * math.sin(rad)) + abs(size.h * math.cos(rad))
	}

	note: string
	for part in parts {
		tokens := split_top(part, ' ')
		color_at := -1
		c: Color
		for token, i in tokens {
			if token == "currentcolor" || strings.equal_fold(token, "currentColor") {
				c, color_at = current, i
				break
			}
			if parsed, pok := parse_color(token); pok {
				c, color_at = parsed, i
				break
			}
		}

		if color_at < 0 {
			note = "colour hints between stops are not supported and were skipped"
			continue
		}
		positions: [dynamic]string

		for token, i in tokens do if i != color_at do append(&positions, token)
		if len(positions) == 0 {
			append(&gradient.stops, Stop{color = c})
			continue
		}

		for position in positions {
			pos, pok := stop_position(position, length)
			if !pok {
				note = "stop positions must be % (or px on a fixed-size node)"
				append(&gradient.stops, Stop{color = c})
				continue
			}
			append(&gradient.stops, Stop{color = c, pos = pos})
		}
	}

	if len(gradient.stops) == 0 do return {}, "", false

	if len(gradient.stops) > MAX_GRADIENT_STOPS {
		last := gradient.stops[len(gradient.stops) - 1]
		resize(&gradient.stops, MAX_GRADIENT_STOPS - 1)
		append(&gradient.stops, last)
		note = "gradients keep at most 8 stops"
	}
	return gradient, note, true
}

stop_position :: proc(value: string, length: Maybe(f64)) -> (f64, bool) {
	if pct, ok := is_percent(value); ok do return round4(pct / 100), true
	l, known := length.?
	if !known || l == 0 do return 0, false
	v, ok := lengths_px(Lengths{font_size = 16}, value)
	if !ok do return 0, false
	return round4(v / l), true
}

direction_angle :: proc(words: []string, box: Maybe(Dimensions)) -> (f64, bool) {
	vertical, horizontal: string
	for word in words {
		switch word {
		case "top", "bottom":
			vertical = word
		case "left", "right":
			horizontal = word
		case:
			return 0, false
		}
	}

	switch {
	case horizontal == "":
		if vertical == "top" do return 0, true
		return 180, true
	case vertical == "":
		if horizontal == "right" do return 90, true
		return 270, true
	}

	// Corner directions are perpendicular to the other diagonal, so they depend on the box.
	corner := 45.0
	if size, ok := box.?; ok && size.w > 0 && size.h > 0 {
		corner = math.atan2(size.h, size.w) * 180 / math.PI
	}

	switch {
	case vertical == "top" && horizontal == "right":
		return round2(corner), true
	case vertical == "bottom" && horizontal == "right":
		return round2(180 - corner), true
	case vertical == "bottom" && horizontal == "left":
		return round2(180 + corner), true
	}

	return round2(360 - corner), true
}

// parse_shadows reads a box-shadow list.
parse_shadows :: proc(value: string, l: Lengths, current: Color) -> ([dynamic]Shadow, string, bool) {
	if strings.equal_fold(strings.trim_space(value), "none") do return nil, "", true
	shadows: [dynamic]Shadow
	note: string

	for part in split_top(value, ',') {
		numbers: [dynamic]f64
		shadow := Shadow {
			color = Color{a = 255},
		}
		color_set, inset := false, false

		for token in split_top(part, ' ') {
			low := lower(token)
			if low == "inset" {
				inset = true
				continue
			}
			if low == "currentcolor" {
				shadow.color, color_set = current, true
				continue
			}
			if v, ok := lengths_px(l, token); ok {
				append(&numbers, v)
				continue
			}
			if c, ok := parse_color(token); ok {
				shadow.color, color_set = c, true
				continue
			}
			return nil, "", false
		}

		if len(numbers) < 2 || len(numbers) > 4 do return nil, "", false

		shadow.inset = inset
		if !color_set do shadow.color = current
		shadow.x, shadow.y = numbers[0], numbers[1]
		if len(numbers) > 2 do shadow.blur = max(numbers[2], 0)
		if len(numbers) > 3 do shadow.spread = numbers[3]
		append(&shadows, shadow)
	}

	if len(shadows) > MAX_SHADOWS {
		resize(&shadows, MAX_SHADOWS)
		note = "nodes keep at most 8 shadows"
	}

	return shadows, note, true
}

// css_url reads url(...) and returns its unquoted target.
css_url :: proc(value: string) -> (string, bool) {
	name, args, ok := css_function(value)
	if !ok || name != "url" do return "", false
	return strings.trim(args, `"' `), true
}

// quote_css quotes a CSS string with single quotes, which need no escaping in a style attribute.
quote_css :: proc(s: string) -> string {
	b := strings.builder_make()
	strings.write_byte(&b, '\'')

	for i in 0 ..< len(s) {
		c := s[i]
		if c == '\\' || c == '\'' do strings.write_byte(&b, '\\')
		strings.write_byte(&b, c)
	}

	strings.write_byte(&b, '\'')
	return strings.to_string(b)
}
