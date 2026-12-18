package dui

import "core:fmt"

Time_Field :: struct {
	label:    string,
	disabled: bool,
	key:      u64,
	style:    ^Field_Style,
}

@(private)
Time_Field_State :: struct {
	typed:         [2]u8,
	typed_len:     int,
	typed_segment: int,
}

@(private = "file")
Time_Segment :: enum u8 {
	Hour,
	Minute,
	Period,
}

@(private = "file")
TIME_SEGMENT_NAMES := [Time_Segment]string {
	.Hour   = "Hour",
	.Minute = "Minute",
	.Period = "AM/PM",
}

// Hour and minute segments, plus AM/PM on a 12 hour clock, following the system's hour cycle.
// Left and Right move between them, Up and Down step with wrap, digits fill a segment.
time_field :: proc(
	ui: ^UI,
	value: ^Time_Of_Day,
	options: Time_Field = {},
	loc := #caller_location,
) -> Result {
	style := options.style
	if style == nil {
		style = &ui.styles.field
	}

	id := make_id(ui, loc, options.key)
	result := interact(ui, id)
	field_state, _ := get_state(ui, id, Time_Field_State)
	twelve := ui.system.hour_cycle == 12

	count: int = 2
	if twelve do count = 3

	segment_ids: [Time_Segment]Id
	focused_at := -1
	for segment in Time_Segment {
		segment_ids[segment] = sub_id(id, 0x71e + u64(segment))
		if int(segment) < count && ui.focus == segment_ids[segment] {
			focused_at = int(segment)
		}
	}

	if focused_at != field_state.typed_segment {
		field_state.typed_len = 0
		field_state.typed_segment = focused_at
	}

	old_value := value^
	value.hour = clamp(value.hour, 0, 23)
	value.minute = clamp(value.minute, 0, 59)

	if focused_at >= 0 && !options.disabled {
		segment := Time_Segment(focused_at)
		next_slot := focused_at

		if key_pressed(ui, key_mirrored(ui, .Left)) {
			next_slot = max(focused_at - 1, 0)
		}
		if key_pressed(ui, key_mirrored(ui, .Right)) {
			next_slot = min(focused_at + 1, count - 1)
		}
		if key_pressed(ui, .Up) {
			time_step(value, segment, 1, twelve)
			field_state.typed_len = 0
		}
		if key_pressed(ui, .Down) {
			time_step(value, segment, -1, twelve)
			field_state.typed_len = 0
		}

		for &event in ui.events {
			if event.handled || event.kind != .Text do continue

			event.handled = true
			for typed_char in transmute([]u8)event.text {
				if segment == .Period {
					switch typed_char {
					case 'a', 'A':
						if value.hour >= 12 {
							value.hour -= 12
						}
					case 'p', 'P':
						if value.hour < 12 {
							value.hour += 12
						}
					}
					continue
				}
				if typed_char < '0' || typed_char > '9' do continue

				if field_state.typed_len >= 2 do field_state.typed_len = 0

				field_state.typed[field_state.typed_len] = typed_char
				field_state.typed_len += 1

				typed := 0
				for typed_idx in 0 ..< field_state.typed_len {
					typed = typed * 10 + int(field_state.typed[typed_idx] - '0')
				}

				type_max := 23
				if segment == .Minute {
					type_max = 59
				} else if twelve {
					type_max = 12
				}

				if typed > type_max {
					field_state.typed[0] = typed_char
					field_state.typed_len = 1
					typed = int(typed_char - '0')
				}

				if segment == .Minute {
					value.minute = typed
				} else if twelve {
					if typed >= 1 {
						period_offset := 0
						if value.hour >= 12 do period_offset = 12

						value.hour = typed % 12 + period_offset
					}
				} else {
					value.hour = typed
				}

				if field_state.typed_len >= 2 || typed * 10 > type_max {
					field_state.typed_len = 0
					next_slot = min(focused_at + 1, count - 1)
				}
			}
		}

		if next_slot != focused_at {
			set_focus(ui, segment_ids[Time_Segment(next_slot)], true)
			field_state.typed_len = 0
			field_state.typed_segment = next_slot
		}
	}

	invariant(value.hour >= 0 && value.hour <= 23, "dui: time field hour is out of range")
	invariant(value.minute >= 0 && value.minute <= 59, "dui: time field minute is out of range")

	frame := Box {
		dir = .Row,
		align = .Center,
		gap = 2,
		height = fixed(style.height),
		padding = {style.padding.left, 0, style.padding.right, 0},
		radius = style.radius,
		fill = style.fill,
		border = style.border,
		border_width = style.border_width,
		role = .Group,
		label = options.label,
		text = style.text,
		disabled = options.disabled,
		cursor = .Text,
		hover = {border = style.hover_border},
	}
	if focused_at >= 0 {
		frame.fill = style.focus_fill
		frame.border = style.focus_border
		frame.shadow = {
			color  = style.ring,
			spread = style.ring_spread,
		}
	}

	frame_idx := enter_node(ui, id, frame)

	for segment in Time_Segment {
		if int(segment) >= count do break

		if segment == .Minute {
			sep_idx := add_node(
				ui,
				sub_id(id, 0x71a),
				.Text,
				{text = {color = style.placeholder}},
				{.Hidden_A11y},
			)
			node_text_mut(ui, &ui.nodes[sep_idx]).text = ":"
		}

		segment_id := segment_ids[segment]
		interact(ui, segment_id)
		part, part_min, part_max := time_part(value^, segment, twelve)
		invariant(part >= part_min && part <= part_max, "dui: time field part is outside its range")

		shown: string
		switch segment {
		case .Hour:
			if twelve {
				shown = fmt.tprint(part)
			} else {
				shown = fmt.tprintf("%02d", part)
			}
		case .Minute:
			shown = fmt.tprintf("%02d", part)
		case .Period:
			shown = "PM"
			if value.hour < 12 do shown = "AM"
		}

		segment_box := Box {
			width = fit(24),
			height = fit(24),
			align = .Center,
			justify = .Center,
			padding = {2, 1, 2, 1},
			radius = 3,
			clickable = true,
			focusable = true,
			disabled = options.disabled,
			role = .Spin_Button,
			label = TIME_SEGMENT_NAMES[segment],
			focus = {border = {1, 1, 1, 0}},
			cursor = .Text,
		}
		if ui.focus == segment_id {
			segment_box.fill = style.selection
		}

		segment_idx := enter_node(ui, segment_id, segment_box)
		seg_a11y := node_a11y_mut(ui, &ui.nodes[segment_idx])
		seg_a11y.num = f64(part)
		seg_a11y.min = f64(part_min)
		seg_a11y.max = f64(part_max)
		seg_a11y.value = tclone(ui, shown)

		add_label_text(ui, sub_id(segment_id, 1), shown)
		leave(ui)

		if ui.a11y_step_id == segment_id && !options.disabled {
			ui.a11y_step_id = 0
			time_step(value, segment, ui.a11y_step, twelve)
		}
	}

	node_a11y_mut(ui, &ui.nodes[frame_idx]).value = format_time(
		value^,
		ui.system.hour_cycle,
		ui.temp,
	)
	leave(ui)

	if value^ != old_value {
		result.changed = true
		ui.dirty = true
	}

	ui.last_id = id
	ui.last_node = frame_idx
	return result
}

@(private = "file")
time_part :: proc(
	time: Time_Of_Day,
	segment: Time_Segment,
	twelve: bool,
) -> (
	part, part_min, part_max: int,
) {
	switch segment {
	case .Hour:
		if twelve {
			part = time.hour % 12
			if part == 0 do part = 12

			return part, 1, 12
		}
		return time.hour, 0, 23
	case .Minute:
		return time.minute, 0, 59
	case .Period:
		return time.hour / 12, 0, 1
	}

	return part, part_min, part_max
}

@(private = "file")
time_step :: proc(time: ^Time_Of_Day, segment: Time_Segment, step: int, twelve: bool) {
	switch segment {
	case .Hour:
		if twelve {
			// The hour wraps within its half of the day, as the AM/PM segment owns the other half.
			half := 0
			if time.hour >= 12 do half = 12

			time.hour = half + (time.hour - half + step) %% 12
		} else {
			time.hour = (time.hour + step) %% 24
		}
	case .Minute:
		time.minute = (time.minute + step) %% 60
	case .Period:
		time.hour = (time.hour + 12) % 24
	}
}
