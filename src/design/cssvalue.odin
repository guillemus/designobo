package design

import "base:intrinsics"
import "core:fmt"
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
	if decl_count == 0 do return nil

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

		if prop == "" do continue

		append(&decls, Decl{prop, value})
	}

	return decls
}

@(private = "file")
IMPORTANT :: "!important"

strip_comments :: proc(s: string) -> string {
	if !strings.contains(s, "/*") do return s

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
	if part_count == 0 do return nil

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
			if cursor >= len(text) do break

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
		if is_quote || is_angle do break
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
			if char == quote do quote = 0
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
	if len(words) != 1 do return "", "", false

	trimmed_name := strings.trim_space(value[:open_paren])
	name = lower(trimmed_name)
	args = strings.trim_space(value[open_paren + 1:len(value) - 1])
	return name, args, true
}

// Lengths resolves CSS lengths to px for one element.
Lengths :: struct {
	font_size:  f64,
	viewport:   Dimensions,
	// percent is the base that % resolves against, when known.
	percent:    Maybe(f64),
	// ch, ex and lh are the font's 0 advance, x-height and line height in px; 0 when unknown.
	ch, ex, lh: f64,
}

// font_unit is the px of one ch, ex or lh, falling back to CSS's defaults when the font's is unknown.
font_unit :: proc(lengths: Lengths, unit: string) -> f64 {
	switch unit {
	case "ch":
		return lengths.ch if lengths.ch > 0 else lengths.font_size * 0.5
	case "ex":
		return lengths.ex if lengths.ex > 0 else lengths.font_size * 0.5
	case "lh":
		return lengths.lh if lengths.lh > 0 else lengths.font_size * 1.2
	}
	return 0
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
			if !is_unit_char do break

			number_end -= 1
		}

		number, ok := css_number(token[:number_end])
		if ok && !in_range(number) do return true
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
		{"ch", font_unit(lengths, "ch")},
		{"ex", font_unit(lengths, "ex")},
		{"lh", font_unit(lengths, "lh")},
		{"dvw", viewport.w / 100},
		{"svw", viewport.w / 100},
		{"lvw", viewport.w / 100},
		{"dvh", viewport.h / 100},
		{"svh", viewport.h / 100},
		{"lvh", viewport.h / 100},
		{"vw", viewport.w / 100},
		{"vh", viewport.h / 100},
		{"vi", viewport.w / 100},
		{"vb", viewport.h / 100},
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
		if !is_number do return 0, false

		return round2(amount * unit.scale), true
	}

	if strings.has_prefix(value, "calc(") {
		result, ok := eval_math(value, lengths.viewport, font = lengths)
		if ok && result.percent == 0 do return round2(result.value), true
		base, known := lengths.percent.?
		if !ok || !known do return 0, false

		return round2(result.value + result.percent / 100 * base), true
	}

	if number, ok := cut_suffix(value, "%"); ok {
		base, known := lengths.percent.?
		amount, is_number := css_number(number)
		if !known || !is_number do return 0, false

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
	if !first_ok do return {}, false

	if len(words) == 1 {
		if first.axis == 1 {
			return {0.5, first.fraction}, true
		}

		return {first.fraction, 0.5}, true
	}

	second, second_ok := read_word(words[1])
	same_axis := first.axis >= 0 && first.axis == second.axis
	if !second_ok || same_axis do return {}, false

	// Keywords may come in either order ("top left"); other values are x then y.
	if first.axis == 1 || second.axis == 0 {
		if _, first_is_percent := is_percent(words[0]); first_is_percent {
			return {}, false
		}

		return {second.fraction, first.fraction}, true
	}

	return {first.fraction, second.fraction}, true
}

// background_position reads a CSS position as fractions of the free space plus px offsets,
// including lengths, calc() and the edge offset forms such as right 12px center.
background_position :: proc(
	value: string,
	lengths: Lengths,
) -> (
	fraction: Position,
	offset: [2]f64,
	ok: bool,
) {
	Part :: struct {
		fraction, px: f64,
		axis:         int, // 0 x, 1 y, -1 either
		edge:         bool,
	}
	read :: proc(word: string, lengths: Lengths) -> (Part, bool) {
		switch word {
		case "left":
			return {0, 0, 0, true}, true
		case "right":
			return {1, 0, 0, true}, true
		case "top":
			return {0, 0, 1, true}, true
		case "bottom":
			return {1, 0, 1, true}, true
		case "center":
			return {0.5, 0, -1, false}, true
		}

		if percent, is_pct := is_percent(word); is_pct {
			return {percent / 100, 0, -1, false}, true
		}
		if strings.has_prefix(word, "calc(") {
			result, calc_ok := eval_math(word, lengths.viewport, font = lengths)
			return {result.percent / 100, result.value, -1, false}, calc_ok
		}

		px, px_ok := lengths_px(lengths, word)
		return {0, px, -1, false}, px_ok
	}

	words := split_top(lower(strings.trim_space(value)), ' ')
	count := len(words)
	if count == 0 || count > 4 do return

	parts: [dynamic]Part
	parts.allocator = context.temp_allocator
	for i := 0; i < count; i += 1 {
		part := read(words[i], lengths) or_return
		// With three or four values, an edge keyword may take an offset from it.
		if part.edge && count > 2 && i + 1 < count {
			if next, next_ok := read(words[i + 1], lengths);
			   next_ok && next.axis < 0 && next.fraction != 0.5 {
				if part.fraction == 1 {
					part.fraction = 1 - next.fraction
					part.px = -next.px
				} else {
					part.fraction = next.fraction
					part.px = next.px
				}
				i += 1
			}
		}
		append(&parts, part)
	}

	switch len(parts) {
	case 1:
		if parts[0].axis == 1 {
			return {0.5, parts[0].fraction}, {0, parts[0].px}, true
		}
		return {parts[0].fraction, 0.5}, {parts[0].px, 0}, true
	case 2:
		first, second := parts[0], parts[1]
		if first.axis == 1 || second.axis == 0 {
			if first.axis == 0 || second.axis == 1 do return
			first, second = second, first
		}
		return {first.fraction, second.fraction}, {first.px, second.px}, true
	}
	return
}

// background_position_css writes a position with px offsets back as CSS.
background_position_css :: proc(position: Position, offset: [2]f64) -> string {
	if offset == {} do return position_css(position)

	axis_css :: proc(fraction, px: f64) -> string {
		switch {
		case px == 0:
			return css_percent(fraction * 100)
		case fraction == 0:
			return css_px(px)
		}
		sign := " + " if px >= 0 else " - "
		return strings.concatenate(
			{"calc(", css_percent(fraction * 100), sign, css_px(abs(px)), ")"},
		)
	}
	return strings.concatenate(
		{axis_css(position[0], offset[0]), " ", axis_css(position[1], offset[1])},
	)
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

		return css_percent(fraction * 100)
	}

	if position == POSITION_CENTER do return "center"

	x_word := axis_word(position[0], "left", "right")
	y_word := axis_word(position[1], "top", "bottom")
	return strings.concatenate({x_word, " ", y_word})
}

is_percent :: proc(value: string) -> (f64, bool) {
	trimmed := strings.trim_space(value)
	number, ok := cut_suffix(trimmed, "%")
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

// parse_gradient reads a linear, radial or conic gradient, repeating or not. Lengths in em
// resolve against font_size; what depends on the box (corner directions, percentages of it)
// stays relative for the renderer.
parse_gradient :: proc(
	value: string,
	current: Color,
	font_size: f64,
) -> (
	gradient: Gradient,
	note: string,
	ok: bool,
) {
	name, args, is_function := css_function(value)
	if !is_function do return {}, "", false

	base_name, repeating := cut_prefix(name, "repeating-")
	switch base_name {
	case "linear-gradient":
		gradient.kind = .Linear
		gradient.angle = 180
	case "radial-gradient":
		gradient.kind = .Radial
	case "conic-gradient":
		gradient.kind = .Conic
	case:
		return {}, "", false
	}
	gradient.repeating = repeating
	gradient.at = {{50, true}, {50, true}}

	parts := split_top(args, ',')[:]
	if len(parts) == 0 do return {}, "", false

	lengths := Lengths {
		font_size = font_size,
	}
	if !gradient_starts_with_color(parts[0], current) {
		prelude_ok: bool
		prelude_ok, note = gradient_prelude(&gradient, lower(parts[0]), lengths)
		if !prelude_ok do return {}, "", false

		parts = parts[1:]
	}

	for part, part_idx in parts {
		tokens := split_top(part, ' ')
		color_at := -1
		stop_color: Color
		for token, token_index in tokens {
			if parsed, is_color := gradient_color(token, current); is_color {
				stop_color = parsed
				color_at = token_index
				break
			}
		}

		if color_at < 0 {
			hint, hint_ok := gradient_stop_position(gradient.kind, part, lengths)
			before_hint := len(gradient.stops) - 1
			between := before_hint >= 0 && part_idx < len(parts) - 1
			if !hint_ok || !between || gradient.stops[before_hint].hint do return {}, "", false

			hint.hint = true
			append(&gradient.stops, hint)
			continue
		}

		positions := 0
		for token, i in tokens {
			if i == color_at do continue

			stop, stop_ok := gradient_stop_position(gradient.kind, token, lengths)
			if !stop_ok {
				note = "stop positions are % or lengths (angles in conic gradients)"
				continue
			}

			stop.color = stop_color
			append(&gradient.stops, stop)
			positions += 1
		}

		if positions == 0 {
			append(&gradient.stops, Stop{color = stop_color})
		}
	}

	if len(gradient.stops) == 0 do return {}, "", false

	if len(gradient.stops) > MAX_GRADIENT_STOPS {
		last := gradient.stops[len(gradient.stops) - 1]
		resize(&gradient.stops, MAX_GRADIENT_STOPS - 1)
		append(&gradient.stops, last)
		note = fmt.aprintf("gradients keep at most %d stops", MAX_GRADIENT_STOPS)
	}

	return gradient, note, true
}

gradient_color :: proc(token: string, current: Color) -> (Color, bool) {
	if strings.equal_fold(token, "currentcolor") do return current, true

	return parse_color(token)
}

gradient_starts_with_color :: proc(part: string, current: Color) -> bool {
	tokens := split_top(part, ' ')
	if len(tokens) == 0 do return false

	_, is_color := gradient_color(tokens[0], current)
	if is_color do return true

	// A stop may put its position first: "10% red".
	if len(tokens) == 2 {
		_, second_is_color := gradient_color(tokens[1], current)
		return second_is_color
	}

	return false
}

// gradient_prelude reads what comes before the stops: a direction, shape, size or centre.
gradient_prelude :: proc(
	gradient: ^Gradient,
	prelude: string,
	lengths: Lengths,
) -> (
	bool,
	string,
) {
	words := split_top(prelude, ' ')
	note: string

	// "in oklab" and the like name the colour space stops mix in.
	if in_at := slice_index(words[:], "in"); in_at >= 0 {
		end := min(in_at + 2, len(words))
		space := words[in_at + 1] if in_at + 1 < len(words) else ""
		switch space {
		case "srgb":
		case "oklab", "lab":
			gradient.space = .Oklab
		case "oklch", "lch":
			gradient.space = .Oklch
			if end < len(words) && end + 1 < len(words) && words[end + 1] == "hue" {
				end += 2
			}
		case "srgb-linear":
			gradient.space = .Linear_Srgb
		case:
			note = "gradients mix colours in srgb, srgb-linear, oklab or oklch; srgb was used"
		}
		remove_range(&words, in_at, end)
	}

	if len(words) == 0 do return true, note

	switch gradient.kind {
	case .Linear:
		if words[0] == "to" {
			corner, angle_degrees, direction_ok := direction_of(words[1:])
			if !direction_ok do return false, ""

			gradient.corner = corner
			gradient.angle = angle_degrees
			return true, note
		}

		if len(words) != 1 do return false, ""

		degrees, is_angle := angle(words[0])
		if !is_angle do return false, ""

		gradient.angle = round2(degrees)
		return true, note

	case .Conic:
		for i := 0; i < len(words); i += 1 {
			switch words[i] {
			case "from":
				if i + 1 >= len(words) do return false, ""

				degrees, is_angle := angle(words[i + 1])
				if !is_angle do return false, ""

				gradient.angle = round2(degrees)
				i += 1
			case "at":
				at, at_ok := gradient_position(words[i + 1:], lengths)
				if !at_ok do return false, ""

				gradient.at = at
				return true, note
			case:
				return false, ""
			}
		}
		return true, note

	case .Radial:
		sizes: [dynamic]Length
		for i := 0; i < len(words); i += 1 {
			word := words[i]
			switch word {
			case "circle":
				gradient.circle = true
			case "ellipse":
			case "closest-side":
				gradient.extent = .Closest_Side
			case "closest-corner":
				gradient.extent = .Closest_Corner
			case "farthest-side":
				gradient.extent = .Farthest_Side
			case "farthest-corner":
				gradient.extent = .Farthest_Corner
			case "at":
				at, at_ok := gradient_position(words[i + 1:], lengths)
				if !at_ok do return false, ""

				gradient.at = at
				i = len(words)
			case:
				if percent, is_pct := is_percent(word); is_pct {
					append(&sizes, Length{percent, true})
					continue
				}

				px, is_px := lengths_px(lengths, word)
				if !is_px || px < 0 do return false, ""

				append(&sizes, Length{px, false})
			}
		}

		switch len(sizes) {
		case 0:
		case 1:
			if sizes[0].percent do return false, ""

			gradient.circle = true
			gradient.extent = .Sized
			gradient.radius = {sizes[0], sizes[0]}
		case 2:
			if gradient.circle do return false, ""

			gradient.extent = .Sized
			gradient.radius = {sizes[0], sizes[1]}
		case:
			return false, ""
		}
		return true, note
	}

	return false, ""
}

slice_index :: proc(words: []string, word: string) -> int {
	for candidate, i in words {
		if candidate == word do return i
	}

	return -1
}

// gradient_position reads a centre: one or two keywords, percentages or lengths.
gradient_position :: proc(words: []string, lengths: Lengths) -> ([2]Length, bool) {
	if len(words) == 0 || len(words) > 2 do return {}, false

	read :: proc(word: string, lengths: Lengths) -> (Length, int, bool) {
		switch word {
		case "left":
			return {0, true}, 0, true
		case "right":
			return {100, true}, 0, true
		case "top":
			return {0, true}, 1, true
		case "bottom":
			return {100, true}, 1, true
		case "center":
			return {50, true}, -1, true
		}

		if percent, ok := is_percent(word); ok {
			return {percent, true}, -1, true
		}

		px, ok := lengths_px(lengths, word)
		return {px, false}, -1, ok
	}

	at := [2]Length{{50, true}, {50, true}}
	first, first_axis, first_ok := read(words[0], lengths)
	if !first_ok do return {}, false

	if len(words) == 1 {
		at[max(first_axis, 0)] = first
		return at, true
	}

	second, second_axis, second_ok := read(words[1], lengths)
	if !second_ok do return {}, false

	if first_axis == 1 || second_axis == 0 {
		if first_axis == 0 || second_axis == 1 do return {}, false

		return {second, first}, true
	}

	return {first, second}, true
}

gradient_stop_position :: proc(
	kind: Gradient_Kind,
	token: string,
	lengths: Lengths,
) -> (
	Stop,
	bool,
) {
	if percent, ok := is_percent(token); ok {
		return Stop{pos = round4(percent / 100)}, true
	}

	if kind == .Conic {
		degrees, is_angle := angle(token)
		if !is_angle do return {}, false

		return Stop{pos = round4(degrees / 360)}, true
	}

	px, is_length := lengths_px(lengths, token)
	if !is_length do return {}, false

	if px == 0 do return Stop{pos = 0}, true

	return Stop{pos = round4(px), px = true}, true
}

// direction_of reads the words after "to": a side has an angle, a corner takes its angle from
// the box it paints (Gradient.corner); 45 degree multiples until then.
direction_of :: proc(words: []string) -> ([2]i8, f64, bool) {
	vertical, horizontal: i8
	for word in words {
		switch word {
		case "top":
			vertical = -1
		case "bottom":
			vertical = 1
		case "left":
			horizontal = -1
		case "right":
			horizontal = 1
		case:
			return {}, 0, false
		}
	}

	switch {
	case vertical == 0 && horizontal == 0:
		return {}, 0, false
	case horizontal == 0:
		return {}, 0 if vertical < 0 else 180, true
	case vertical == 0:
		return {}, 90 if horizontal > 0 else 270, true
	}

	corner := [2]i8{horizontal, vertical}
	return corner, corner_angle(corner, 1, 1), true
}

// corner_angle is the CSS angle of a gradient to corner across a w*h box: perpendicular to
// the diagonal between the other two corners.
corner_angle :: proc(corner: [2]i8, w, h: f64) -> f64 {
	toward := 45.0
	if w > 0 && h > 0 do toward = math.atan2(h, w) * 180 / math.PI

	switch corner {
	case {1, -1}:
		return round2(toward)
	case {1, 1}:
		return round2(180 - toward)
	case {-1, 1}:
		return round2(180 + toward)
	}

	return round2(360 - toward)
}

// parse_shadows reads a box-shadow list.
parse_shadows :: proc(
	value: string,
	lengths: Lengths,
	current: Color,
) -> (
	[dynamic]Shadow,
	string,
	bool,
) {
	trimmed := strings.trim_space(value)
	if strings.equal_fold(trimmed, "none") do return nil, "", true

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
		if !color_set do shadow.color = current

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
	if !ok || name != "url" do return "", false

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
