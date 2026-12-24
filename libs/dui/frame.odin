package dui

import "core:fmt"
import "core:strconv"
import "core:strings"

MAX_RERUNS :: 4
MAX_UNCULL_RERUNS :: 16
MAX_EVENT_CARRIES :: 2

@(private)
shrink_discard :: proc(arr: ^[dynamic]$T, used, min_cap: int) {
	c := cap(arr^)
	if c > min_cap && c > 4 * max(used, min_cap) {
		new_cap := max(min_cap, used * 2)
		alloc := arr.allocator
		delete(arr^)
		arr^ = make([dynamic]T, 0, new_cap, alloc)
	}
}

@(private)
shrink_keep :: proc(arr: ^[dynamic]$T, min_cap: int) {
	c := cap(arr^)
	n := len(arr^)
	if c > min_cap && c > 4 * max(n, min_cap) {
		new_cap := max(min_cap, n * 2)
		fresh := make([dynamic]T, n, new_cap, arr.allocator)
		copy(fresh[:], arr[:])
		delete(arr^)
		arr^ = fresh
	}
}

@(private)
shrink_frame_buffers :: proc(ui: ^UI) {
	nodes_used := len(ui.nodes)
	oversized :=
		(cap(ui.nodes) > 4096 && cap(ui.nodes) > 4 * max(nodes_used, 1024)) ||
		(len(ui.seen) > 4096 && len(ui.seen) > 4 * max(ui.seen_used, 1024))
	if !oversized {
		ui.shrink_streak = 0
		return
	}

	ui.shrink_streak += 1
	if ui.shrink_streak < 3 do return
	ui.shrink_streak = 0

	shrink_discard(&ui.nodes, nodes_used, 1024)
	shrink_discard(&ui.node_extras, len(ui.node_extras), 128)
	shrink_discard(&ui.node_texts, len(ui.node_texts), 256)
	shrink_discard(&ui.node_a11ys, len(ui.node_a11ys), 128)
	shrink_discard(&ui.current, len(ui.previous), 1024)
	ui.prev_gen += 1
	shrink_discard(&ui.a11y_hashes, len(ui.a11y_hashes), 256)
	shrink_discard(&ui.commands, len(ui.commands), 1024)
	shrink_discard(&ui.hits, len(ui.prev_hits), 256)
	shrink_discard(&ui.focus_order, len(ui.focus_order), 128)
	shrink_keep(&ui.previous, 1024)
	shrink_keep(&ui.prev_hits, 256)
	// Assistive technology's presses are looked up in it as the frame begins.
	shrink_keep(&ui.a11y, 256)

	if cap(ui.prev_index) > 4096 && cap(ui.prev_index) > 4 * max(len(ui.previous), 1024) {
		alloc := ui.prev_index.allocator
		delete(ui.prev_index)
		ui.prev_index = make(map[Id]i32, max(1024, len(ui.previous) * 2), alloc)
		for entry, at in ui.previous {
			if entry.id != 0 do ui.prev_index[entry.id] = i32(at)
		}
	}

	if len(ui.seen) > 4096 && len(ui.seen) > 4 * max(ui.seen_used, 1024) {
		target := 1024
		need := max(1024, (ui.seen_used * 10) / 6 + 64)
		for target < need do target *= 2
		if target < len(ui.seen) {
			delete(ui.seen, ui.allocator)
			ui.seen = make([]Seen_Slot, target, ui.allocator)
		}
	}
}

frame_begin :: proc(ui: ^UI, size: Vec2, time: f64) {
	assert(!ui.in_frame, "dui: begin called twice")
	starts := !ui.out.rerun
	shrink_frame_buffers(ui)
	ui.frame += 1
	ui.previous_time = ui.time
	ui.time = time
	ui.size = size
	ui.in_frame = true
	arena_free_all(&ui.arena)
	ui.scroll_nodes = make([dynamic]i32, 0, 8, ui.temp)
	ui.memo_nodes = make([dynamic]i32, 0, 8, ui.temp)
	ui.prev_same = make([dynamic][2]int, 0, 4, ui.temp)
	ui.str_cur = nil
	ui.str_rem = 0
	ui.tl_cur = nil
	ui.tl_rem = 0
	app_menu_begin(ui)
	clear(&ui.nodes)
	clear(&ui.node_extras)
	clear(&ui.node_texts)
	clear(&ui.node_a11ys)
	clear(&ui.stack)
	clear(&ui.style_stack)
	clear(&ui.scopes)
	clear(&ui.cull_stack)
	clear(&ui.memo_stack)
	ui.focus_ancestors.of = 0
	ui.active_ancestors.of = 0
	seen_reset(ui)
	clear(&ui.traps)
	clear(&ui.groups)
	ui.group_starts = nil
	ui.roving_every = 0
	clear(&ui.layers)
	clear(&ui.focus_order)
	clear(&ui.announce)
	ui.selection_note = {}
	clear(&ui.dismissed)
	ui.dirty = false
	ui.has_gpu_region = false
	ui.wake_at = 0
	ui.awaited_at = 0
	// Hover comes back when the scroll settles, with or without a pointer move.
	if time < ui.scroll_busy_until {
		ui.wake_at = ui.scroll_busy_until
		ui.awaited_at = ui.scroll_busy_until
	}
	ui.next_frame = false
	clear(&ui.hidden_states)
	clear(&ui.memo_states)
	ui.cursor_region = 0
	ui.cursor_items = nil
	ui.cursor_held = false
	ui.cull_items, ui.prev_cull_items = ui.prev_cull_items, ui.cull_items
	clear(&ui.cull_items)
	ui.focus_search.row = 0
	// Replayed, a part has no nodes to tell where in it the control that is gone was.
	if ui.focus_search.waits {
		for ancestor in ui.focus_search.ancestors do memo_invalidate(ui, ancestor)
	}
	ui.rem_cursor = 0
	clear(&ui.grid_runs)
	clear(&ui.sel_regions)
	clear(&ui.sel_items)
	clear(&ui.sel_pins)
	clear(&ui.shell.drag_areas)
	ui.cursor = .Default
	ui.drag_over_cursor = .Default
	ui.ime = {}
	ui.text_region_last = ui.text_region
	ui.text_region = 0
	ui.menu_mode = false
	ui.closes_tab = false
	ui.layer_order = 0
	ui.inert = 0
	ui.submit_from = ui.submit_next
	ui.submit_carried = ui.submit_next != 0
	ui.submit_next = 0
	ui.label_focus = false
	// A rerun adds to what the pass before it asked.
	if !ui.out.rerun do watch_begin(ui)
	take_events(ui)
	touch_frame(ui)

	pointer := &ui.pointer
	// A wheel over a scroll area takes effect before the build: pick_wheel_target decides.
	acted := pointer^
	acted.wheel = {}
	ui.dirty = len(ui.events) > 0 || pointer_acted(acted) || ui.keys_changed
	ui.keys_changed = false
	if starts do remeasure_begin(ui, ui.dirty)
	shell_frame_begin(ui)
	if ui.dirty || pointer.raw_moved {
		ui.reruns = 0
	}

	for event in ui.events {
		if event.kind != .A11y do continue

		// AT acts only on what it can see: nodes in the last tree, not disabled unless only focusing.
		seen, visible := a11y_seen(ui, event.target)
		if !visible do continue

		disabled := .Disabled in seen.states
		if disabled && event.action != .Focus {
			continue
		}

		edits := A11y_Actions{.Set_Value, .Increment, .Decrement, .Insert}
		if .Read_Only in seen.states && event.action in edits {
			continue
		}

		// Editing or selecting text from AT moves keyboard focus into the field, as on macOS.
		is_text_field :=
			seen.role in bit_set[Role]{.Text_Field, .Text_Area, .Password_Field, .Search_Field}
		is_combobox := seen.role == .Combobox && seen.autocomplete != .None
		text_role := is_text_field || is_combobox
		focus_edits := A11y_Actions{.Set_Value, .Select, .Insert}
		if text_role && .Focusable in seen.states && event.action in focus_edits {
			set_focus(ui, event.target, false)
		}

		switch event.action {
		case .None:
		case .Press:
			ui.a11y_press = event.target
		case .Show_Menu:
			if seen.states & {.Has_Popup, .Has_Menu} != {} && .Expanded not_in seen.states {
				ui.a11y_press = event.target
			}
			ui.a11y_menu = event.target
		case .Focus:
			if .Focusable in seen.states {
				set_focus(ui, event.target, true)
			}
		case .Increment:
			ui.a11y_step_id = event.target
			ui.a11y_step = 1
		case .Decrement:
			ui.a11y_step_id = event.target
			ui.a11y_step = -1
		case .Set_Value:
			ui.a11y_value_id = event.target
			ui.a11y_value = event.text
		case .Select:
			ui.a11y_select_id = event.target
			parts := strings.split(event.text, ",", ui.temp)
			if len(parts) == 2 {
				anchor, _ := strconv.parse_int(strings.trim_space(parts[0]))
				head, _ := strconv.parse_int(strings.trim_space(parts[1]))
				ui.a11y_select = {anchor, head}
			}
		case .Insert:
			ui.a11y_insert_id = event.target
			ui.a11y_insert = event.text
		case .Scroll_Into_View:
			ui.reveal = event.target
		case .Expand, .Collapse:
			wants_expanded := event.action == .Expand
			ui.a11y_expand_id = event.target
			ui.a11y_expand = wants_expanded
			expanded := .Expanded in seen.states
			if expanded != wants_expanded {
				ui.a11y_press = event.target
				ui.a11y_press_quiet = true
			}
		case .Cancel:
			ui.a11y_cancel = event.target
		case .Confirm:
			ui.a11y_press = a11y_default_button(ui, event.target)
		case .Custom:
			ui.a11y_custom_id = event.target
			ui.a11y_custom = event.text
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
	light_dismiss(ui)
	process_pointer(ui)
	dismiss_menus(ui)
	pick_wheel_target(ui)
	cancel_scrolled_press(ui)
	pick_key_scroll(ui)
	drag_frame_begin(ui)
	system_look_begin(ui)
	pick_auto_scroll(ui)

	root_text := ui.styles.text
	root_text.size *= ui.system.text_scale
	enter_node(
		ui,
		Id(0x600d),
		{
			width = fixed(size.x),
			height = fixed(size.y),
			text = root_text,
			role = .Window,
			label = ui.title,
		},
	)
	evict_shapes(ui)
}

frame_end :: proc(ui: ^UI) -> ^Output {
	invariant(ui.in_frame, "dui: frame_end called outside a frame")
	if len(ui.stack) != 1 {
		open_count := len(ui.stack) - 1
		innermost_idx := ui.stack[open_count]
		innermost := &ui.nodes[innermost_idx]
		fmt.panicf(
			"dui: %d node(s) left open at end of frame (innermost id %x, label %q)",
			open_count,
			u64(innermost.id),
			node_box_label(ui, innermost),
		)
	}
	invariant(len(ui.memo_stack) == 0, "dui: a memo block was left open at frame end")
	invariant(len(ui.groups) == 0, "dui: a roving group was left open at frame end")
	invariant(ui.roving_every == 0, "dui: a roving group that takes every focusable was left set")
	invariant(len(ui.traps) == 0, "dui: a modal trap was left open at frame end")
	invariant(len(ui.style_stack) == len(ui.stack), "dui: the style stack is out of step with the node stack")
	invariant(len(ui.scopes) == len(ui.stack), "dui: the scope stack is out of step with the node stack")
	invariant(len(ui.cull_stack) == len(ui.stack), "dui: the cull stack is out of step with the node stack")
	pop(&ui.stack)
	pop(&ui.style_stack)
	pop(&ui.scopes)
	pop(&ui.cull_stack)
	system_look_check(ui)
	ui.nodes[0].end = i32(len(ui.nodes) - 1)

	if key_pressed(ui, .Tab) || key_pressed(ui, .Tab, {.Ctrl}) {
		focus_next(ui, false)
	}
	if key_pressed(ui, .Tab, {.Shift}) || key_pressed(ui, .Tab, {.Ctrl, .Shift}) {
		focus_next(ui, true)
	}
	if ui.host.platform != .Mac {
		if key_pressed(ui, .F6) {
			focus_pane(ui, false)
		}
		if key_pressed(ui, .F6, {.Shift}) {
			focus_pane(ui, true)
		}
	}
	menu_tab_frame_end(ui)

	default_frame_end(ui)
	if ui.key_press != 0 && (ui.focus != ui.key_press || .Space not_in ui.keys_down) {
		ui.key_press = 0
	}
	drag_frame_end(ui)
	gc_states(ui)
	gc_memos(ui)
	fix_focus(ui)
	invariant(
		ui.focus == 0 || in_focus_order(ui, ui.focus),
		"dui: focus is not on a visible node in the focus order",
	)
	when DUI_ASSERTS {
		trap := active_trap(ui)
		seen := make(map[Id]bool, len(ui.focus_order), ui.temp)
		for entry in ui.focus_order {
			invariant(
				entry.node >= 0 && int(entry.node) < len(ui.nodes),
				"dui: a focus order entry names a node out of range",
			)
			entry_node := ui.nodes[entry.node]
			invariant(
				entry_node.id == entry.id || .Memo_Hit in entry_node.bits,
				"dui: a focus order entry's id is not its node's",
			)
			if entry.tab {
				invariant(!seen[entry.id], "dui: a node is a Tab stop twice in the focus order")
				seen[entry.id] = true
			}
			if trap != 0 && entry.id == ui.focus {
				invariant(
					node_inside_layer(ui, entry.node, trap),
					"dui: focus is outside the active modal trap",
				)
			}
		}
	}
	carry_events(ui)

	layout(ui)
	after_layout(ui)
	snap_to_pixels(ui)
	paint_all(ui)
	if ui.system.forced_colors {
		forced_colors_commands(ui)
	}
	remeasure_end(ui)
	check_culled(ui)
	disabled_under_pointer := chain_disabled(ui)
	prev_swap(ui)
	// What they were inside of was looked up in the records just swapped out.
	ui.focus_ancestors.of = 0
	ui.active_ancestors.of = 0
	if ui.focus != 0 && focus_hidden(ui, ui.focus) {
		ui.dirty = true
	}
	// The control that focus was taken from is back in view, and gets it back in the next build.
	if ui.focus_dropped != 0 && ui.focus == ui.focus_fallback {
		recent := ui.frame - ui.focus_dropped_frame < 4
		if recent && in_focus_order(ui, ui.focus_dropped) do ui.dirty = true
	}
	ui.widths_stale = false
	for read in ui.width_reads {
		previous := prev_get(ui, read.id) or_continue
		if abs(previous.rect.w - read.width) > 0.01 do ui.widths_stale = true
	}
	if ui.widths_stale do ui.dirty = true
	clear(&ui.width_reads)
	for read in ui.rect_reads {
		// Gone since, it has no rect.
		if prev_get(ui, read.id).rect != read.rect do ui.dirty = true
	}
	clear(&ui.rect_reads)
	for read in ui.toolbar_reads {
		previous := prev_get(ui, read.id) or_continue
		// One out of view may be skipped in the next build and back in the one after.
		seen := rect_intersect(previous.rect, previous.clip)
		if seen.w <= 0 || seen.h <= 0 do continue

		if abs(previous.rect.w - read.width) > 0.01 do ui.dirty = true
	}
	clear(&ui.toolbar_reads)
	for text_id in ui.cut_texts {
		previous := prev_get(ui, text_id) or_continue
		has_tip := .Hit in previous.flags
		needs_tip := .Truncated in previous.flags
		if has_tip == needs_tip || !ui.pointer.inside do continue

		seen := rect_intersect(previous.rect, previous.clip)
		if rect_contains(seen, ui.pointer.raw_pos) {
			ui.dirty = true
		} else {
			append(&ui.watch.rects, Watched_Rect{rect = seen})
		}
	}
	clear(&ui.cut_texts)
	// The text moved under the pointer selecting in it.
	if ui.cursor_held {
		point, ok := sel_hit(ui, ui.cursor_items, pointer_pos(ui))
		if ok && point != region_state(ui, ui.cursor_region).held_at do ui.dirty = true
	}
	// The list moved under the item dragged in it, which stays inside.
	if ui.drag.bounds_of != 0 && rect_of(ui, ui.drag.bounds_of) != ui.drag.bounds {
		ui.dirty = true
	}
	ui.prev_hits, ui.hits = ui.hits, ui.prev_hits
	ui.prev_frames, ui.frames = ui.frames, ui.prev_frames

	clear(&ui.prev_order)
	for entry in ui.focus_order {
		append(&ui.prev_order, entry.id)
	}

	clear(&ui.open_layers)
	for layer in ui.layers {
		open_layer := Layer_Prev {
			id          = layer.id,
			anchor      = layer.anchor.to,
			modal       = layer.modal,
			dismissable = layer.dismissable,
			menu        = layer.menu,
			keep_focus  = layer.keep_focus,
			opened      = layer.opened,
		}
		append(&ui.open_layers, open_layer)
	}
	// The next build closes these.
	newest := newest_layer(ui)
	for layer in ui.open_layers {
		menu_unfocused := layer.menu && layer.dismissable && !ui.window_focused
		if menu_unfocused || layer_yields(ui, layer, newest) do ui.dirty = true
	}

	edit_target_update(ui)
	a11y_changed := build_a11y(ui)
	tooltip_frame_end(ui)

	out := &ui.out
	out.commands = ui.commands[:]
	commands_hash := hash_commands(ui)
	out.changed = commands_hash != ui.last_hash || ui.carry_changed || ui.repaint
	ui.repaint = false
	ui.last_hash = commands_hash
	if ui.cursor_region != 0 && sel_over_text(ui, ui.cursor_items, pointer_pos(ui)) {
		region_at := prev_find(ui, ui.cursor_region)
		if region_at >= 0 do ui.previous[region_at].cursor = .Text
		// A memo's record kept for the frame after next no longer is what it would write.
		if region_at >= i32(len(ui.nodes)) do ui.prev_gen += 1
	}
	out.cursor = pick_cursor(ui)
	out.ime = ui.ime
	out.hide_pointer = ui.pointer.typing
	out.has_gpu = ui.has_gpu_region
	out.a11y = ui.a11y[:]
	out.a11y_changed = a11y_changed || ui.carry_a11y
	out.a11y_focus = ui.focus
	out.announce = ui.announce[:]
	out.selection = ui.selection_note
	out.title = ui.title
	out.clear_color = ui.styles.background
	if ui.system.forced_colors {
		out.clear_color = FORCED_CANVAS
	}
	out.clear_color.a = 255
	if ui.see_through {
		out.clear_color = {}
	}
	out.menu = nil
	if ui.native_request.menu != 0 {
		out.menu = &ui.native_request
	}

	old_hot := ui.hot
	compute_chain(ui)
	if ui.pointer.inside && ui.hot != old_hot {
		ui.dirty = true
	}
	// Hover shows on none that are disabled, so one under the pointer turning on or off shows next build.
	if ui.pointer.inside && chain_disabled(ui) != disabled_under_pointer {
		ui.dirty = true
	}
	_, active_built := prev_get(ui, ui.active)
	if ui.active != 0 && active_built != ui.active_built do ui.dirty = true
	ui.active_built = active_built

	if ui.dirty {
		ui.reruns += 1
		uncull_budget_left := len(ui.uncull) > 0 && ui.reruns <= MAX_UNCULL_RERUNS
		out.rerun = ui.reruns <= MAX_RERUNS || uncull_budget_left
	} else {
		ui.reruns = 0
		out.rerun = false
	}
	if len(ui.pending) > 0 {
		out.rerun = true
	}
	ui.carry_changed = out.rerun && out.changed
	ui.carry_a11y = out.rerun && out.a11y_changed
	out.wake_at = ui.wake_at
	// A frame that takes more builds than one may finishes over the next few, not never.
	catching_up := ui.dirty && !out.rerun && ui.reruns <= MAX_UNCULL_RERUNS
	out.next_frame = ui.next_frame || catching_up

	pointer := &ui.pointer
	pointer.pressed = {}
	pointer.released = {}
	pointer.wheel = {}
	pointer.wheel_precise = false
	pointer.zoom = 0
	pointer.pinch = .None
	pointer.raw_moved = false
	ui.watch.inside = pointer.inside
	if ui.active != 0 && !pointer.down[ui.active_button] {
		ui.active = 0
	}

	ui.right_target = 0
	ui.right_click = 0
	ui.a11y_press = 0
	ui.a11y_clicked = 0
	ui.key_clicked = 0
	ui.a11y_press_quiet = false
	ui.a11y_menu = 0
	ui.native_pick = {}
	ui.a11y_step = 0
	ui.a11y_step_id = 0
	ui.a11y_value_id = 0
	ui.a11y_expand_id = 0
	app_menu_end(ui)
	shell_frame_end(ui)
	system_look_end(ui)
	ui.a11y_select_id = 0
	ui.a11y_insert_id = 0
	ui.a11y_cancel = 0
	ui.a11y_custom_id = 0
	ui.in_frame = false
	return out
}

@(private)
in_focus_order :: proc(ui: ^UI, id: Id) -> bool {
	for entry in ui.focus_order {
		if entry.id == id do return !focus_hidden(ui, id)
	}
	return false
}

@(private)
fix_focus :: proc(ui: ^UI) {
	lost := false
	defer remember_neighbors(ui)
	focus_search_end(ui)
	// A focused node gone for a frame or two and back gets focus back from the neighbour that held it.
	if ui.focus_dropped != 0 {
		// Space held on the new one is the user's, and moving on would lose it.
		in_use := ui.key_press == ui.focus_fallback
		if ui.focus != ui.focus_fallback || in_use || ui.frame - ui.focus_dropped_frame > 4 {
			ui.focus_dropped = 0
		} else if in_focus_order(ui, ui.focus_dropped) {
			set_focus(ui, ui.focus_dropped, ui.focus_visible)
			ui.focus_dropped = 0
		}
	}
	if ui.focus != 0 && !in_focus_order(ui, ui.focus) {
		gone := ui.focus
		by_key := ui.focus_by_key
		ui.orphan_visible = ui.focus_visible
		ui.focus = 0
		ui.focus_visible = false
		ui.focus_by_key = false
		ui.key_press = 0
		ui.dirty = true
		lost = true
		if ui.focus_restore == 0 {
			focus_search_start(ui, gone, by_key || ui.keyboard_mode)
		}
	}
	if !ui.focus_search.waits do ui.focus_search.list = 0
	if ui.focus == 0 && ui.focus_restore != 0 {
		restored := false
		for entry in ui.focus_order {
			if entry.id == ui.focus_restore && !focus_hidden(ui, entry.id) {
				set_focus(ui, entry.id, ui.keyboard_mode)
				restored = true
				break
			}
		}
		if !restored {
			if near := nearest_stop(ui, ui.focus_restore); near != 0 {
				set_focus(ui, near, ui.keyboard_mode)
			}
		}
	}
	ui.focus_restore = 0
	ui.focus_restore_opened = 0
	ui.focus_restore_live = false
	if ui.focus == 0 && ui.focus_orphan > 0 {
		ui.focus_orphan -= 1
		ui.dirty = true
		refocus: for neighbor in ui.focus_neighbors {
			for entry in ui.focus_order {
				if neighbor != 0 && entry.id == neighbor && !focus_hidden(ui, neighbor) {
					set_focus(ui, neighbor, ui.orphan_visible)
					break refocus
				}
			}
		}
	}
	for &layer in ui.layers {
		if !layer.autofocus do continue

		layer.autofocus = false

		layer_node := &ui.nodes[layer.node]
		first: Id
		autofocus: Id
		chose_default := false
		for entry in ui.focus_order {
			if entry.node < layer.node || entry.node > layer_node.end {
				continue
			}
			if focus_hidden(ui, entry.id) do continue

			flags := ui.nodes[entry.node].flags
			wants_autofocus := .Autofocus in flags
			if !entry.tab && !wants_autofocus {
				continue
			}

			// An alert focuses its last safe button, or the one the app made the default.
			is_safe_last :=
				layer.focus_last && entry.tab && .Destructive not_in flags && !chose_default
			if first == 0 || is_safe_last {
				first = entry.id
			}
			if layer.focus_last && entry.tab && .Default in flags && !chose_default {
				first = entry.id
				chose_default = true
			}
			if wants_autofocus && autofocus == 0 {
				autofocus = entry.id
			}
		}

		target := first
		if autofocus != 0 {
			target = autofocus
		}
		if target == 0 && layer.modal {
			target = layer_panel_focus(ui, layer)
		}

		focus_inside := ui.focus != 0 && node_in_subtree(ui, ui.focus, layer.node)
		if target != 0 && !focus_inside {
			set_focus(ui, target, ui.keyboard_mode)
		}
	}
	if ui.autofocus_req != 0 {
		if ui.focus == 0 || lost {
			for entry in ui.focus_order {
				if entry.id == ui.autofocus_req && !focus_hidden(ui, entry.id) {
					set_focus(ui, entry.id, ui.keyboard_mode)
					break
				}
			}
		}
		ui.autofocus_req = 0
	}
	if ui.pending_focus != 0 {
		for entry in ui.focus_order {
			if entry.id == ui.pending_focus && !focus_hidden(ui, entry.id) {
				if ui.focus != entry.id && ui.pending_scroll {
					ui.reveal = entry.id
				}
				set_focus(ui, entry.id, ui.keyboard_mode)
				break
			}
		}
		ui.pending_focus = 0
	}
	trap := active_trap(ui)
	if trap != 0 && ui.focus != 0 {
		for entry in ui.focus_order {
			if entry.id != ui.focus || node_inside_layer(ui, entry.node, trap) {
				continue
			}

			for &layer in ui.layers {
				if layer.id == trap {
					candidates := tab_candidates(ui)
					target := layer_panel_focus(ui, layer)
					if len(candidates) > 0 {
						target = candidates[0].id
					}
					set_focus(ui, target, ui.keyboard_mode)
				}
			}
			break
		}
	}
	invariant(
		ui.focus_dropped == 0 || ui.focus_fallback != 0,
		"dui: focus was dropped without a fallback",
	)
	invariant(
		ui.focus_dropped == 0 || ui.focus_dropped_frame <= ui.frame,
		"dui: focus was dropped in a future frame",
	)
}

// A modal with no focusable content focuses its dialog panel.
@(private)
layer_panel_focus :: proc(ui: ^UI, layer: Layer) -> Id {
	for entry in ui.focus_order {
		layer_end := ui.nodes[layer.node].end
		in_layer := entry.node > layer.node && entry.node <= layer_end
		is_dialog := node_role(ui, &ui.nodes[entry.node]) == .Dialog
		if in_layer && is_dialog && !focus_hidden(ui, entry.id) do return entry.id
	}
	return 0
}

@(private)
carry_events :: proc(ui: ^UI) {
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

	// A key pressed on a control that went away isn't for the neighbour that got its focus.
	dropped := ui.focus_dropped != 0 && ui.focus_dropped_frame == ui.frame || ui.focus_search.waits
	carried := make([dynamic]Event, 0, len(ui.held) + len(ui.events), ui.temp)
	for event in ui.held {
		if dropped && event.kind == .Key && event.key != .Tab do continue

		held := event
		#partial switch event.kind {
		case .Text, .Drop_Text:
			when DUI_ASSERTS {
				invariant(
					event.cursor >= 0 &&
					int(event.value) >= 0 &&
					event.cursor + int(event.value) <= len(ui.held_text),
					"dui: held event text range is outside the held text",
				)
			}
			held.text = string(ui.held_text[event.cursor:][:int(event.value)])
		case .Compose:
			when DUI_ASSERTS {
				invariant(
					int(event.target) >= 0 &&
					int(event.value) >= 0 &&
					int(event.target) + int(event.value) <= len(ui.held_text),
					"dui: held compose text range is outside the held text",
				)
			}
			held.text = string(ui.held_text[int(event.target):][:int(event.value)])
		}
		move_event(held, &carried, &ui.pending_text)
	}
	clear(&ui.held)
	clear(&ui.held_text)
	for event in ui.events {
		if dropped && event.kind == .Key && event.key != .Tab do continue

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
	if event.carries >= MAX_EVENT_CARRIES || event.kind == .A11y {
		return
	}

	moved := event
	moved.carries += 1
	moved.text = ""
	#partial switch event.kind {
	case .Text, .Drop_Text:
		moved.cursor = len(text)
		append(text, event.text)
	case .Compose:
		moved.target = Id(len(text))
		append(text, event.text)
	}
	append(events, moved)
}

@(private)
node_in_subtree :: proc(ui: ^UI, id: Id, root: i32) -> bool {
	root_node := &ui.nodes[root]
	for node_idx in root ..= root_node.end {
		if ui.nodes[node_idx].id == id do return true
	}
	return false
}

@(private)
pick_cursor :: proc(ui: ^UI) -> Cursor {
	if ui.drag_over do return ui.drag_over_cursor

	if ui.drag.active {
		for id in ui.chain {
			if prev_get(ui, id).cursor == .Not_Allowed do return .Not_Allowed
		}
		return .Grabbing
	}

	if ui.active != 0 {
		if previous, ok := prev_get(ui, ui.active); ok && previous.cursor != .Default {
			return previous.cursor
		}
	}

	for id in ui.chain {
		previous := prev_get(ui, id)
		if .Disabled in previous.flags do return .Default
		if previous.cursor != .Default do return previous.cursor
		// A popup floats free of what it was declared in, so it takes no cursor from there.
		if .Layer in previous.flags do break
	}
	return ui.cursor
}

// The tab stops around the focus, where focus goes if the focused node goes away.
@(private)
remember_neighbors :: proc(ui: ^UI) {
	if ui.focus == 0 && (ui.focus_orphan > 0 || ui.focus_search.waits) {
		return
	}

	ui.focus_neighbors = {}
	sides_before := ui.focus_sides
	ui.focus_sides = {}
	if ui.focus == 0 do return

	focus_idx := -1
	for entry, entry_idx in ui.focus_order {
		if entry.id == ui.focus {
			focus_idx = entry_idx
			break
		}
	}
	if focus_idx < 0 do return

	focus_entry := ui.focus_order[focus_idx]
	#reverse for entry in ui.focus_order[:focus_idx] {
		if entry.tab && entry.trap == focus_entry.trap && !focus_hidden(ui, entry.id) {
			ui.focus_sides[0] = entry.id
			break
		}
	}
	for entry in ui.focus_order[focus_idx + 1:] {
		if entry.tab && entry.trap == focus_entry.trap && !focus_hidden(ui, entry.id) {
			ui.focus_sides[1] = entry.id
			break
		}
	}
	// One beside it went away, and the next may be out of view.
	if ui.focus == ui.focus_before && !ui.no_cull {
		for side in sides_before {
			if side != 0 && !in_focus_order(ui, side) {
				ui.full_next = true
				ui.dirty = true
			}
		}
	}

	for layer in ui.layers {
		if node_inside(ui, focus_entry.node, layer.node) do return
	}

	trap := focus_entry.trap
	half := len(ui.focus_neighbors) / 2
	found := 0
	for entry_idx := focus_idx - 1; entry_idx >= 0 && found < half; entry_idx -= 1 {
		entry := ui.focus_order[entry_idx]
		if entry.tab && entry.trap == trap {
			ui.focus_neighbors[found] = entry.id
			found += 1
		}
	}
	found = half
	for entry in ui.focus_order[focus_idx + 1:] {
		if found == len(ui.focus_neighbors) do break

		if entry.tab && entry.trap == trap {
			ui.focus_neighbors[found] = entry.id
			found += 1
		}
	}
}
