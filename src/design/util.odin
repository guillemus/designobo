package design

import "core:math"
import "core:slice"
import "core:strconv"
import "core:strings"

// css_number reads a CSS number: decimal only, finite, surrounding space trimmed. Unlike
// strconv.parse_f64 it rejects digit separators ("1_000"), hex ("0x10"), inf and nan.
css_number :: proc(s: string) -> (f64, bool) {
	trimmed := strings.trim_space(s)
	for c in transmute([]u8)trimmed {
		is_digit := c >= '0' && c <= '9'
		if !is_digit && c != '.' && c != '+' && c != '-' && c != 'e' && c != 'E' do return 0, false
	}

	parsed_len: int
	value, ok := strconv.parse_f64(trimmed, &parsed_len)
	read_whole := ok && parsed_len == len(trimmed)
	is_finite := !math.is_nan(value) && !math.is_inf(value)
	if !read_whole || !is_finite do return 0, false

	return value, true
}

// css_int reads a CSS integer: an optional sign and decimal digits only.
css_int :: proc(s: string) -> (int, bool) {
	digits := s
	if len(digits) > 0 && (digits[0] == '+' || digits[0] == '-') {
		digits = digits[1:]
	}
	if digits == "" do return 0, false

	for i in 0 ..< len(digits) {
		if digits[i] < '0' || digits[i] > '9' {
			return 0, false
		}
	}

	return strconv.parse_int(s, 10)
}

// css_format_float writes v as a CSS number: the shortest decimal that reads back as v, never
// with an exponent or a + sign.
css_format_float :: proc(v: f64, allocator := context.allocator) -> string {
	buf: [400]u8
	written := strconv.write_float(buf[:], v, 'f', -1, 64, {})
	return strings.clone(written, allocator)
}

round2 :: proc(v: f64) -> f64 {
	return math.round(v * 100) / 100
}

round4 :: proc(v: f64) -> f64 {
	return math.round(v * 10000) / 10000
}

css_format_number :: proc(v: f64, allocator := context.allocator) -> string {
	return css_format_float(round2(v), allocator)
}

css_px :: proc(v: f64, allocator := context.allocator) -> string {
	if v == 0 do return "0"

	number := css_format_number(v, context.temp_allocator)
	return strings.concatenate({number, "px"}, allocator)
}

css_percent :: proc(v: f64, allocator := context.allocator) -> string {
	return strings.concatenate({css_format_number(v, context.temp_allocator), "%"}, allocator)
}

CSS_SPACE :: " \t\n\r\f"

css_is_space :: proc(r: rune) -> bool {
	return r == ' ' || r == '\t' || r == '\n' || r == '\r' || r == '\f'
}

trim_lower :: proc(s: string) -> string {
	return lower(strings.trim_space(s))
}

lower :: proc(s: string) -> string {
	for i in 0 ..< len(s) {
		c := s[i]
		if c >= 0x80 || (c >= 'A' && c <= 'Z') do return lowered(s)
	}

	return s
}

is_ascii :: proc(s: string) -> bool {
	seen: u8
	for i in 0 ..< len(s) {
		seen |= s[i]
	}

	return seen < 0x80
}

@(private = "file")
lowered :: proc(s: string) -> string {
	for i in 0 ..< len(s) {
		if s[i] >= 0x80 do return strings.to_lower(s)
	}

	bytes := make([]u8, len(s))
	for i in 0 ..< len(s) {
		c := s[i]
		bytes[i] = c + ('a' - 'A') if c >= 'A' && c <= 'Z' else c
	}

	return string(bytes)
}

// cut splits s around the first sep.
cut :: proc(s, sep: string) -> (before, after: string, found: bool) {
	if i := strings.index(s, sep); i >= 0 {
		return s[:i], s[i + len(sep):], true
	}

	return s, "", false
}

cut_prefix :: proc(s, prefix: string) -> (string, bool) {
	if strings.has_prefix(s, prefix) {
		return s[len(prefix):], true
	}

	return s, false
}

cut_suffix :: proc(s, suffix: string) -> (string, bool) {
	if strings.has_suffix(s, suffix) {
		return s[:len(s) - len(suffix)], true
	}

	return s, false
}

sorted_keys :: proc(m: map[string]$T) -> []string {
	keys, _ := slice.map_keys(m)
	slice.sort(keys)
	return keys
}

clone_map :: proc(m: map[string]$T) -> map[string]T {
	if m == nil do return nil

	out := make(map[string]T, len(m))
	for key, value in m {
		out[key] = value
	}

	return out
}
