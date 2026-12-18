package dui

import "base:runtime"
import "core:math"

SPRING_LOAD_TIME :: 0.8

@(private)
drag_frame_begin :: proc(ui: ^UI) {
	drag := &ui.drag
	drag.over = 0
	drag.dropped = false
	drag.hide = false
	drag.custom = false
	drag.bounds_of = 0

	pending := &drag.pending
	if pending.source != 0 && !drag.active {
		if !ui.pointer.down[.Left] || drag.cancelled {
			pending^ = {}
		} else if vlen(pointer_pos(ui) - pending.press) > pending.threshold {
			drag_start(ui)
		}
	}

	if drag.active && !ui.pointer.down[.Left] {
		drag.dropped = true
		ui.dirty = true
	}

	if drag.active && key_pressed(ui, .Escape) do drag_cancel(ui)

	invariant(!drag.active || !drag.cancelled, "dui: drag is active and cancelled at once")
	invariant(pending.source == 0 || (ui.pointer.down[.Left] && !drag.cancelled), "dui: drag is armed without a held press")
}

// Calls off a drag without a drop, and a press that could still become one.
@(private)
drag_cancel :: proc(ui: ^UI) {
	drag := &ui.drag
	if drag.active {
		drag.active = false
		drag.cancelled = true
		ui.dirty = true
	}
	drag.pending = {}
}

@(private)
drag_start :: proc(ui: ^UI) {
	drag := &ui.drag
	invariant(!drag.active, "dui: drag started while one is active")
	pending := drag.pending
	drag^ = {}
	drag.source = pending.source
	drag.active = true
	drag.start = pending.press
	drag.type = pending.type
	drag.size = pending.size
	drag.payload = pending.payload
	drag.rect = rect_of(ui, pending.source)
	ui.dirty = true
}

@(private)
drag_frame_end :: proc(ui: ^UI) {
	drag := &ui.drag
	pointer_idle := !ui.pointer.down[.Left] && !ui.pointer.released[.Left]

	if drag.active {
		ui.dirty = ui.dirty || pointer_moved(ui)
		if drag.dropped {
			if drag.over == 0 {
				ui.drag_miss = {
					type    = drag.type,
					payload = drag.payload,
					at      = pointer_pos(ui),
					frame   = ui.frame,
					live    = true,
				}
			}
			drag^ = {}
		}
	}
	if ui.drag_miss.live && ui.drag_miss.frame < ui.frame {
		ui.drag_miss = {}
	} else if drag.cancelled && pointer_idle {
		drag^ = {}
	}
}

@(private)
paint_drag_preview :: proc(ui: ^UI) {
	drag := &ui.drag
	has_commands := ui.drag_command_start >= 0 && ui.drag_command_end > ui.drag_command_start
	if !drag.active || drag.custom || !has_commands {
		return
	}

	preview := drag_preview_rect(ui)
	offset := Vec2{preview.x - drag.painted.x, preview.y - drag.painted.y}
	fade := ui.styles.drag.fade
	set_clip(ui, {}, false)

	command_count := ui.drag_command_end - ui.drag_command_start
	if drag.hide {
		invariant(command_count <= len(ui.drag_saved), "dui: drag preview has fewer saved commands than it paints")
	} else {
		invariant(ui.drag_command_end <= len(ui.commands), "dui: drag preview commands run past the commands")
	}
	for k in 0 ..< command_count {
		command: Command
		if drag.hide {
			command = ui.drag_saved[k]
		} else {
			command = ui.commands[ui.drag_command_start + k]
		}
		if command.kind == .Clip || command.kind == .Host {
			continue
		}

		command.rect.x += offset.x
		command.rect.y += offset.y
		command.color.a = u8(f32(command.color.a) * fade)
		#partial switch command.kind {
		case .Rect:
			command.border.a = u8(f32(command.border.a) * fade)
		case .Line:
			command.a += offset
			command.b += offset
		case .Image:
			command.opacity *= fade
		case .Transform_Begin:
			// About the moved box: the matrix is in the coordinates of the box where it was.
			to := mat3_translate(offset.x, offset.y)
			from := mat3_translate(-offset.x, -offset.y)
			command.mat = mat3_mul(mat3_mul(to, command.mat), from)
		}
		append(&ui.commands, command)
	}
}

drag_preview_rect :: proc(ui: ^UI) -> Rect {
	drag := &ui.drag
	if !drag.active do return {}

	rect := drag.rect
	delta := pointer_pos(ui) - ui.pointer.press_pos
	for axis in 0 ..< 2 {
		if drag.lock[axis] do continue

		rect_pos(&rect)[axis] += delta[axis]
	}

	bounds := drag.bounds
	if bounds.w > 0 && bounds.h > 0 {
		rect.x = clamp(rect.x, bounds.x, max(bounds.x, bounds.x + bounds.w - rect.w))
		rect.y = clamp(rect.y, bounds.y, max(bounds.y, bounds.y + bounds.h - rect.h))
	}
	return rect
}

@(private)
rect_pos :: proc(rect: ^Rect) -> ^Vec2 {
	return (^Vec2)(rect)
}

DRAG_PREVIEW_TAG :: 0xd7a6
DRAG_LIFT_TAG :: 0x11f7

Drag_Preview :: struct {
	lift:      Look,
	timing:    Timing,
	using box: Box,
}

@(private)
drag_preview_end :: proc(
	ui: ^UI,
	options: Drag_Preview,
	loc: runtime.Source_Code_Location,
	ok: bool,
) {
	if !ok do return

	leave(ui)
	layer_end(ui)
}

@(require_results, deferred_in_out = drag_preview_end)
drag_preview :: proc(ui: ^UI, options: Drag_Preview = {}, loc := #caller_location) -> bool {
	drag := &ui.drag
	if !drag.active do return false
	invariant(!drag.custom, "dui: drag preview called twice in a frame")

	drag.custom = true

	id := make_id(ui, loc, options.key)
	rect := drag_preview_rect(ui)

	lift := options.lift
	if lift == {} {
		lift = ui.styles.drag.lift
	}
	amount := presence_value(ui, sub_id(id, DRAG_LIFT_TAG), true, options.timing)

	box := options.box
	box.transition = {}
	box.hover = {}
	box.pressed = {}
	box.focus = {}
	box.position = .Absolute
	box.offset = {rect.x, rect.y}
	if box.width == {} {
		box.width = fixed(rect.w)
	}
	if box.height == {} {
		box.height = fixed(rect.h)
	}
	rest := visual_from_box(box)
	lifted := rest
	apply_look(&lifted, lift)
	visual_to_box(&box, mix_visual(rest, lifted, amount))

	layer_begin(
		ui,
		sub_id(id, DRAG_PREVIEW_TAG),
		{anchor = {mode = .Fill}, passthrough = true, extra = {.Hidden_A11y, .Inert}},
	)
	ui.inert += 1
	enter_node(ui, id, box)
	return true
}

drag_source :: proc(ui: ^UI, payload: $T, threshold: f32 = 4) -> bool {
	#assert(size_of(T) <= 64, "dui: drag payload must be 64 bytes or less")

	id := ui.last_id
	if id == 0 do return false

	last_node_valid := ui.last_node >= 0 && int(ui.last_node) < len(ui.nodes)
	if last_node_valid && ui.nodes[ui.last_node].id == id {
		node := &ui.nodes[ui.last_node]
		if .Clickable not_in node.flags {
			node.flags += {.Drag_Only}
		}
		node.flags += {.Clickable, .Hit}
		if node.cursor == .Default {
			node.cursor = .Grab
		}
	}

	drag := &ui.drag
	if drag.active do return drag.source == id
	if drag.cancelled do return false

	if len(ui.lists) > 0 {
		list := &ui.lists[len(ui.lists) - 1]
		if list.state != nil && list.count > 0 && list.ids[list.count - 1] == id {
			list.drags = true
			if list.block == id do return false
		}
	}

	// The press arms the source; the drag starts in drag_frame_begin once the pointer passes the
	// threshold, even if the source is no longer built by then.
	pending := &drag.pending
	inner_took := pending.frame == ui.frame && pending.source != 0 && pending.source != id
	if ui.pointer.pressed[.Left] && !inner_took && drag_arms(ui, id) {
		pending^ = {
			source    = id,
			press     = ui.pointer.press_pos,
			type      = T,
			size      = size_of(T),
			threshold = threshold,
			frame     = ui.frame,
		}
		(^T)(&pending.payload[0])^ = payload
	}
	return false
}

// Whether a press under the pointer may drag id: on id itself, or on a control inside it that
// only takes clicks. Text, selectable text, sliders and regions keep their moves.
@(private)
drag_arms :: proc(ui: ^UI, id: Id) -> bool {
	if ui.active == 0 || ui.active_button != .Left {
		return false
	}
	if ui.active == id do return true
	if !drag_handle_inside(ui, id) do return false

	for chain_id in hit_chain(ui) {
		if chain_id == id do return true

		if prev_get(ui, chain_id).flags & {.Text_Input, .Selectable, .Drags, .Region} != {} {
			return false
		}
	}
	return false
}

// A press on a button-like control inside a drag source drags the source once the pointer moves.
@(private)
drag_handle_inside :: proc(ui: ^UI, id: Id) -> bool {
	if ui.active == 0 || ui.active_button != .Left || !is_inside(ui, ui.active, id) {
		return false
	}

	previous, ok := prev_get(ui, ui.active)
	if !ok ||
	   previous.flags & {.Text_Input, .Selectable, .Hidden_A11y, .Scroll_X, .Scroll_Y} != {} {
		return false
	}

	if ui.last_node < 0 || int(ui.last_node) >= len(ui.nodes) || ui.nodes[ui.last_node].id != id {
		return false
	}
	source := &ui.nodes[ui.last_node]
	for node_idx in ui.last_node + 1 ..= source.end {
		node := &ui.nodes[node_idx]
		if node.id != ui.active do continue

		#partial switch node_role(ui, node) {
		case .Button, .Checkbox, .Switch, .Radio, .Link, .None:
			return true
		}
		return false
	}
	return false
}

dragging :: proc(ui: ^UI, $T: typeid) -> (T, bool) {
	drag := &ui.drag
	if !drag.active || drag.type != T {
		return {}, false
	}
	invariant(drag.size == size_of(T), "dui: drag payload size does not match its type")
	return (^T)(&drag.payload[0])^, true
}

@(private)
mark_drop_hit :: proc(ui: ^UI, id: Id) {
	if ui.last_node >= 0 && int(ui.last_node) < len(ui.nodes) && ui.nodes[ui.last_node].id == id {
		ui.nodes[ui.last_node].flags += {.Hit}
	}
}

drag_over :: proc(ui: ^UI, id: Id, $T: typeid) -> bool {
	mark_drop_hit(ui, id)
	drag := &ui.drag
	previous, ok := prev_get(ui, id)
	if ok && .Disabled in previous.flags {
		return false
	}
	return(
		drag.active &&
		drag.type == T &&
		pointer_over(ui, id) &&
		drag.source != id &&
		!inner_target_took(ui, id) \
	)
}

@(private)
inner_target_took :: proc(ui: ^UI, id: Id) -> bool {
	over := ui.drag.over
	return over != 0 && over != id && is_inside(ui, over, id)
}

// Whether a drop now copies rather than moves: Option held on macOS, Ctrl elsewhere.
drag_copy :: proc(ui: ^UI) -> bool {
	use_copy := .Ctrl in ui.mods
	if ui.host.platform == .Mac {
		use_copy = .Alt in ui.mods
	}
	return use_copy
}

// A drag of T let go outside every drop target, reported once on the frame after; Escape is no miss.
drag_missed :: proc(ui: ^UI, $T: typeid) -> (T, Vec2, bool) {
	miss := &ui.drag_miss
	if !miss.live || miss.type != T || miss.frame + 1 != ui.frame {
		return {}, {}, false
	}
	return (^T)(&miss.payload[0])^, miss.at, true
}

drop_target :: proc(ui: ^UI, $T: typeid) -> (T, bool) {
	id := ui.last_id
	mark_drop_hit(ui, id)
	drag := &ui.drag
	last_node_valid :=
		ui.last_node >= 0 && int(ui.last_node) < len(ui.nodes) && ui.nodes[ui.last_node].id == id
	if !drag.active || drag.type != T || id == 0 || drag.source == id {
		return {}, false
	}
	if last_node_valid && .Disabled in ui.nodes[ui.last_node].flags {
		return {}, false
	}
	if !pointer_over(ui, id) || inner_target_took(ui, id) {
		return {}, false
	}

	invariant(drag.size == size_of(T), "dui: drop target payload size does not match its type")
	drag.over = id
	if drag.dropped {
		return (^T)(&drag.payload[0])^, true
	}
	return {}, false
}

// Spring-loading: true once a drag has rested over id for SPRING_LOAD_TIME, so tabs and folders
// open under a drag. A drag passing through or moving away resets it.
spring_load :: proc(ui: ^UI, id: Id) -> bool {
	drag := &ui.drag
	if !drag.active || id == 0 {
		return false
	}
	if !pointer_over(ui, id) {
		if drag.spring == id {
			drag.spring = 0
		}
		return false
	}
	if drag.spring != id {
		drag.spring = id
		drag.spring_at = ui.time
	}
	if drag.spring_at < 0 do return false

	ready_at := drag.spring_at + SPRING_LOAD_TIME
	if ui.time < ready_at {
		wake(ui, ready_at)
		return false
	}
	drag.spring_at = -1
	ui.dirty = true
	return true
}

Reorder :: struct {
	dragging: int,
	insert:   int,
	moved:    bool,
	from:     int,
	to:       int,
	// set when several selected items moved together: their indices in list order, and the index
	// of the item they now sit before, or -1 for the end; reorder_apply handles both cases
	group:    []int,
	before:   int,
}

Reorder_Options :: struct {
	threshold:      f32,
	free:           bool,
	cancel_outside: bool,
	// click, Cmd+click and Shift+click select items; dragging a selected item moves the whole selection.
	// Items without a box key use index + 1 as their selection key.
	selection:      ^Selection,
}

Reorder_Drag :: struct {
	list:  Id,
	index: int,
}

Reorder_State :: struct {
	id:          Id,
	node:        i32,
	outer:       ^Reorder_State,
	items:       [dynamic]Reorder_Item,
	options:     Reorder_Options,
	last_frame:  u64,
	last_index:  int,
	last_insert: int,
	reveal:      Id,
	collapse:    u64,
}

@(private)
Reorder_Item :: struct {
	node:  i32,
	id:    Id,
	index: int,
	key:   u64,
}

REORDER_TAG :: 0x7e0d

@(private)
reorder_end :: proc(
	ui: ^UI,
	result: ^Reorder,
	box: Box,
	options: Reorder_Options,
	loc: runtime.Source_Code_Location,
	ok: bool,
) {
	if !ok do return

	invariant(ui.reorder != nil, "dui: reorder ended with none active")
	state := ui.reorder
	ui.reorder = state.outer
	leave(ui)

	if state.options.selection != nil {
		reorder_select(ui, state, state.options.selection)
	}
	for item, item_idx in state.items {
		if item_idx > 0 && action(ui, "Move up", item.id) {
			result.moved = true
			result.from = item.index
			result.to = state.items[item_idx - 1].index
		}
		if item_idx + 1 < len(state.items) && action(ui, "Move down", item.id) {
			result.moved = true
			result.from = item.index
			result.to = state.items[item_idx + 1].index
		}
	}

	payload, dragging := dragging(ui, Reorder_Drag)
	if !dragging {
		reorder_keys(ui, state, result)
	}
	if !dragging || payload.list != state.id {
		return
	}

	dragged := -1
	for item, item_idx in state.items {
		if item.index == payload.index {
			dragged = item_idx
		}
	}
	if dragged < 0 do return

	list_rect, has_rect := prev_get(ui, state.id)
	if !has_rect do return

	list := &ui.nodes[state.node]
	drag := &ui.drag
	drag.hide = true
	if !state.options.free {
		drag.bounds = list_rect.rect
		drag.bounds_of = state.id
	}
	preview := drag_preview_rect(ui)

	laid_out_2d := .Wrap in list.bits || .Grid in list.flags

	insert := 0
	if state.options.cancel_outside && !rect_contains(list_rect.rect, pointer_pos(ui)) {
		insert = dragged
	} else if laid_out_2d {
		insert = reorder_insert_2d(ui, state, dragged, payload.index, list_rect.rect)
	} else {
		axis := 1
		if list.dir == .Row do axis = 0

		drag.lock[1 - axis] = !state.options.free
		pointer := pointer_pos(ui)[axis]
		gap := dragged
		if state.last_frame + 1 == ui.frame && state.last_index == payload.index {
			gap = state.last_insert
		}
		slot := 0
		for item, item_idx in state.items {
			if item_idx == dragged || reorder_in_group(state, item_idx, dragged) {
				continue
			}

			// rows slide away from the pointer, so their shown midpoints keep the choice stable;
			// a pointer right on a midpoint moves the gap across that row, under the pointer
			if previous, found := prev_get(ui, item.id); found {
				rect := previous.rect
				mid := rect.y + rect.h / 2
				if axis == 0 {
					mid = rect.x + rect.w / 2
				}
				if mid < pointer || (mid == pointer && slot >= gap) {
					insert += 1
				}
			}
			slot += 1
		}
	}
	state.last_frame = ui.frame
	state.last_index = payload.index
	state.last_insert = insert

	result.dragging = payload.index
	result.insert = insert
	if reorder_in_group(state, -1, dragged) && !laid_out_2d {
		outside := state.options.cancel_outside && !rect_contains(list_rect.rect, pointer_pos(ui))
		if !outside {
			reorder_drop_group(ui, state, result, dragged, insert)
		}
		return
	}
	reorder_relink(ui, state, dragged, insert)

	if drag.dropped {
		result.moved = insert != dragged
		result.from = payload.index
		result.to = state.items[insert].index
		item := state.items[dragged]
		motion := peek_state(ui, sub_id(item.id, POSITION_TAG), Layout_Motion)
		if motion != nil {
			preview_at := [2]f32{preview.x - list_rect.rect.x, preview.y - list_rect.rect.y}
			motion.from = preview_at
			motion.to = preview_at
			motion.shown = preview_at
			motion.motion = {}
		}
	}
}

// Whether item k moves along with the dragged item as part of a multi-item selection; k < 0 asks if any does.
@(private)
reorder_in_group :: proc(state: ^Reorder_State, k, dragged: int) -> bool {
	selection := state.options.selection
	if selection == nil ||
	   len(selection.keys) < 2 ||
	   !selection_has(selection, state.items[dragged].key) {
		return false
	}
	return k < 0 || selection_has(selection, state.items[k].key)
}

@(private)
reorder_drop_group :: proc(
	ui: ^UI,
	state: ^Reorder_State,
	result: ^Reorder,
	dragged, insert: int,
) {
	selection := state.options.selection
	order := make([dynamic]int, 0, len(state.items), ui.temp)
	group := make([dynamic]int, 0, len(selection.keys), ui.temp)
	before := -1
	rest := 0
	for item in state.items {
		if selection_has(selection, item.key) {
			append(&group, item.index)
			continue
		}
		if rest == insert {
			before = item.index
		}
		rest += 1
	}

	// show the dragged item at the gap; the rest of the group follows on drop
	slot := 0
	for item, item_idx in state.items {
		if item_idx == dragged do continue
		if item.index == before do break

		slot += 1
	}
	reorder_relink(ui, state, dragged, slot)

	if !ui.drag.dropped do return

	for item in state.items {
		if item.index == before {
			append(&order, ..group[:])
		}
		if !selection_has(selection, item.key) {
			append(&order, item.index)
		}
	}
	if before < 0 {
		append(&order, ..group[:])
	}
	for item, item_idx in state.items {
		result.moved ||= order[item_idx] != item.index
	}
	result.from = state.items[dragged].index
	result.to = -1
	result.group = group[:]
	result.before = before

	// default keys follow their items to their new indices
	dense := true
	for item, item_idx in state.items {
		dense &&= item.index == item_idx && item.key == u64(item_idx) + 1
	}
	if dense && result.moved {
		clear(&selection.keys)
		for index, order_idx in order {
			for moved in group {
				if moved == index {
					append(&selection.keys, u64(order_idx) + 1)
				}
			}
		}
		selection.anchor = selection.keys[0]
		selection.changed = true
	}
}

// Applies a reorder result to the list the items came from.
reorder_apply :: proc(list: ^[dynamic]$T, result: Reorder) {
	if !result.moved do return
	when DUI_ASSERTS {
		count := len(list)
		defer invariant(len(list) == count, "dui: reorder_apply changed the item count")
	}

	if len(result.group) == 0 {
		item := list[result.from]
		ordered_remove(list, result.from)
		inject_at(list, result.to, item)
		return
	}

	moved := make([dynamic]T, 0, len(result.group), context.temp_allocator)
	rest := make([dynamic]T, 0, len(list), context.temp_allocator)
	group_at := -1
	for item, index in list {
		if index == result.before {
			group_at = len(rest)
		}
		in_group := false
		for grouped in result.group {
			in_group ||= grouped == index
		}
		if in_group {
			append(&moved, item)
		} else {
			append(&rest, item)
		}
	}
	if group_at < 0 {
		group_at = len(rest)
	}
	clear(list)
	append(list, ..rest[:group_at])
	append(list, ..moved[:])
	append(list, ..rest[group_at:])
}

// Click selects one item, Cmd+click toggles, Shift+click selects the range from the anchor.
@(private)
reorder_select :: proc(ui: ^UI, state: ^Reorder_State, selection: ^Selection) {
	index_of := proc(state: ^Reorder_State, key: u64) -> int {
		for item, item_idx in state.items {
			if item.key == key do return item_idx
		}
		return -1
	}

	if ui.pointer.pressed[.Left] {
		for item, item_idx in state.items {
			if ui.active != item.id do continue

			mods := ui.mods
			switch {
			case .Shift in mods:
				anchor := item_idx
				key, ok := selection.anchor.?
				if ok && index_of(state, key) >= 0 {
					anchor = index_of(state, key)
				}
				if primary_mod(ui) not_in mods {
					clear(&selection.keys)
				}
				for range_idx in min(anchor, item_idx) ..= max(anchor, item_idx) {
					selection_add(selection, state.items[range_idx].key)
				}
				selection.anchor = state.items[anchor].key
			case primary_mod(ui) in mods:
				if selection_has(selection, item.key) {
					selection_remove(selection, item.key)
				} else {
					selection_add(selection, item.key)
				}
				selection.anchor = item.key
			case selection_has(selection, item.key) && len(selection.keys) > 1:
				state.collapse = item.key
			case:
				selection_set(selection, item.key)
				selection.anchor = item.key
			}
			selection.changed = true
			ui.dirty = true
		}
	}
	if state.collapse != 0 && !ui.pointer.down[.Left] {
		if !ui.drag.active && !ui.drag.cancelled && index_of(state, state.collapse) >= 0 {
			selection_set(selection, state.collapse)
			selection.anchor = state.collapse
			selection.changed = true
			ui.dirty = true
		}
		state.collapse = 0
	}
}

// Alt+Up/Down (Left/Right in a row) moves the item holding focus one place, without wrapping.
@(private)
reorder_keys :: proc(ui: ^UI, state: ^Reorder_State, result: ^Reorder) {
	if ui.focus == 0 do return

	list := &ui.nodes[state.node]
	back := Key.Up
	forward := Key.Down
	if list.dir == .Row && .Wrap not_in list.bits {
		back = key_mirrored(ui, .Left)
		forward = key_mirrored(ui, .Right)
	}
	step := 0
	if key_peek(ui, back, {.Alt}) {
		step = -1
	} else if key_peek(ui, forward, {.Alt}) {
		step = 1
	}
	if step == 0 do return

	for item, item_idx in state.items {
		if !within(ui, ui.focus, item.id) do continue

		step_key := forward
		if step < 0 {
			step_key = back
		}
		key_pressed(ui, step_key, {.Alt})
		target := item_idx + step
		if target < 0 || target >= len(state.items) {
			return
		}

		result.moved = true
		result.from = item.index
		result.to = state.items[target].index
		state.reveal = ui.focus
		ui.dirty = true
		return
	}
}

@(private)
reorder_insert_2d :: proc(
	ui: ^UI,
	state: ^Reorder_State,
	dragged, index: int,
	list_rect: Rect,
) -> int {
	count := len(state.items)
	shown := dragged
	if state.last_frame + 1 == ui.frame && state.last_index == index {
		shown = clamp(state.last_insert, 0, count - 1)
	}

	pick := Reorder_Pick {
		slot     = dragged,
		pointer  = pointer_pos(ui),
		list     = list_rect,
		distance = max(f32),
		center   = max(f32),
	}
	slot := 0
	for k in 0 ..< count {
		if k == dragged do continue

		if slot == shown {
			reorder_slot_pick(ui, &pick, state.items[dragged].id, shown)
			slot += 1
		}
		reorder_slot_pick(ui, &pick, state.items[k].id, slot)
		slot += 1
	}
	if slot == shown {
		reorder_slot_pick(ui, &pick, state.items[dragged].id, shown)
	}
	return pick.slot
}

@(private)
Reorder_Pick :: struct {
	slot:     int,
	pointer:  Vec2,
	list:     Rect,
	distance: f32,
	center:   f32,
}

@(private)
reorder_slot_pick :: proc(ui: ^UI, pick: ^Reorder_Pick, id: Id, slot: int) {
	previous, found := prev_get(ui, id)
	if !found do return

	rect := previous.rect
	motion := peek_state(ui, sub_id(id, POSITION_TAG), Layout_Motion)
	if motion != nil {
		rect.x = pick.list.x + motion.to[0]
		rect.y = pick.list.y + motion.to[1]
	}

	pointer := pick.pointer
	nearest := Vec2 {
		clamp(pointer.x, rect.x, rect.x + rect.w),
		clamp(pointer.y, rect.y, rect.y + rect.h),
	}
	distance := vlen(pointer - nearest)
	center := vlen(pointer - rect_center(rect))
	if distance < pick.distance || (distance == pick.distance && center < pick.center) {
		pick.slot = slot
		pick.distance = distance
		pick.center = center
	}
}

@(private)
reorder_relink :: proc(ui: ^UI, state: ^Reorder_State, dragged, insert: int) {
	list := &ui.nodes[state.node]
	moving := state.items[dragged].node
	if ui.nodes[moving].parent != state.node do return

	previous: i32 = -1
	for child := list.first; child >= 0; child = ui.nodes[child].next {
		if child == moving do break

		previous = child
	}
	next := ui.nodes[moving].next
	if previous >= 0 {
		ui.nodes[previous].next = next
	} else {
		list.first = next
	}
	if list.last == moving {
		list.last = previous
	}

	before: i32 = -1
	slot := 0
	for item, k in state.items {
		if k == dragged do continue

		if slot == insert {
			before = item.node
			break
		}
		slot += 1
	}

	if before < 0 {
		ui.nodes[moving].next = -1
		if list.last >= 0 {
			ui.nodes[list.last].next = moving
		} else {
			list.first = moving
		}
		list.last = moving
		return
	}

	after: i32 = -1
	for child := list.first; child >= 0; child = ui.nodes[child].next {
		if child == before do break

		after = child
	}
	ui.nodes[moving].next = before
	if after >= 0 {
		ui.nodes[after].next = moving
	} else {
		list.first = moving
	}
}

@(require_results, deferred_in_out = reorder_end)
reorder :: proc(
	ui: ^UI,
	result: ^Reorder,
	box: Box = {},
	options: Reorder_Options = {},
	loc := #caller_location,
) -> bool {
	result^ = {
		dragging = -1,
		insert   = -1,
	}
	id := make_id(ui, loc, box.key)
	state, _ := get_state(ui, sub_id(id, REORDER_TAG), Reorder_State)
	state.id = id
	state.outer = ui.reorder
	state.items = make([dynamic]Reorder_Item, 0, 16, ui.temp)
	state.options = options
	state.node = enter_node(ui, id, box)
	if state.reveal != 0 {
		ui.reveal = state.reveal
		state.reveal = 0
	}
	ui.reorder = state
	return true
}

@(private)
reorder_item_end :: proc(
	ui: ^UI,
	index: int,
	box: Box,
	loc: runtime.Source_Code_Location,
	ok: bool,
) {
	if !ok do return

	leave(ui)
	state := ui.reorder
	if state == nil do return

	threshold := state.options.threshold
	if threshold <= 0 {
		threshold = 4
	}
	drag_source(ui, Reorder_Drag{list = state.id, index = index}, threshold)
}

@(require_results, deferred_in_out = reorder_item_end)
reorder_item :: proc(ui: ^UI, index: int, box: Box = {}, loc := #caller_location) -> bool {
	assert(ui.reorder != nil, "dui: reorder_item outside reorder")
	id := make_id(ui, loc, box.key)
	item_box := box
	if !item_box.transition.off {
		properties := transition_properties(item_box.transition)
		item_box.transition.properties = properties + {.Position}
	}
	key := u64(index) + 1
	if box.key != 0 {
		key = box.key
	}
	selection := ui.reorder.options.selection
	selected := selection != nil && selection_has(selection, key)
	if selected {
		item_box.fill = ui.styles.listbox.option.selected
	}
	node_idx := enter_node(ui, id, item_box)
	if selected {
		node_a11y_mut(ui, &ui.nodes[node_idx]).states += {.Selected}
	}
	append(&ui.reorder.items, Reorder_Item{node = node_idx, id = id, index = index, key = key})
	return true
}

vlen :: proc(v: Vec2) -> f32 {
	return math.sqrt(v.x * v.x + v.y * v.y)
}
