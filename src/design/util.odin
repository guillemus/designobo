#+feature dynamic-literals
package design

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"

// String and number helpers that behave like the Go standard library the format was first
// written with, so documents, HTML and messages come out the same.

errf :: proc(format: string, args: ..any) -> string {
	return fmt.aprintf(format, ..args)
}

// parse_float is strconv.ParseFloat: decimal only, no underscores, no surrounding space.
parse_float :: proc(s: string) -> (f64, bool) {
	if s == "" do return 0, false
	for i in 0 ..< len(s) {
		c := s[i]
		if c == '_' do return 0, false
		if c == 'x' || c == 'X' do return 0, false
	}
	n: int
	v, ok := strconv.parse_f64(s, &n)
	if n != len(s) do return 0, false
	if !ok && !math.is_inf(v) do return 0, false
	return v, ok
}

// parse_number is a finite number with surrounding space trimmed.
parse_number :: proc(s: string) -> (f64, bool) {
	v, ok := parse_float(strings.trim_space(s))
	if !ok || math.is_nan(v) || math.is_inf(v) do return 0, false
	return v, true
}

// atoi is strconv.Atoi: an optional sign and decimal digits.
atoi :: proc(s: string) -> (int, bool) {
	t := s
	if len(t) > 0 && (t[0] == '+' || t[0] == '-') do t = t[1:]
	if t == "" do return 0, false
	for i in 0 ..< len(t) {
		if t[i] < '0' || t[i] > '9' do return 0, false
	}
	v, ok := strconv.parse_i64_of_base(s, 10)
	return int(v), ok
}

parse_i64 :: proc(s: string) -> (i64, bool) {
	t := s
	if len(t) > 0 && (t[0] == '+' || t[0] == '-') do t = t[1:]
	if t == "" do return 0, false
	for i in 0 ..< len(t) {
		if t[i] < '0' || t[i] > '9' do return 0, false
	}
	return strconv.parse_i64_of_base(s, 10)
}

itoa :: proc(v: int) -> string {
	return fmt.aprintf("%d", v)
}

i64toa :: proc(v: i64) -> string {
	return fmt.aprintf("%d", v)
}

// format_float is strconv.FormatFloat(v, 'f', -1, 64).
format_float :: proc(v: f64) -> string {
	buf: [400]u8
	s := strconv.write_float(buf[:], v, 'f', -1, 64)
	if len(s) > 0 && s[0] == '+' do s = s[1:]
	return strings.clone(s)
}

// json_float is how encoding/json writes a float64.
json_float :: proc(v: f64) -> string {
	a := abs(v)
	if a != 0 && (a < 1e-6 || a >= 1e21) {
		buf: [64]u8
		s := strconv.write_float(buf[:], v, 'e', -1, 64)
		if len(s) > 0 && s[0] == '+' do s = s[1:]
		// e-07 is written e-7.
		out := strings.clone(s)
		if n := len(out); n >= 4 && out[n - 4] == 'e' && out[n - 3] == '-' && out[n - 2] == '0' {
			out = strings.concatenate({out[:n - 2], out[n - 1:]})
		}
		return out
	}
	return format_float(v)
}

round2 :: proc(v: f64) -> f64 {return math.round(v * 100) / 100}
round4 :: proc(v: f64) -> f64 {return math.round(v * 10000) / 10000}

format_number :: proc(v: f64) -> string {
	return format_float(round2(v))
}

px :: proc(v: f64) -> string {
	if v == 0 do return "0"
	return strings.concatenate({format_number(v), "px"})
}

is_space :: proc(r: rune) -> bool {
	return r == ' ' || r == '\t' || r == '\n' || r == '\r' || r == '\f'
}

// fields is strings.Fields: split on Unicode white space.
fields :: proc(s: string) -> [dynamic]string {
	out: [dynamic]string
	start := -1
	for r, i in s {
		if unicode.is_space(r) {
			if start >= 0 {
				append(&out, s[start:i])
				start = -1
			}
		} else if start < 0 {
			start = i
		}
	}
	if start >= 0 do append(&out, s[start:])
	return out
}

// fields_func is strings.FieldsFunc.
fields_func :: proc(s: string, sep: proc(r: rune) -> bool) -> [dynamic]string {
	out: [dynamic]string
	start := -1
	for r, i in s {
		if sep(r) {
			if start >= 0 {
				append(&out, s[start:i])
				start = -1
			}
		} else if start < 0 {
			start = i
		}
	}
	if start >= 0 do append(&out, s[start:])
	return out
}

trim_space :: proc(s: string) -> string {
	return strings.trim_space(s)
}

lower :: proc(s: string) -> string {
	for i in 0 ..< len(s) {
		c := s[i]
		if c >= 0x80 || (c >= 'A' && c <= 'Z') do return strings.to_lower(s)
	}
	return s
}

upper :: proc(s: string) -> string {
	return strings.to_upper(s)
}

equal_fold :: proc(a, b: string) -> bool {
	return strings.equal_fold(a, b)
}

// cut is strings.Cut.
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

has_prefix :: strings.has_prefix
has_suffix :: strings.has_suffix
contains :: strings.contains
index :: strings.index
index_byte :: strings.index_byte

join :: proc(parts: []string, sep: string) -> string {
	return strings.join(parts, sep)
}

concat :: proc(parts: ..string) -> string {
	return strings.concatenate(parts)
}

split :: proc(s, sep: string) -> []string {
	return strings.split(s, sep)
}

trim :: proc(s, cutset: string) -> string {
	return strings.trim(s, cutset)
}

trim_left :: proc(s, cutset: string) -> string {
	return strings.trim_left(s, cutset)
}

trim_right :: proc(s, cutset: string) -> string {
	return strings.trim_right(s, cutset)
}

trim_prefix :: proc(s, prefix: string) -> string {
	return strings.trim_prefix(s, prefix)
}

trim_suffix :: proc(s, suffix: string) -> string {
	return strings.trim_suffix(s, suffix)
}

replace_all :: proc(s, old, new: string) -> string {
	out, _ := strings.replace_all(s, old, new)
	return out
}

repeat :: proc(s: string, n: int) -> string {
	return strings.repeat(s, max(n, 0))
}

rune_count :: proc(s: string) -> int {
	return utf8.rune_count_in_string(s)
}

index_of :: proc(list: []string, s: string) -> int {
	for v, i in list do if v == s do return i
	return -1
}

contains_string :: proc(list: []string, s: string) -> bool {
	return index_of(list, s) >= 0
}

sorted_keys :: proc(m: map[string]$T) -> []string {
	keys := make([]string, len(m))
	i := 0
	for k in m {
		keys[i] = k
		i += 1
	}
	slice.sort(keys)
	return keys
}

clone_map :: proc(m: map[string]$T) -> map[string]T {
	if m == nil do return nil
	out := make(map[string]T, len(m))
	for k, v in m do out[k] = v
	return out
}

clone_array :: proc(a: [dynamic]$T) -> [dynamic]T {
	if a == nil do return nil
	out := make([dynamic]T, len(a))
	copy(out[:], a[:])
	return out
}

// quote is strconv.Quote.
quote :: proc(s: string) -> string {
	b := strings.builder_make()
	strings.write_byte(&b, '"')
	for r in s {
		switch r {
		case '"':
			strings.write_string(&b, `\"`)
		case '\\':
			strings.write_string(&b, `\\`)
		case '\n':
			strings.write_string(&b, `\n`)
		case '\t':
			strings.write_string(&b, `\t`)
		case '\r':
			strings.write_string(&b, `\r`)
		case '\a':
			strings.write_string(&b, `\a`)
		case '\b':
			strings.write_string(&b, `\b`)
		case '\f':
			strings.write_string(&b, `\f`)
		case '\v':
			strings.write_string(&b, `\v`)
		case utf8.RUNE_ERROR:
			strings.write_string(&b, `�`)
		case:
			if r < 0x20 || r == 0x7f {
				fmt.sbprintf(&b, `\x%02x`, r)
			} else if !unicode.is_print(r) {
				if r < 0x10000 do fmt.sbprintf(&b, `\u%04x`, r)
				else do fmt.sbprintf(&b, `\U%08x`, r)
			} else {
				strings.write_rune(&b, r)
			}
		}
	}
	strings.write_byte(&b, '"')
	return strings.to_string(b)
}

runes_string :: proc(r: []rune) -> string {
	b := strings.builder_make()
	for c in r do strings.write_rune(&b, c)
	return strings.to_string(b)
}
