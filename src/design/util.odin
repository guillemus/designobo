package design

import "core:math"
import "core:slice"
import "core:strconv"
import "core:strings"

// css_number reads a CSS number: decimal only, finite, surrounding space trimmed. Unlike
// strconv.parse_f64 it rejects digit separators ("1_000"), inf and nan.
css_number :: proc(s: string) -> (f64, bool) {
	t := strings.trim_space(s)
	if strings.contains_rune(t, '_') do return 0, false

	n: int
	v, ok := strconv.parse_f64(t, &n)
	if !ok || n != len(t) || math.is_nan(v) || math.is_inf(v) do return 0, false
	return v, true
}

// css_int reads a CSS integer: an optional sign and decimal digits only.
css_int :: proc(s: string) -> (int, bool) {
	t := s
	if len(t) > 0 && (t[0] == '+' || t[0] == '-') do t = t[1:]
	if t == "" do return 0, false

	for i in 0 ..< len(t) {
		if t[i] < '0' || t[i] > '9' do return 0, false
	}

	return strconv.parse_int(s, 10)
}

// css_format_float writes v as a CSS number: the shortest decimal that reads back as v, never
// with an exponent or a + sign.
css_format_float :: proc(v: f64, allocator := context.allocator) -> string {
	buf: [400]u8
	return strings.clone(strconv.write_float(buf[:], v, 'f', -1, 64, {}), allocator)
}

round2 :: proc(v: f64) -> f64 {return math.round(v * 100) / 100}
round4 :: proc(v: f64) -> f64 {return math.round(v * 10000) / 10000}

css_format_number :: proc(v: f64, allocator := context.allocator) -> string {
	return css_format_float(round2(v), allocator)
}

css_px :: proc(v: f64, allocator := context.allocator) -> string {
	if v == 0 do return "0"
	return strings.concatenate({css_format_number(v, context.temp_allocator), "px"}, allocator)
}

css_is_space :: proc(r: rune) -> bool {
	return r == ' ' || r == '\t' || r == '\n' || r == '\r' || r == '\f'
}

lower :: proc(s: string) -> string {
	for i in 0 ..< len(s) {
		c := s[i]
		if c >= 0x80 || (c >= 'A' && c <= 'Z') do return strings.to_lower(s)
	}
	return s
}

// cut splits s around the first sep.
cut :: proc(s, sep: string) -> (before, after: string, found: bool) {
	if i := strings.index(s, sep); i >= 0 do return s[:i], s[i + len(sep):], true
	return s, "", false
}

cut_prefix :: proc(s, prefix: string) -> (string, bool) {
	if strings.has_prefix(s, prefix) do return s[len(prefix):], true
	return s, false
}

cut_suffix :: proc(s, suffix: string) -> (string, bool) {
	if strings.has_suffix(s, suffix) do return s[:len(s) - len(suffix)], true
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
	for k, v in m do out[k] = v
	return out
}
