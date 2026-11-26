package doui

MAX_CHAIN_DEPTH :: 512

is_hovered :: proc(ui: ^Context, id: Id) -> bool {
	if id == 0 {
		return false
	}

	for chain_id in ui.chain {
		if chain_id == id {
			return true
		}
	}
	return false
}

interact :: proc(ui: ^Context, id: Id) -> Result {
	result: Result
	result.id = id
	if previous, ok := ui.previous[id]; ok {
		result.rect = previous.rect
	}
	result.hovered = is_hovered(ui, id)

	if ui.active == id && ui.active_button == .Left {
		result.pressed = ui.pointer.down[.Left]

		no_drag := !ui.drag.active && !ui.drag.cancelled
		if ui.pointer.released[.Left] && result.hovered && no_drag {
			result.clicked = true
			result.double_clicked = ui.pointer.clicks == 2
		}
	}

	if ui.right_click == id {
		result.right_clicked = true
	}

	result.focused = ui.focus == id
	result.focus_visible = result.focused && ui.focus_visible

	if ui.a11y_press == id && id != 0 {
		result.clicked = true
		ui.a11y_press = 0

		previous, has_previous := ui.previous[id]
		can_focus := has_previous && .Focusable in previous.flags && .Disabled not_in previous.flags
		if can_focus && ui.focus != id {
			set_focus(ui, id, true)
			result.focused = true
			result.focus_visible = true
		}
	}

	if result.focused && id != 0 {
		previous := ui.previous[id]
		is_button := .Clickable in previous.flags && .Focusable in previous.flags
		takes_keys := previous.flags & {.Text_Input, .Selectable, .Disabled} != {}
		if is_button && !takes_keys {
			if key_pressed(ui, .Enter) || key_pressed(ui, .Space) {
				result.clicked = true
				result.by_key = true
			}
		}
	}
	return result
}

@(private)
compute_chain :: proc(ui: ^Context) {
	clear(&ui.chain)
	ui.hot = 0
	if !ui.pointer.inside do return

	pointer_pos := ui.pointer.pos
	for hit_idx := len(ui.prev_hits) - 1; hit_idx >= 0; hit_idx -= 1 {
		hit := ui.prev_hits[hit_idx]
		if rect_contains(hit.rect, pointer_pos) {
			ui.hot = hit.id
			break
		}
	}

	id := ui.hot
	for depth := 0; id != 0 && depth < MAX_CHAIN_DEPTH; depth += 1 {
		append(&ui.chain, id)
		previous := ui.previous[id] or_break
		id = previous.parent
	}
}

@(private)
chain_first :: proc(ui: ^Context, want: Node_Flags) -> Id {
	for id in ui.chain {
		previous := ui.previous[id]
		if .Disabled not_in previous.flags && previous.flags & want != {} {
			return id
		}
		if .Layer in previous.flags do break
	}
	return 0
}

in_chain_or_inside :: proc(ui: ^Context, id: Id) -> bool {
	return is_hovered(ui, id)
}

is_inside :: proc(ui: ^Context, id: Id, ancestor: Id) -> bool {
	if ancestor == 0 || id == 0 {
		return false
	}

	current := id
	for depth := 0; current != 0 && depth < MAX_CHAIN_DEPTH; depth += 1 {
		if current == ancestor {
			return true
		}

		previous, ok := ui.previous[current]
		if !ok {
			return false
		}
		current = previous.parent
	}
	return false
}

@(private)
process_pointer :: proc(ui: ^Context) {
	pointer := &ui.pointer
	if pointer.pressed[.Left] || pointer.pressed[.Right] {
		dismiss_outside(ui)
	}

	if pointer.pressed[.Left] {
		click_target := chain_first(ui, {.Clickable})
		focus_target := chain_first(ui, {.Focusable})
		if ui.menu_mode && len(ui.dismissed) > 0 && !inside_any_open_layer(ui) {
			click_target = 0
			focus_target = 0
		}

		ui.active = click_target
		ui.active_button = .Left

		ui.scroll_click = 0
		on_control := false
		for id in ui.chain {
			flags := ui.previous[id].flags
			if .Scroll_Y in flags {
				if !on_control || click_target == sub_id(id, SCROLLBAR_TAG) || click_target == sub_id(id, SCROLLBAR_TAG + 0x100) {
					ui.scroll_click = id
				}
				break
			}
			if .Clickable in flags || .Focusable in flags {
				on_control = true
			}
		}

		if focus_target != 0 {
			set_focus(ui, focus_target, false)
		} else if ui.focus != 0 && !is_hovered(ui, ui.focus) && !chain_has(ui, .No_Blur) {
			set_focus(ui, 0, false)
		}

		if ui.focus != 0 {
			ui.focus_visible = false
		}
	}

	if pointer.pressed[.Right] {
		ui.right_target = chain_first(ui, {.Context_Target})
		ui.right_click = chain_first(ui, {.Clickable})
	}
}

@(private)
inside_any_open_layer :: proc(ui: ^Context) -> bool {
	for layer in ui.open_layers {
		if is_hovered(ui, layer.id) {
			return true
		}
	}
	return false
}

@(private)
chain_has :: proc(ui: ^Context, flag: Node_Flag) -> bool {
	for id in ui.chain {
		if flag in ui.previous[id].flags {
			return true
		}
	}
	return false
}
