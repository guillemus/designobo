package dui

import "core:fmt"
import "core:strconv"
import "core:strings"

// State kept across launches when Config.restore is on: the window frame and full screen,
// scroll positions, and text the app keeps with keep_text.
@(private)
Saved :: struct {
	on:         bool,
	frame:      [4]i32,
	// Window pixels per point when the frame was saved: the display scale on Windows, else 1.
	units:      f32,
	has_frame:  bool,
	fullscreen: bool,
	maximized:  bool,
	scrolls:    map[Id]Vec2,
	rows:       map[Id]Saved_Row,
	texts:      map[string]string,
	applied:    map[string]bool,
	dirty:      bool,
	forgotten:  bool,
}

// Where a rows list was: its first row in view and how far into it, keyed as its scroll.
@(private)
Saved_Row :: struct {
	row:   int,
	inset: f64,
}

// Text that survives a relaunch or crash: the first call puts the saved text in the builder,
// and later changes are saved as they happen. Needs Config.restore.
keep_text :: proc(ui: ^UI, key: string, text: ^strings.Builder) {
	saved := &ui.saved
	if !saved.on do return

	current := strings.to_string(text^)
	if !saved.applied[key] {
		saved.applied[strings.clone(key, ui.allocator)] = true
		old, ok := saved.texts[key]
		if ok && old != current {
			strings.builder_reset(text)
			strings.write_string(text, old)
			ui.dirty = true
			return
		}
	}

	old, had := saved.texts[key]
	unchanged := had && old == current
	absent_and_empty := !had && current == ""
	if unchanged || absent_and_empty do return

	if had {
		delete(old, ui.allocator)
		saved.texts[key] = strings.clone(current, ui.allocator)
	} else {
		saved.texts[strings.clone(key, ui.allocator)] = strings.clone(current, ui.allocator)
	}
	saved.dirty = true
}

// Drops the text keep_text saved under key, for when it was saved to its document.
forget_text :: proc(ui: ^UI, key: string) {
	saved := &ui.saved
	if _, ok := saved.texts[key]; ok {
		removed_key, removed_text := delete_key(&saved.texts, key)
		delete(removed_key, ui.allocator)
		delete(removed_text, ui.allocator)
		saved.dirty = true
	}
}

// Deletes the saved state and stops saving until the next launch, which then starts from the
// defaults.
forget_saved_state :: proc(ui: ^UI) {
	ui.saved.forgotten = true
	ui.saved.dirty = true
}

// Puts a scroll area back where it was once its content is long enough again.
@(private)
saved_scroll_apply :: proc(ui: ^UI, key: Id, scroll_state: ^Scroll_State, max_scroll: Vec2) {
	offset, ok := ui.saved.scrolls[key]
	if !ok do return

	scroll_state.offset = offset
	if max_scroll.x >= offset.x && max_scroll.y >= offset.y {
		delete_key(&ui.saved.scrolls, key)
	}
}

@(private)
saved_parse :: proc(ui: ^UI, data: string) {
	saved := &ui.saved
	invariant(!saved.on, "dui: saved state parsed twice")
	saved.on = true
	saved.scrolls = make(map[Id]Vec2, 16)
	saved.rows = make(map[Id]Saved_Row, 4)
	saved.texts = make(map[string]string, 4)
	saved.applied = make(map[string]bool, 4)
	saved.units = 1
	text := data
	for line in strings.split_lines_iterator(&text) {
		fields := strings.split(line, "\t", context.temp_allocator)
		switch fields[0] {
		case "window":
			if len(fields) < 2 do continue

			parts := strings.split(fields[1], ",", context.temp_allocator)
			if len(parts) != 4 do continue

			for part, part_idx in parts {
				value, _ := strconv.parse_int(part)
				saved.frame[part_idx] = i32(value)
			}
			saved.has_frame = saved.frame[2] > 0 && saved.frame[3] > 0
		case "units":
			if len(fields) < 2 do continue

			if units, ok := strconv.parse_f32(fields[1]); ok && units > 0 do saved.units = units
		case "fullscreen":
			saved.fullscreen = true
		case "maximized":
			saved.maximized = true
		case "scroll":
			if len(fields) < 3 do continue

			id, id_ok := strconv.parse_u64(fields[1], 16)
			x_text, _, y_text := strings.partition(fields[2], ",")
			x, _ := strconv.parse_f32(x_text)
			y, _ := strconv.parse_f32(y_text)
			if id_ok {
				saved.scrolls[Id(id)] = {x, y}
			}
		case "rows":
			if len(fields) < 3 do continue

			id, id_ok := strconv.parse_u64(fields[1], 16)
			row_text, _, inset_text := strings.partition(fields[2], ",")
			row, row_ok := strconv.parse_int(row_text)
			inset, _ := strconv.parse_f64(inset_text)
			if id_ok && row_ok {
				saved.rows[Id(id)] = {row, inset}
			}
		case "text":
			if len(fields) < 3 do continue

			saved.texts[strings.clone(fields[1])] = unescape_saved(fields[2])
		}
	}
}

// The state file's text; frame is the windowed frame, kept while full screen or maximized, in
// window pixels at units per point.
@(private)
saved_format :: proc(
	ui: ^UI,
	frame: [4]i32,
	fullscreen, maximized: bool,
	units: f32 = 1,
) -> string {
	saved := &ui.saved
	builder := strings.builder_make(context.temp_allocator)
	fmt.sbprintf(&builder, "window\t%d,%d,%d,%d\n", frame[0], frame[1], frame[2], frame[3])
	if units != 1 do fmt.sbprintf(&builder, "units\t%v\n", units)
	if fullscreen do strings.write_string(&builder, "fullscreen\n")
	if maximized do strings.write_string(&builder, "maximized\n")

	for key, entry in ui.states {
		if entry.type == Rows_State {
			list := (^Rows_State)(entry.data)
			if list.anchor != 0 || list.inset != 0 {
				fmt.sbprintf(
					&builder,
					"rows\t%x\t%d,%v\n",
					u64(sub_id(list.id, SCROLL_TAG)),
					list.anchor,
					list.inset,
				)
			}
		}
		if entry.type != Scroll_State do continue

		offset := (^Scroll_State)(entry.data).offset
		if offset != {} {
			fmt.sbprintf(&builder, "scroll\t%x\t%v,%v\n", u64(key), offset.x, offset.y)
		}
	}
	for key, value in saved.texts {
		fmt.sbprintf(&builder, "text\t%s\t%s\n", key, escape_saved(value))
	}
	return strings.to_string(builder)
}

@(private)
saved_destroy :: proc(ui: ^UI) {
	saved := &ui.saved
	for key, value in saved.texts {
		delete(key, ui.allocator)
		delete(value, ui.allocator)
	}
	for key in saved.applied {
		delete(key, ui.allocator)
	}
	delete(saved.scrolls)
	delete(saved.rows)
	delete(saved.texts)
	delete(saved.applied)
}

@(private = "file")
escape_saved :: proc(text: string) -> string {
	builder := strings.builder_make(context.temp_allocator)
	for char in text {
		switch char {
		case '\\':
			strings.write_string(&builder, "\\\\")
		case '\n':
			strings.write_string(&builder, "\\n")
		case '\t':
			strings.write_string(&builder, "\\t")
		case '\r':
			strings.write_string(&builder, "\\r")
		case:
			strings.write_rune(&builder, char)
		}
	}
	return strings.to_string(builder)
}

@(private = "file")
unescape_saved :: proc(text: string, allocator := context.allocator) -> string {
	builder := strings.builder_make(allocator)
	escaped := false
	for char in text {
		if escaped {
			switch char {
			case 'n':
				strings.write_byte(&builder, '\n')
			case 't':
				strings.write_byte(&builder, '\t')
			case 'r':
				strings.write_byte(&builder, '\r')
			case:
				strings.write_rune(&builder, char)
			}
			escaped = false
		} else if char == '\\' {
			escaped = true
		} else {
			strings.write_rune(&builder, char)
		}
	}
	return strings.to_string(builder)
}
