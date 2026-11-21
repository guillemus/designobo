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
fallback_tunes: Tunes

current_tunes: ^Tunes = &fallback_tunes

use_tunes :: proc(tunes: ^Tunes) {
	current_tunes = &fallback_tunes
	if tunes != nil {
		current_tunes = tunes
	}
}

tune :: proc(name: string, default: f32) -> f32 {
	tunes := current_tunes
	if name not_in tunes.seen {
		key := strings.clone(name)
		tunes.seen[key] = len(tunes.order)
		append(&tunes.order, Knob{key, default})
	}

	value := tunes.values[name] or_else default

	return value
}

tune_value :: proc(tunes: ^Tunes, name: string) -> (value: f32, set: bool) {
	if stored, ok := tunes.values[name]; ok {
		return stored, true
	}
	if knob_index, ok := tunes.seen[name]; ok {
		return tunes.order[knob_index].default, false
	}

	return 0, false
}

tune_set :: proc(tunes: ^Tunes, name: string, value: f32) {
	if name in tunes.values {
		tunes.values[name] = value
	} else {
		tunes.values[strings.clone(name)] = value
	}
}

tune_parse :: proc(tunes: ^Tunes, source: string) {
	for key in tunes.values {
		delete(key)
	}
	clear(&tunes.values)

	rest := source
	for line in strings.split_lines_iterator(&rest) {
		setting := line
		if comment_start := strings.index_byte(setting, '#'); comment_start >= 0 {
			setting = setting[:comment_start]
		}
		setting = strings.trim_space(setting)

		name_end := strings.index_any(setting, "= \t")
		if name_end <= 0 {
			continue
		}

		value_text := strings.trim_left(setting[name_end:], "= \t")
		value := strconv.parse_f32(value_text) or_continue

		tune_set(tunes, setting[:name_end], value)
	}
}

tune_missing :: proc(tunes: ^Tunes, allocator := context.temp_allocator) -> string {
	builder := strings.builder_make(allocator)
	for knob in tunes.order {
		if knob.name in tunes.values {
			continue
		}
		fmt.sbprintf(&builder, "%-20s = %s\n", knob.name, number(knob.default))
	}

	return strings.to_string(builder)
}

number :: proc(x: f32, allocator := context.temp_allocator) -> string {
	formatted := fmt.aprintf("%.3f", x, allocator = allocator)
	formatted = strings.trim_right(formatted, "0")
	formatted = strings.trim_right(formatted, ".")
	if formatted == "-0" || formatted == "" {
		return "0"
	}

	return formatted
}
