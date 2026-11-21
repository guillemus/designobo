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

	decl_count := 0
	rest := style
	for _ in next_top(&rest, ';') {
		decl_count += 1
	}
	if decl_count == 0 {
		return nil
	}

	decls := make([dynamic]Decl, 0, decl_count)
	rest = style
	for part in next_top(&rest, ';') {
		prop, value := cut(part, ":") or_continue

		trimmed_prop := strings.trim_space(prop)
		prop = lower(trimmed_prop)
		value = strings.trim_space(value)

		important_start := len(value) - len(IMPORTANT)
		if important_start >= 0 && strings.equal_fold(value[important_start:], IMPORTANT) {
			value = strings.trim_space(value[:important_start])
		}

		if prop == "" {
			continue
		}

		append(&decls, Decl{prop, value})
	}

	return decls
}

@(private = "file")
IMPORTANT :: "!important"

strip_comments :: proc(s: string) -> string {
	if !strings.contains(s, "/*") {
		return s
	}

	remaining := s
	out := strings.builder_make()

	for {
		start := strings.index(remaining, "/*")
		if start < 0 {
			strings.write_string(&out, remaining)
			return strings.to_string(out)
		}

		end_offset := strings.index(remaining[start + 2:], "*/")
		if end_offset < 0 {
			strings.write_string(&out, remaining[:start])
			return strings.to_string(out)
		}

		strings.write_string(&out, remaining[:start])
		strings.write_byte(&out, ' ')
		remaining = remaining[start + 2 + end_offset + 2:]
	}
}

// split_top splits s on sep outside quotes and parentheses; sep ' ' splits on any whitespace.
split_top :: proc(s: string, sep: rune) -> [dynamic]string {
	part_count := 0
	rest := s
	for _ in next_top(&rest, sep) {
		part_count += 1
	}
	if part_count == 0 {
		return nil
	}

	parts := make([dynamic]string, 0, part_count)
	rest = s
	for part in next_top(&rest, sep) {
		append(&parts, part)
	}

	return parts
}

// next_top takes the next part of rest up to sep outside quotes and parentheses, trimmed and
// not empty.
next_top :: proc(rest: ^string, sep: rune) -> (string, bool) {
	assert(sep < 0x80)
	sep_byte := u8(sep)
	split_on_space := sep == ' '

	for len(rest^) > 0 {
		text := rest^
		part_end := len(text)
		next_start := len(text)
		depth := 0
		cursor := 0
		for {
			cursor = top_skip(text, cursor, sep_byte, split_on_space)
			if cursor >= len(text) {
				break
			}

			char := text[cursor]
			if char == '"' || char == '\'' {
				closing_offset := strings.index_byte(text[cursor + 1:], char)
				if closing_offset < 0 {
					cursor = len(text)
				} else {
					cursor = cursor + closing_offset + 2
				}
				continue
			}

			if char == '(' {
				depth += 1
			} else if char == ')' {
				depth = max(depth - 1, 0)
			} else if depth == 0 {
				part_end = cursor
				next_start = cursor + 1
				break
			}

			cursor += 1
		}

		rest^ = text[next_start:]
		if part := strings.trim_space(text[:part_end]); part != "" {
			return part, true
		}
	}

	return "", false
}

@(private = "file")
U8x16 :: #simd[16]u8

@(private = "file")
SIMD_WIDTH :: 16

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
top_skip :: #force_inline proc(s: string, i: int, sep: u8, split_on_space: bool) -> int {
	i := i
	bytes := raw_data(s)
	for i + SIMD_WIDTH <= len(s) {
		chunk := intrinsics.unaligned_load((^U8x16)(&bytes[i]))
		matches :=
			simd.lanes_eq(chunk, splat('"')) |
			simd.lanes_eq(chunk, splat('\'')) |
			simd.lanes_eq(chunk, splat('(')) |
			simd.lanes_eq(chunk, splat(')')) |
			simd.lanes_eq(chunk, splat(sep))
		if split_on_space {
			matches |=
				simd.lanes_eq(chunk, splat(' ')) |
				simd.lanes_eq(chunk, splat('\t')) |
				simd.lanes_eq(chunk, splat('\n')) |
				simd.lanes_eq(chunk | splat(1), splat('\r'))
		}

		if simd.reduce_or(matches) != 0 {
			match_lanes := simd.select(matches, LANES, splat(0xff))
			first_match := int(simd.reduce_min(match_lanes))
			return i + first_match
		}

		i += SIMD_WIDTH
	}

	for ; i < len(s); i += 1 {
		char := s[i]
		is_quote := char == '"' || char == '\''
		is_paren := char == '(' || char == ')'
		is_split_space := split_on_space && css_is_space(rune(char))
		if is_quote || is_paren || char == sep || is_split_space {
			break
		}
	}

	return i
}

// tag_skip is the index of the first quote, < or > from i on, or len(s).
tag_skip :: #force_inline proc(s: string, i: int) -> int {
	i := i
	bytes := raw_data(s)
	for i + SIMD_WIDTH <= len(s) {
		chunk := intrinsics.unaligned_load((^U8x16)(&bytes[i]))
		matches :=
			simd.lanes_eq(chunk, splat('"')) |
			simd.lanes_eq(chunk, splat('\'')) |
			simd.lanes_eq(chunk, splat('<')) |
			simd.lanes_eq(chunk, splat('>'))

		if simd.reduce_or(matches) != 0 {
			match_lanes := simd.select(matches, LANES, splat(0xff))
			first_match := int(simd.reduce_min(match_lanes))
			return i + first_match
		}

		i += SIMD_WIDTH
	}

	for ; i < len(s); i += 1 {
		char := s[i]
		is_quote := char == '"' || char == '\''
		is_angle := char == '<' || char == '>'
		if is_quote || is_angle {
			break
		}
	}

	return i
}

// cut_top cuts s around the first sep outside quotes and parentheses.
cut_top :: proc(s: string, sep: rune) -> (before, after: string, found: bool) {
	depth := 0
	quote: rune
	for char, i in s {
		switch {
		case quote != 0:
			if char == quote {
				quote = 0
			}
		case char == '"' || char == '\'':
			quote = char
		case char == '(':
			depth += 1
		case char == ')':
			depth = max(depth - 1, 0)
		case char == sep && depth == 0:
			return s[:i], s[i + utf8.rune_size(char):], true
		}
	}

	return s, "", false
}

// css_function splits "name(args)" when the whole value is one function call.
css_function :: proc(value: string) -> (name, args: string, ok: bool) {
	open_paren := strings.index_byte(value, '(')
	if open_paren <= 0 || !strings.has_suffix(value, ")") {
		return "", "", false
	}

	words := split_top(value, ' ')
	if len(words) != 1 {
		return "", "", false
	}

	trimmed_name := strings.trim_space(value[:open_paren])
	name = lower(trimmed_name)
	args = strings.trim_space(value[open_paren + 1:len(value) - 1])
	return name, args, true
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
	if strings.contains(value, "url(") || strings.contains(value, "data:") {
		return false
	}

	rest := value
	for len(rest) > 0 {
		separator_index := strings.index_any(rest, " ,/()")
		token := rest
		remaining := ""
		if separator_index >= 0 {
			token = rest[:separator_index]
			remaining = rest[separator_index + 1:]
		}
		rest = remaining

		number_end := len(token)
		for number_end > 0 {
			last := token[number_end - 1]
			is_unit_char := (last >= 'a' && last <= 'z') || last == '%'
			if !is_unit_char {
				break
			}

			number_end -= 1
		}

		number, ok := css_number(token[:number_end])
		if ok && !in_range(number) {
			return true
		}
	}

	return false
}

// lengths_px resolves a length. Bare numbers are read as px, the way agents mean them.
lengths_px :: proc(lengths: Lengths, value: string) -> (f64, bool) {
	px, ok := lengths_raw_px(lengths, value)
	return px, ok && in_range(px)
}

lengths_raw_px :: proc(lengths: Lengths, value: string) -> (f64, bool) {
	trimmed := strings.trim_space(value)
	value := lower(trimmed)

	Unit :: struct {
		suffix: string,
		scale:  f64,
	}
	viewport := lengths.viewport
	units := [?]Unit {
		{"px", 1},
		{"rem", ROOT_FONT_SIZE},
		{"em", lengths.font_size},
		{"vw", viewport.w / 100},
		{"vh", viewport.h / 100},
		{"vmin", min(viewport.w, viewport.h) / 100},
		{"vmax", max(viewport.w, viewport.h) / 100},
		{"pt", 4.0 / 3},
		{"pc", 16},
		{"in", 96},
		{"cm", 96 / 2.54},
		{"mm", 96 / 25.4},
	}

	for unit in units {
		number := cut_suffix(value, unit.suffix) or_continue

		amount, is_number := css_number(number)
		if !is_number {
			return 0, false
		}

		return round2(amount * unit.scale), true
	}

	if number, ok := cut_suffix(value, "%"); ok {
		base, known := lengths.percent.?
		amount, is_number := css_number(number)
		if !known || !is_number {
			return 0, false
		}

		return round2(amount / 100 * base), true
	}

	return css_number(value)
}

// parse_position reads a CSS background-position or object-position in keywords and percentages.
parse_position :: proc(value: string) -> (Position, bool) {
	lower_value := lower(value)
	words := strings.fields(lower_value)
	if len(words) == 0 || len(words) > 2 {
		return {}, false
	}

	Axis_Value :: struct {
		fraction: f64,
		axis:     int, // 0 x, 1 y, -1 either
	}
	read_word :: proc(word: string) -> (Axis_Value, bool) {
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

		if percent, ok := is_percent(word); ok {
			return {percent / 100, -1}, true
		}

		number, is_number := css_number(word)
		if is_number && number == 0 {
			return {0, -1}, true
		}

		return {}, false
	}

	first, first_ok := read_word(words[0])
	if !first_ok {
		return {}, false
	}

	if len(words) == 1 {
		if first.axis == 1 {
			return {0.5, first.fraction}, true
		}

		return {first.fraction, 0.5}, true
	}

	second, second_ok := read_word(words[1])
	same_axis := first.axis >= 0 && first.axis == second.axis
	if !second_ok || same_axis {
		return {}, false
	}

	// Keywords may come in either order ("top left"); other values are x then y.
	if first.axis == 1 || second.axis == 0 {
		if _, first_is_percent := is_percent(words[0]); first_is_percent {
			return {}, false
		}

		return {second.fraction, first.fraction}, true
	}

	return {first.fraction, second.fraction}, true
}

// position_css writes a position with keywords where they are exact.
position_css :: proc(position: Position) -> string {
	axis_word :: proc(fraction: f64, low, high: string) -> string {
		switch fraction {
		case 0:
			return low
		case 0.5:
			return "center"
		case 1:
			return high
		}

		percent := css_format_number(fraction * 100)
		return strings.concatenate({percent, "%"})
	}

	if position == POSITION_CENTER {
		return "center"
	}

	x_word := axis_word(position[0], "left", "right")
	y_word := axis_word(position[1], "top", "bottom")
	return strings.concatenate({x_word, " ", y_word})
}

is_percent :: proc(value: string) -> (f64, bool) {
	trimmed := strings.trim_space(value)
	number, ok := cut_suffix(trimmed, "%")
	if !ok {
		return 0, false
	}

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
	if !ok || name != "linear-gradient" {
		return {}, "", false
	}

	parts := split_top(args, ',')[:]
	if len(parts) == 0 {
		return {}, "", false
	}

	gradient := Linear_Gradient {
		angle = 180,
	}
	first_part := lower(parts[0])
	if direction, is_direction := cut_prefix(first_part, "to "); is_direction {
		direction_words := strings.fields(direction)
		direction_degrees, direction_ok := direction_angle(direction_words[:], box)
		if !direction_ok {
			return {}, "", false
		}

		gradient.angle = direction_degrees
		parts = parts[1:]
	} else if degrees, is_angle := angle(first_part); is_angle {
		gradient.angle = round2(degrees)
		parts = parts[1:]
	}

	line_length: Maybe(f64)
	if size, known := box.?; known {
		radians := gradient.angle * math.PI / 180
		line_length = abs(size.w * math.sin(radians)) + abs(size.h * math.cos(radians))
	}

	note: string
	for part in parts {
		tokens := split_top(part, ' ')
		color_at := -1
		stop_color: Color
		for token, token_index in tokens {
			if token == "currentcolor" || strings.equal_fold(token, "currentColor") {
				stop_color = current
				color_at = token_index
				break
			}

			if parsed, is_color := parse_color(token); is_color {
				stop_color = parsed
				color_at = token_index
				break
			}
		}

		if color_at < 0 {
			note = "colour hints between stops are not supported and were skipped"
			continue
		}

		positions: [dynamic]string
		for token, token_index in tokens {
			if token_index != color_at {
				append(&positions, token)
			}
		}

		if len(positions) == 0 {
			append(&gradient.stops, Stop{color = stop_color})
			continue
		}

		for position in positions {
			stop_pos, is_valid := stop_position(position, line_length)
			if !is_valid {
				note = "stop positions must be % (or px on a fixed-size node)"
				append(&gradient.stops, Stop{color = stop_color})
				continue
			}

			append(&gradient.stops, Stop{color = stop_color, pos = stop_pos})
		}
	}

	if len(gradient.stops) == 0 {
		return {}, "", false
	}

	if len(gradient.stops) > MAX_GRADIENT_STOPS {
		last := gradient.stops[len(gradient.stops) - 1]
		resize(&gradient.stops, MAX_GRADIENT_STOPS - 1)
		append(&gradient.stops, last)
		note = "gradients keep at most 8 stops"
	}

	return gradient, note, true
}

stop_position :: proc(value: string, length: Maybe(f64)) -> (f64, bool) {
	if percent, ok := is_percent(value); ok {
		return round4(percent / 100), true
	}

	line_length, known := length.?
	if !known || line_length == 0 {
		return 0, false
	}

	stop_lengths := Lengths {
		font_size = 16,
	}
	stop_px, is_length := lengths_px(stop_lengths, value)
	if !is_length {
		return 0, false
	}

	return round4(stop_px / line_length), true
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
		if vertical == "top" {
			return 0, true
		}
		return 180, true
	case vertical == "":
		if horizontal == "right" {
			return 90, true
		}
		return 270, true
	}

	// Corner directions are perpendicular to the other diagonal, so they depend on the box.
	corner := 45.0
	size, has_size := box.?
	if has_size && size.w > 0 && size.h > 0 {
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
parse_shadows :: proc(value: string, lengths: Lengths, current: Color) -> ([dynamic]Shadow, string, bool) {
	trimmed := strings.trim_space(value)
	if strings.equal_fold(trimmed, "none") {
		return nil, "", true
	}

	shadows: [dynamic]Shadow
	note: string

	for part in split_top(value, ',') {
		numbers: [dynamic]f64
		shadow := Shadow {
			color = Color{a = 255},
		}
		color_set := false
		inset := false

		for token in split_top(part, ' ') {
			lower_token := lower(token)
			if lower_token == "inset" {
				inset = true
				continue
			}

			if lower_token == "currentcolor" {
				shadow.color = current
				color_set = true
				continue
			}

			if px, ok := lengths_px(lengths, token); ok {
				append(&numbers, px)
				continue
			}

			if color, ok := parse_color(token); ok {
				shadow.color = color
				color_set = true
				continue
			}

			return nil, "", false
		}

		if len(numbers) < 2 || len(numbers) > 4 {
			return nil, "", false
		}

		shadow.inset = inset
		if !color_set {
			shadow.color = current
		}

		shadow.x = numbers[0]
		shadow.y = numbers[1]
		if len(numbers) > 2 {
			shadow.blur = max(numbers[2], 0)
		}
		if len(numbers) > 3 {
			shadow.spread = numbers[3]
		}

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
	if !ok || name != "url" {
		return "", false
	}

	return strings.trim(args, `"' `), true
}

// quote_css quotes a CSS string with single quotes, which need no escaping in a style attribute.
quote_css :: proc(s: string) -> string {
	quoted := strings.builder_make()
	strings.write_byte(&quoted, '\'')

	for i in 0 ..< len(s) {
		char := s[i]
		if char == '\\' || char == '\'' {
			strings.write_byte(&quoted, '\\')
		}
		strings.write_byte(&quoted, char)
	}

	strings.write_byte(&quoted, '\'')
	return strings.to_string(quoted)
}
