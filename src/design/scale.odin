package design

import "core:math"
import "core:strconv"
import "core:strings"

// lengths_scaled is html with the px lengths of its style attributes scaled as a text of size from
// becomes one of size to. Headings of the one become headings of the other.
lengths_scaled :: proc(html: string, from, to: f64) -> string {
	STYLE :: `style="`

	builder := strings.builder_make(0, len(html) + 64)
	rest := html
	for {
		start := strings.index(rest, STYLE)
		if start < 0 do break

		start += len(STYLE)
		length := strings.index_byte(rest[start:], '"')
		if length < 0 do break

		strings.write_string(&builder, rest[:start])
		declarations_scaled(&builder, rest[start:start + length], from, to)
		rest = rest[start + length:]
	}
	strings.write_string(&builder, rest)

	return strings.to_string(builder)
}

@(private = "file")
declarations_scaled :: proc(builder: ^strings.Builder, css: string, from, to: f64) {
	for i := 0; i < len(css); {
		in_word := i > 0 && (is_name_char(css[i - 1]) || css[i - 1] == '#')
		end := i
		for end < len(css) && (css[end] == '.' || css[end] >= '0' && css[end] <= '9') {
			end += 1
		}
		if in_word || end == i || !strings.has_prefix(css[end:], "px") {
			end = max(end, i + 1)
			strings.write_string(builder, css[i:end])
			i = end
			continue
		}

		length, _ := strconv.parse_f64(css[i:end])
		strings.write_string(builder, css_format_number(length_scaled(length, from, to)))
		i = end
	}
}

@(private = "file")
is_name_char :: proc(char: u8) -> bool {
	switch char {
	case 'a' ..= 'z', 'A' ..= 'Z', '0' ..= '9', '_', '.':
		return true
	}
	return false
}

// Whole px, but for lengths so small that rounding would show.
@(private = "file")
SMALL_LENGTH :: 8

@(private = "file")
length_scaled :: proc(length, from, to: f64) -> f64 {
	if level := heading_level(length, from); level > 0 do return heading_size(level, to)

	scaled := length * to / from
	if scaled >= SMALL_LENGTH do return math.round(scaled)

	return math.round(scaled * 10) / 10
}
