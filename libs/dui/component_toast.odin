package dui

import "core:strings"

TOAST_TAG :: Id(0x70a57)
TOAST_DURATION :: 6

Toast :: struct {
	action:   string,
	duration: f64,
	alert:    bool,
	key:      u64,
}

@(private)
Toast_Entry :: struct {
	id:      Id,
	message: string,
	action:  string,
	alert:   bool,
	key:     u64,
	left:    f64,
	paused:  bool,
}

@(private)
Toaster :: struct {
	entries:   [dynamic]Toast_Entry,
	last:      f64,
	serial:    u64,
	return_to: Id,
}

@(private)
toaster_destroy :: proc(ui: ^UI, data: rawptr) {
	toaster := (^Toaster)(data)
	for entry in toaster.entries {
		toast_free(ui, entry)
	}

	delete(toaster.entries)
}

@(private)
toast_free :: proc(ui: ^UI, entry: Toast_Entry) {
	delete(entry.message, ui.allocator)
	delete(entry.action, ui.allocator)
}

@(private)
toaster :: proc(ui: ^UI) -> ^Toaster {
	toaster, fresh := get_state(ui, TOAST_TAG, Toaster, toaster_destroy)
	if fresh {
		toaster.entries = make([dynamic]Toast_Entry, ui.allocator)
		toaster.last = ui.time
	}

	return toaster
}

// Queues a toast; it shows in the next toasts() call and is announced politely, or assertively with alert.
toast :: proc(ui: ^UI, message: string, options: Toast = {}) {
	toaster := toaster(ui)
	toaster.serial += 1

	left: f64 = TOAST_DURATION
	if options.duration > 0 do left = options.duration

	entry := Toast_Entry {
		id      = sub_id(TOAST_TAG, toaster.serial),
		message = strings.clone(message, ui.allocator),
		action  = strings.clone(options.action, ui.allocator),
		alert   = options.alert,
		key     = options.key,
		left    = left,
	}
	append(&toaster.entries, entry)

	announce(ui, message)
	ui.dirty = true
}

// Draws the toast stack in the bottom corner. Returns the key of a toast whose action was used.
toasts :: proc(ui: ^UI) -> (key: u64, acted: bool) {
	toaster := toaster(ui)
	elapsed := max(0, ui.time - toaster.last)
	toaster.last = ui.time
	if len(toaster.entries) == 0 {
		toaster.return_to = 0
		return key, acted
	}

	action_ids := make([dynamic]Id, 0, len(toaster.entries), ui.temp)
	for entry in toaster.entries {
		if entry.action != "" {
			append(&action_ids, sub_id(entry.id, 2))
		}
	}

	focus_inside := false
	for action_id in action_ids {
		focus_inside ||= ui.focus == action_id
	}

	if len(action_ids) > 0 && key_pressed(ui, .F6) {
		if focus_inside {
			set_focus(ui, toaster.return_to, true)
		} else {
			toaster.return_to = ui.focus
			set_focus(ui, action_ids[0], true)
		}
	}

	style := &ui.styles.popover
	layer := Layer_Options {
		anchor = {mode = .Fill},
		passthrough = true,
		keep_focus = true,
		box = {dir = .Column, align = .End, justify = .End, gap = 8, padding = all(16)},
	}
	layer_begin(ui, TOAST_TAG, layer)

	remove_idx := -1
	for &entry, entry_idx in toaster.entries {
		card_id := sub_id(entry.id, 1)
		action_id := sub_id(entry.id, 2)
		focused := ui.focus == action_id
		paused := is_hovered(ui, card_id) || focused || !ui.window_focused

		if focused && key_pressed(ui, .Escape) {
			remove_idx = entry_idx
		}

		// The time since the last frame passed as that frame left it: no frame runs while the
		// pointer moves inside a card.
		if !entry.paused do entry.left -= elapsed
		entry.paused = paused
		if !paused {
			if entry.left <= 0 && remove_idx < 0 {
				remove_idx = entry_idx
			}

			wake(ui, ui.time + max(entry.left, 0.001))
		}

		shown := presence_value(ui, sub_id(entry.id, 3), true)
		card := Box {
			dir = .Row,
			align = .Center,
			gap = 12,
			width = {kind = .Fit, max = 360},
			role = .Status,
			label = entry.message,
			block_pointer = true,
			opacity = max(shown, MIN_OPACITY),
		}
		surface_box(&card, style.surface)
		card.padding = {14, 10, 10, 10}
		enter_node(ui, card_id, card)
		if entry.alert {
			card_node := &ui.nodes[len(ui.nodes) - 1]
			card_node.a11y.role_name = "alert"
		}

		text_idx := add_node(ui, sub_id(entry.id, 4), .Text, {width = grow()})
		set_text(ui, text_idx, entry.message)

		if entry.action != "" {
			result := interact(ui, action_id)
			if ui.active == action_id && ui.pointer.pressed[.Left] && !focus_inside {
				toaster.return_to = ui.focus_before
			}

			button_options := Button {
				variant = .Outline,
				size    = .Small,
			}
			enter_node(ui, action_id, button_box(ui, button_options), {.No_Tab})
			label_idx := add_node(ui, sub_id(action_id, 1), .Text, {})
			set_text(ui, label_idx, entry.action)
			ui.nodes[label_idx].wrap = false
			leave(ui)

			if result.clicked && remove_idx < 0 {
				key = entry.key
				acted = true
				remove_idx = entry_idx
			}
		}
		leave(ui)
	}
	layer_end(ui)

	if remove_idx >= 0 {
		removed := toaster.entries[remove_idx]
		was_focused := ui.focus == sub_id(removed.id, 2)
		toast_free(ui, removed)
		ordered_remove(&toaster.entries, remove_idx)
		if was_focused {
			set_focus(ui, toaster.return_to, ui.focus_visible)
		}

		ui.dirty = true
	}

	return key, acted
}
