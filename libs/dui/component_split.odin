package dui

SPLIT_TAG :: 0x5911
SPLITTER_HIT :: 7

Splitter :: struct {
	label:      string,
	min:        f32,
	max:        f32,
	default:    f32,
	step:       f32,
	secondary:  bool,
	percent:    bool,
	collapsed:  ^bool,
	horizontal: bool,
	key:        u64,
}

@(private)
Split_State :: struct {
	from:      f32,
	from_shut: bool,
	cancelled: bool,
}

@(private)
Splitter_Draw :: struct {
	line:   Color,
	accent: Color,
	strong: bool,
	across: bool,
}

@(private)
splitter_draw :: proc(ui: ^UI, node: ^Node) {
	data := (^Splitter_Draw)(ui.node_extras[node.extra_idx].draw_data)
	rect := node_rect(node)

	thickness: f32 = 1
	color := data.line
	if data.strong {
		thickness = 3
		color = data.accent
	}

	if data.across {
		draw_rect(
			ui,
			{rect.x, rect.y + (rect.h - thickness) / 2, rect.w, thickness},
			color,
			thickness / 2,
		)
	} else {
		draw_rect(
			ui,
			{rect.x + (rect.w - thickness) / 2, rect.y, thickness, rect.h},
			color,
			thickness / 2,
		)
	}
}

splitter :: proc(ui: ^UI, size: ^f32, options: Splitter, loc := #caller_location) -> Result {
	id := make_id(ui, loc, options.key)
	entered := ui.focus == id && options.collapsed != nil && key_pressed(ui, .Enter)
	result := interact(ui, id)
	split, _ := get_state(ui, sub_id(id, SPLIT_TAG), Split_State)

	min_size := options.min
	max_size := options.max
	if options.percent && max_size <= min_size {
		min_size = 0
		max_size = 100
	}

	step: f32 = 10
	if options.percent do step = 1
	if options.step > 0 do step = options.step

	collapsible := options.collapsed != nil
	shut := collapsible && options.collapsed^

	sign: f32 = 1
	if options.secondary do sign = -1

	set_size :: proc(
		size: ^f32,
		collapsed: ^bool,
		value: f32,
		shut: bool,
		min_size, max_size: f32,
	) -> bool {
		next := clamp(value, min_size, max_size)
		was_shut := collapsed != nil && collapsed^
		changed := next != size^ || was_shut != shut
		size^ = next
		if collapsed != nil do collapsed^ = shut

		return changed
	}

	changed := false
	if ui.active == id && ui.pointer.pressed[.Left] {
		split.from = size^
		split.from_shut = shut
		split.cancelled = false
		if ui.pointer.clicks == 2 && options.default > 0 {
			changed = set_size(size, options.collapsed, options.default, false, min_size, max_size)
			split.cancelled = true
		}
	} else if ui.active == id && ui.pointer.down[.Left] && !split.cancelled {
		if key_pressed(ui, .Escape) {
			changed = set_size(
				size,
				options.collapsed,
				split.from,
				split.from_shut,
				min_size,
				max_size,
			)
			split.cancelled = true
		} else if pointer_moved(ui) {
			delta := pointer_pos(ui) - ui.pointer.press_pos
			moved := delta.x
			if options.horizontal do moved = delta.y

			if options.percent {
				span: f32 = 0
				if parent := current_node(ui); parent != nil {
					previous := prev_get(ui, parent.id)
					span = previous.rect.w
					if options.horizontal {
						span = previous.rect.h
					}
				}

				if span > 0 {
					moved = moved / span * 100
				} else {
					moved = 0
				}
			}

			wanted := split.from + sign * moved
			closing := collapsible && wanted < min_size / 2

			set_value := wanted
			if closing do set_value = split.from

			changed = set_size(size, options.collapsed, set_value, closing, min_size, max_size)
		}
	}

	if result.focused {
		less := key_mirrored(ui, .Left)
		more := key_mirrored(ui, .Right)
		if options.horizontal {
			less = .Up
			more = .Down
		}
		if options.secondary {
			less, more = more, less
		}

		for mods in ([2]Mods{{}, {.Shift}}) {
			amount := step * 5
			if mods == {} do amount = step

			if key_pressed(ui, more, mods) {
				changed |= set_size(
					size,
					options.collapsed,
					size^ + amount,
					false,
					min_size,
					max_size,
				)
			}
			if key_pressed(ui, less, mods) {
				changed |= set_size(
					size,
					options.collapsed,
					size^ - amount,
					false,
					min_size,
					max_size,
				)
			}
		}

		if key_pressed(ui, .Home) {
			changed |= set_size(size, options.collapsed, min_size, false, min_size, max_size)
		}
		if key_pressed(ui, .End) {
			changed |= set_size(size, options.collapsed, max_size, false, min_size, max_size)
		}
		if entered {
			changed |= set_size(
				size,
				options.collapsed,
				size^,
				!options.collapsed^,
				min_size,
				max_size,
			)
		}
	}

	if ui.a11y_step_id == id {
		changed |= set_size(
			size,
			options.collapsed,
			size^ + f32(ui.a11y_step) * step,
			false,
			min_size,
			max_size,
		)
		ui.a11y_step_id = 0
	}

	if changed {
		result.changed = true
		ui.dirty = true
	}

	box_cursor: Cursor = .Resize_EW
	if options.horizontal do box_cursor = .Resize_NS

	box := Box {
		clickable = true,
		focusable = true,
		role      = .Separator,
		label     = options.label,
		cursor    = box_cursor,
		key       = options.key,
	}
	if options.horizontal {
		box.width = grow()
		box.height = fixed(SPLITTER_HIT)
	} else {
		box.width = fixed(SPLITTER_HIT)
		box.height = grow()
	}

	node_idx := add_node(ui, id, .Box, box)
	node_a11y := node_a11y_mut(ui, &ui.nodes[node_idx])
	node_a11y.orientation = .Vertical
	if options.horizontal {
		node_a11y.orientation = .Horizontal
	}

	node_a11y.num = f64(size^)
	node_a11y.min = f64(min_size)
	node_a11y.max = f64(max_size)
	if collapsible && options.collapsed^ {
		node_a11y.num = f64(min_size)
	}

	data := new(Splitter_Draw, ui.temp)
	data^ = {
		line   = ui.styles.divider.color,
		accent = ui.styles.field.focus_border,
		strong = result.hovered || ui.active == id || result.focus_visible,
		across = options.horizontal,
	}
	node_set_draw(ui, node_idx, splitter_draw, data)

	ui.last_id = id
	ui.last_node = node_idx
	return result
}
