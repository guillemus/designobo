package dui

import "core:fmt"

Split_Button :: struct {
	variant:         Variant,
	size:            Button_Size,
	icon:            Icon,
	disabled:        bool,
	action_disabled: bool,
	menu_label:      string,
	key:             u64,
	style:           ^Button_Style,
}

// Returns the action part's result and the arrow part's result; pass the second to menu.
split_button :: proc(
	ui: ^Context,
	label: string,
	options: Split_Button = {},
	loc := #caller_location,
) -> (
	action: Result,
	more: Result,
) {
	id := make_id(ui, loc, options.key)
	action_id := sub_id(id, 1)
	more_id := sub_id(id, 2)
	action = interact(ui, action_id)
	more = interact(ui, more_id)

	action_off := options.disabled || options.action_disabled
	if action_off do action.clicked = false
	if options.disabled do more.clicked = false

	if action.focused && !options.disabled && key_pressed(ui, .Down) {
		set_focus(ui, more_id, true)
		more.clicked = true
		more.by_key = true
	}

	enter_node(ui, id, {dir = .Row, gap = 1, role = .Group, label = label, key = options.key})

	base := Button {
		variant = options.variant,
		size    = options.size,
		style   = options.style,
	}
	action_box := button_box(ui, base)
	action_box.disabled = action_off
	enter_node(ui, action_id, action_box)

	icon_size := button_style(ui, base).icon_size
	icon_source(ui, action_id, 1, options.icon, "", "", icon_size)
	if len(label) > 0 {
		label_idx := add_node(ui, sub_id(action_id, 2), .Text, {})
		set_text(ui, label_idx, label)
	}
	leave(ui)

	more_box := button_box(ui, base)
	more_box.disabled = options.disabled
	more_box.padding = {}
	button_height := button_style(ui, base).sizes[options.size].height
	more_box.width = fixed(button_height * 0.8)
	more_box.label = options.menu_label
	if more_box.label == "" {
		more_box.label = fmt.tprintf("%s options", label)
	}

	enter_node(ui, more_id, more_box)
	icon_child(ui, more_id, 1, .Chevron_Down, icon_size)
	leave(ui)

	leave(ui)
	ui.last_id = more_id

	return action, more
}
