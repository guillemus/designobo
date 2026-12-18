package dui

Segmented :: struct {
	label:         string,
	disabled:      bool,
	off:           bit_set[0 ..< 64;u64],
	segment_width: f32,
	// The track's width; segments grow to fill it unless segment_width is set.
	width:         Size,
	key:           u64,
	style:         ^Tabs_Style,
}

@(private)
segments :: proc(
	ui: ^UI,
	labels: []string,
	options: Segmented,
	multi: bool,
	is_on: proc(data: rawptr, idx: int) -> bool,
	data: rawptr,
	loc := #caller_location,
) -> (
	id: Id,
	picked: int,
	moved: int,
) {
	style := options.style
	if style == nil {
		style = &ui.styles.tabs
	}

	id = make_id(ui, loc, options.key)
	picked = -1
	moved = -1

	track_role := Role.Radio_Group
	if multi do track_role = .Group

	track := Box {
		dir   = .Row,
		gap   = style.list_gap,
		role  = track_role,
		label = options.label,
		width = options.width,
	}
	surface_box(&track, style.list)
	enter_node(ui, id, track)
	roving_begin(ui, id)

	pressed_here := false
	for _, idx in labels {
		pressed_here ||= ui.active == sub_id(id, u64(idx) + 100)
	}

	segment_ids := make([]Id, len(labels), ui.temp)
	for label, idx in labels {
		segment_id := sub_id(id, u64(idx) + 100)
		segment_ids[idx] = segment_id
		disabled := options.disabled || idx in options.off
		result := interact(ui, segment_id)
		released_here := pressed_here && let_go(ui, .Left) && pointer_over(ui, segment_id)
		// A key or assistive technology picks even while the pointer holds another segment.
		not_pointer := result.by_key || ui.a11y_clicked == segment_id
		if !disabled && (released_here || (result.clicked && (!pressed_here || not_pointer))) {
			picked = idx
		}

		checked := is_on(data, idx)
		text := style.text

		box_role := Role.Radio
		if multi do box_role = .Checkbox

		box := Box {
			dir = .Row,
			align = .Center,
			justify = .Center,
			padding = style.tab_padding,
			radius = style.tab_radius,
			clickable = true,
			focusable = true,
			disabled = disabled,
			role = box_role,
			cursor = .Pointer,
			hover = {text = style.hover_text},
		}
		if options.segment_width > 0 {
			box.width = fixed(options.segment_width)
		} else if options.width != {} {
			box.width = grow()
		}

		outline := style.segment_border
		outlined := outline.a > 0 && (checked || ui.system.more_contrast)
		if outlined || ui.system.forced_colors {
			box.border = style.text.color
			if outline.a > 0 do box.border = outline
			box.border_width = 1
		}

		if checked {
			box.fill = style.selected_fill
			box.shadow = style.selected_shadow
			text.color = style.selected_text
			box.hover = {}
		}
		box.text = text

		node_idx := enter_node(ui, segment_id, box, {.Roving_Item})
		seg_a11y := node_a11y_mut(ui, &ui.nodes[node_idx])
		if checked {
			seg_a11y.states += {.Checked}
			if !multi do mark_stop(ui, segment_id)
		}
		seg_a11y.label = tclone(ui, label)

		label_idx := add_label_text(ui, sub_id(segment_id, 1), label)

		truncated := false
		if options.segment_width > 0 {
			ui.nodes[label_idx].bits += {.Clip}
			ui.nodes[label_idx].flags += {.Clip}
			inner := options.segment_width - style.tab_padding.left - style.tab_padding.right
			truncated = measure_text(ui, label, text) > inner
		}
		leave(ui)

		if truncated {
			ui.last_id = segment_id
			tooltip(ui, label, {key = u64(idx)})
		}
	}

	focused_member := roving_end(ui, id, {horizontal = true, loop = true, home_end = true})
	for segment_id, idx in segment_ids {
		if segment_id == focused_member do moved = idx
	}

	leave(ui)
	ui.last_id = id
	return id, picked, moved
}

segmented :: proc(
	ui: ^UI,
	value: ^int,
	labels: []string,
	options: Segmented = {},
	loc := #caller_location,
) -> Result {
	is_on :: proc(data: rawptr, idx: int) -> bool {
		return (^int)(data)^ == idx
	}

	id, picked, moved := segments(ui, labels, options, false, is_on, value, loc)
	result := Result {
		id = id,
	}
	if moved >= 0 do picked = moved

	if picked >= 0 && picked != value^ {
		value^ = picked
		result.changed = true
		ui.dirty = true
	}

	return result
}

segmented_multi :: proc(
	ui: ^UI,
	values: []bool,
	labels: []string,
	options: Segmented = {},
	loc := #caller_location,
) -> Result {
	is_on :: proc(data: rawptr, idx: int) -> bool {
		values := (^[]bool)(data)^
		return idx < len(values) && values[idx]
	}

	values := values
	id, picked, _ := segments(ui, labels, options, true, is_on, &values, loc)
	result := Result {
		id = id,
	}
	if picked >= 0 && picked < len(values) {
		values[picked] = !values[picked]
		result.changed = true
		ui.dirty = true
	}

	return result
}
