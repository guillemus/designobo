package motion

import "core:fmt"
import "core:strconv"
import "core:strings"

Knob :: struct {
	name:    string,
	default: f32,
}

Tunes :: struct {
	values: map[string]f32,
	seen:   map[string]int,
	order:  [dynamic]Knob,
}

@(private = "file")
fallback: Tunes

current: ^Tunes = &fallback

use_tunes :: proc(t: ^Tunes) {
	current = t if t != nil else &fallback
}

tune :: proc(name: string, default: f32) -> f32 {
	t := current
	if name not_in t.seen {
		key := strings.clone(name)
		t.seen[key] = len(t.order)
		append(&t.order, Knob{key, default})
	}
	if v, ok := t.values[name]; ok do return v
	return default
}

tune_value :: proc(t: ^Tunes, name: string) -> (value: f32, set: bool) {
	if v, ok := t.values[name]; ok do return v, true
	if i, ok := t.seen[name]; ok do return t.order[i].default, false
	return 0, false
}

tune_set :: proc(t: ^Tunes, name: string, value: f32) {
	if name in t.values {
		t.values[name] = value
	} else {
		t.values[strings.clone(name)] = value
	}
}

tune_parse :: proc(t: ^Tunes, text: string) {
	for k in t.values do delete(k)
	clear(&t.values)
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		l := line
		if i := strings.index_byte(l, '#'); i >= 0 do l = l[:i]
		l = strings.trim_space(l)
		i := strings.index_any(l, "= \t")
		if i <= 0 do continue
		value, ok := strconv.parse_f32(strings.trim_left(l[i:], "= \t"))
		if !ok do continue
		tune_set(t, l[:i], value)
	}
}

tune_missing :: proc(t: ^Tunes, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	for k in t.order {
		if k.name in t.values do continue
		fmt.sbprintf(&b, "%-20s = %s\n", k.name, number(k.default))
	}
	return strings.to_string(b)
}

number :: proc(x: f32, allocator := context.temp_allocator) -> string {
	s := fmt.aprintf("%.3f", x, allocator = allocator)
	s = strings.trim_right(s, "0")
	s = strings.trim_right(s, ".")
	if s == "-0" || s == "" do return "0"
	return s
}
