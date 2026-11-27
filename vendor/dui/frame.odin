package dui

import "core:fmt"

MAX_RERUNS :: 4
MAX_UNCULL_RERUNS :: 16
MAX_EVENT_CARRIES :: 2

frame_begin :: proc(ui: ^Context, size: Vec2, time: f64) {
	assert(!ui.in_frame, "dui: begin called twice")
	ui.frame += 1
	ui.previous_time = ui.time
	ui.time = time
	ui.size = size
	ui.in_frame = true
	arena_free_all(&ui.arena)
	clear(&ui.nodes)
	clear(&ui.stack)
	clear(&ui.scopes)
	clear(&ui.seen)
	clear(&ui.traps)
	clear(&ui.groups)
	clear(&ui.layers)
	clear(&ui.focus_order)
	clear(&ui.announce)
	clear(&ui.dismissed)
	ui.dirty = false
	ui.wake_at = 0
	clear(&ui.culled)
	clear(&ui.cull_items)
	clear(&ui.grid_runs)
	clear(&ui.sel_regions)
	clear(&ui.sel_items)
	clear(&ui.sel_pins)
	ui.cursor = .Default
	ui.ime = {}
	ui.menu_mode = false
	ui.layer_order = 0
	ui.inert = 0
	take_events(ui)

	pointer := &ui.pointer
	pointer_changed :=
		pointer.pressed != {} || pointer.released != {} || pointer.wheel != {} || pointer_zoomed(pointer^)
	ui.dirty = len(ui.events) > 0 || pointer_changed || ui.keys_changed
	ui.keys_changed = false
	if ui.dirty || pointer.moved {
		ui.reruns = 0
	}

	for event in ui.events {
		if event.kind != .A11y do continue

		switch event.action {
		case .None:
		case .Press:
			ui.a11y_press = event.target
		case .Show_Menu:
			ui.a11y_press = event.target
			ui.a11y_menu = event.target
		case .Focus:
			set_focus(ui, event.target, true)
		case .Increment:
			ui.a11y_step_id = event.target
			ui.a11y_step = 1
		case .Decrement:
			ui.a11y_step_id = event.target
			ui.a11y_step = -1
		case .Set_Value:
			ui.a11y_value_id = event.target
			ui.a11y_value = event.text
		}
	}

	ui.focus_before = ui.focus
	ui.no_cull = ui.reveal != 0 || ui.focus_by_key || ui.full_next
	ui.full_next = false
	for event in ui.events {
		if event.kind == .Key && event.key == .Tab {
			ui.no_cull = true
		}
	}

	compute_chain(ui)
	process_pointer(ui)
	pick_wheel_target(ui)
	pick_key_scroll(ui)
	drag_frame_begin(ui)

	enter_node(
		ui,
		Id(0x600d),
		{
			width = fixed(size.x),
			height = fixed(size.y),
			text = ui.styles.text,
		},
	)
	evict_shapes(ui)
}

frame_end :: proc(ui: ^Context) -> ^Output {
	if len(ui.stack) != 1 {
		open_count := len(ui.stack) - 1
		innermost := &ui.nodes[ui.stack[open_count]]
		fmt.panicf(
			"dui: %d node(s) left open at end of frame (innermost id %x, label %q)",
			open_count,
			u64(innermost.id),
			innermost.box.label,
		)
	}
	pop(&ui.stack)
	pop(&ui.scopes)
	ui.nodes[0].end = i32(len(ui.nodes) - 1)

	if key_pressed(ui, .Tab) {
		focus_next(ui, false)
	}
	if key_pressed(ui, .Tab, {.Shift}) {
		focus_next(ui, true)
	}

	drag_frame_end(ui)
	gc_states(ui)
	fix_focus(ui)
	carry_events(ui)

	layout(ui)
	after_layout(ui)
	paint_all(ui)
	check_culled(ui)
	ui.previous, ui.current = ui.current, ui.previous
	ui.prev_hits, ui.hits = ui.hits, ui.prev_hits

	clear(&ui.open_layers)
	for layer in ui.layers {
		open_layer := Layer_Prev {
			id          = layer.id,
			anchor      = layer.anchor.to,
			dismissable = layer.dismissable,
			menu        = layer.menu,
			keep_focus  = layer.keep_focus,
		}
		append(&ui.open_layers, open_layer)
	}

	a11y_changed := build_a11y(ui)
	tooltip_frame_end(ui)

	out := &ui.out
	out.commands = ui.commands[:]
	commands_hash := hash_commands(ui)
	out.changed = commands_hash != ui.last_hash || ui.carry_changed || ui.repaint
	ui.repaint = false
	ui.last_hash = commands_hash
	out.cursor = pick_cursor(ui)
	out.ime = ui.ime
	out.a11y = ui.a11y[:]
	out.a11y_changed = a11y_changed || ui.carry_a11y
	out.a11y_focus = ui.focus
	out.announce = ui.announce[:]
	out.clear_color = ui.styles.background
	out.menu = nil
	if ui.native_request.menu != 0 {
		out.menu = &ui.native_request
	}

	old_hot := ui.hot
	compute_chain(ui)
	if ui.pointer.inside && ui.hot != old_hot {
		ui.dirty = true
	}

	if ui.dirty {
		ui.reruns += 1
		uncull_budget_left := len(ui.uncull) > 0 && ui.reruns <= MAX_UNCULL_RERUNS
		out.rerun = ui.reruns <= MAX_RERUNS || uncull_budget_left
	} else {
		ui.reruns = 0
		out.rerun = false
	}
	ui.carry_changed = out.rerun && out.changed
	ui.carry_a11y = out.rerun && out.a11y_changed
	out.wake_at = ui.wake_at

	pointer := &ui.pointer
	pointer.pressed = {}
	pointer.released = {}
	pointer.wheel = {}
	pointer.zoom = 0
	pointer.moved = false
	if ui.active != 0 && !pointer.down[ui.active_button] {
		ui.active = 0
	}

	ui.right_target = 0
	ui.right_click = 0
	ui.a11y_press = 0
	ui.a11y_menu = 0
	ui.native_pick = {}
	ui.a11y_step = 0
	ui.a11y_step_id = 0
	ui.a11y_value_id = 0
	ui.in_frame = false
	return out
}

@(private)
fix_focus :: proc(ui: ^Context) {
	if ui.focus != 0 {
		found := false
		for entry in ui.focus_order {
			if entry.id == ui.focus {
				found = true
				break
			}
		}
		if !found {
			ui.focus = 0
			ui.focus_visible = false
			ui.dirty = true
		}
	}
	if ui.focus == 0 && ui.focus_restore != 0 {
		for entry in ui.focus_order {
			if entry.id == ui.focus_restore {
				set_focus(ui, entry.id, ui.keyboard_mode)
				break
			}
		}
	}
	ui.focus_restore = 0
	for &layer in ui.layers {
		if !layer.autofocus do continue

		layer.autofocus = false

		layer_node := &ui.nodes[layer.node]
		first: Id
		autofocus: Id
		for entry in ui.focus_order {
			if entry.node < layer.node || entry.node > layer_node.end do continue

			wants_autofocus := .Autofocus in ui.nodes[entry.node].flags
			if !entry.tab && !wants_autofocus do continue

			if first == 0 {
				first = entry.id
			}
			if wants_autofocus && autofocus == 0 {
				autofocus = entry.id
			}
		}

		target := first
		if autofocus != 0 {
			target = autofocus
		}

		focus_inside := ui.focus != 0 && node_in_subtree(ui, ui.focus, layer.node)
		if target != 0 && !focus_inside {
			set_focus(ui, target, ui.keyboard_mode)
		}
	}
	if ui.pending_focus != 0 {
		for entry in ui.focus_order {
			if entry.id == ui.pending_focus {
				set_focus(ui, entry.id, ui.keyboard_mode)
				break
			}
		}
		ui.pending_focus = 0
	}
}

@(private)
carry_events :: proc(ui: ^Context) {
	if ui.focus == ui.focus_before {
		clear(&ui.held)
		clear(&ui.held_text)
		consumed := false
		for event in ui.events {
			if event.handled {
				consumed = true
			} else if consumed {
				move_event(event, &ui.held, &ui.held_text)
			}
		}
		return
	}

	carried := make([dynamic]Event, 0, len(ui.held) + len(ui.events), ui.temp)
	for event in ui.held {
		held := event
		#partial switch event.kind {
		case .Text:
			held.text = string(ui.held_text[event.cursor:][:int(event.value)])
		case .Compose:
			held.text = string(ui.held_text[int(event.target):][:int(event.value)])
		}
		move_event(held, &carried, &ui.pending_text)
	}
	clear(&ui.held)
	clear(&ui.held_text)
	for event in ui.events {
		if !event.handled {
			move_event(event, &carried, &ui.pending_text)
		}
	}

	if len(carried) == 0 do return

	inject_at(&ui.pending, 0, ..carried[:])
	ui.dirty = true
}

@(private)
move_event :: proc(event: Event, events: ^[dynamic]Event, text: ^[dynamic]u8) {
	if event.carries >= MAX_EVENT_CARRIES || event.kind == .A11y do return

	moved := event
	moved.carries += 1
	moved.text = ""
	#partial switch event.kind {
	case .Text:
		moved.cursor = len(text)
		append(text, event.text)
	case .Compose:
		moved.target = Id(len(text))
		append(text, event.text)
	}
	append(events, moved)
}

@(private)
node_in_subtree :: proc(ui: ^Context, id: Id, root: i32) -> bool {
	root_node := &ui.nodes[root]
	for node_idx in root ..= root_node.end {
		if ui.nodes[node_idx].id == id {
			return true
		}
	}
	return false
}

@(private)
pick_cursor :: proc(ui: ^Context) -> Cursor {
	if ui.drag.active {
		return .Grabbing
	}

	if ui.active != 0 {
		if previous, ok := ui.previous[ui.active]; ok && previous.cursor != .Default {
			return previous.cursor
		}
	}

	for id in ui.chain {
		previous := ui.previous[id]
		if .Disabled in previous.flags {
			return .Default
		}
		if previous.cursor != .Default {
			return previous.cursor
		}
	}
	return ui.cursor
}
