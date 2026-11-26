package doui

import "base:runtime"
import "core:math"

@(private)
drag_frame_begin :: proc(ui: ^Context) {
	drag := &ui.drag
	drag.over = 0
	drag.dropped = false
	drag.hide = false
	drag.custom = false

	if drag.active && !ui.pointer.down[.Left] {
		drag.dropped = true
		ui.dirty = true
	}

	if drag.active && key_pressed(ui, .Escape) {
		drag.active = false
		drag.cancelled = true
		ui.dirty = true
	}
}

@(private)
drag_frame_end :: proc(ui: ^Context) {
	drag := &ui.drag
	pointer_idle := !ui.pointer.down[.Left] && !ui.pointer.released[.Left]

	if drag.active {
		ui.dirty = ui.dirty || ui.pointer.moved
		if drag.dropped {
			drag^ = {}
		}
	} else if drag.cancelled && pointer_idle {
		drag^ = {}
	}
}

@(private)
paint_drag_preview :: proc(ui: ^Context) {
	drag := &ui.drag
	has_commands := ui.drag_command_start >= 0 && ui.drag_command_end > ui.drag_command_start
	if !drag.active || drag.custom || !has_commands do return

	preview := drag_preview_rect(ui)
	offset := Vec2{preview.x - drag.painted.x, preview.y - drag.painted.y}
	fade := ui.styles.drag.fade
	set_clip(ui, {}, false)

	command_count := ui.drag_command_end - ui.drag_command_start
	for k in 0 ..< command_count {
		command: Command
		if drag.hide {
			command = ui.drag_saved[k]
		} else {
			command = ui.commands[ui.drag_command_start + k]
		}
		if command.kind == .Clip || command.kind == .Host do continue

		command.rect.x += offset.x
		command.rect.y += offset.y
		command.a += offset
		command.b += offset
		command.color.a = u8(f32(command.color.a) * fade)
		command.border.a = u8(f32(command.border.a) * fade)
		if command.kind == .Image {
			command.opacity *= fade
		}
		append(&ui.commands, command)
	}
}

drag_preview_rect :: proc(ui: ^Context) -> Rect {
	drag := &ui.drag
	if !drag.active {
		return {}
	}

	rect := drag.rect
	delta := ui.pointer.pos - ui.pointer.press_pos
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
drag_preview_end :: proc(ui: ^Context, options: Drag_Preview, loc: runtime.Source_Code_Location, ok: bool) {
	if !ok do return

	leave(ui)
	layer_end(ui)
}

@(require_results, deferred_in_out = drag_preview_end)
drag_preview :: proc(ui: ^Context, options: Drag_Preview = {}, loc := #caller_location) -> bool {
	drag := &ui.drag
	if !drag.active {
		return false
	}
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

drag_source :: proc(ui: ^Context, payload: $T, threshold: f32 = 4) -> bool {
	#assert(size_of(T) <= 64, "doui: drag payload must be 64 bytes or less")

	id := ui.last_id
	if id == 0 {
		return false
	}

	last_node_valid := ui.last_node >= 0 && int(ui.last_node) < len(ui.nodes)
	if last_node_valid && ui.nodes[ui.last_node].id == id {
		node := &ui.nodes[ui.last_node]
		node.flags += {.Clickable, .Hit}
		if node.box.cursor == .Default {
			node.box.cursor = .Grab
		}
	}

	drag := &ui.drag
	if drag.active {
		return drag.source == id
	}
	if drag.cancelled {
		return false
	}

	pressed_here := ui.active == id && ui.pointer.down[.Left]
	if pressed_here && vlen(ui.pointer.pos - ui.pointer.press_pos) > threshold {
		payload_copy := payload

		drag^ = {}
		drag.source = id
		drag.active = true
		drag.start = ui.pointer.press_pos
		drag.type = T
		drag.size = size_of(T)
		(^T)(&drag.payload[0])^ = payload_copy
		drag.rect = rect_of(ui, id)

		ui.dirty = true
		return true
	}
	return false
}

dragging :: proc(ui: ^Context, $T: typeid) -> (T, bool) {
	drag := &ui.drag
	if !drag.active || drag.type != T {
		return {}, false
	}
	return (^T)(&drag.payload[0])^, true
}

drag_over :: proc(ui: ^Context, id: Id, $T: typeid) -> bool {
	drag := &ui.drag
	return drag.active && drag.type == T && is_hovered(ui, id) && drag.source != id
}

drop_target :: proc(ui: ^Context, $T: typeid) -> (T, bool) {
	id := ui.last_id
	drag := &ui.drag
	if !drag.active || drag.type != T || id == 0 || drag.source == id {
		return {}, false
	}
	if !is_hovered(ui, id) {
		return {}, false
	}

	drag.over = id
	if drag.dropped {
		return (^T)(&drag.payload[0])^, true
	}
	return {}, false
}

Reorder :: struct {
	dragging: int,
	insert:   int,
	moved:    bool,
	from:     int,
	to:       int,
}

Reorder_Options :: struct {
	threshold:      f32,
	free:           bool,
	cancel_outside: bool,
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
}

@(private)
Reorder_Item :: struct {
	node:  i32,
	id:    Id,
	index: int,
}

REORDER_TAG :: 0x7e0d

@(private)
reorder_end :: proc(
	ui: ^Context,
	result: ^Reorder,
	box: Box,
	options: Reorder_Options,
	loc: runtime.Source_Code_Location,
	ok: bool,
) {
	if !ok do return

	state := ui.reorder
	ui.reorder = state.outer
	leave(ui)

	payload, dragging := dragging(ui, Reorder_Drag)
	if !dragging || payload.list != state.id do return

	dragged := -1
	for item, k in state.items {
		if item.index == payload.index {
			dragged = k
		}
	}
	if dragged < 0 do return

	list_rect, has_rect := ui.previous[state.id]
	if !has_rect do return

	list := &ui.nodes[state.node]
	drag := &ui.drag
	drag.hide = true
	if !state.options.free {
		drag.bounds = list_rect.rect
	}
	preview := drag_preview_rect(ui)

	insert := 0
	if state.options.cancel_outside && !rect_contains(list_rect.rect, ui.pointer.pos) {
		insert = dragged
	} else if list.box.wrap || .Grid in list.flags {
		insert = reorder_insert_2d(ui, state, dragged, payload.index, list_rect.rect)
	} else {
		axis := list.box.dir == .Row ? 0 : 1
		drag.lock[1 - axis] = !state.options.free
		padding := list.box.padding
		edge := axis == 0 ? list_rect.rect.x + padding.left : list_rect.rect.y + padding.top
		preview_edge := axis == 0 ? preview.x : preview.y
		for item, k in state.items {
			if k == dragged do continue

			size: f32
			if previous, found := ui.previous[item.id]; found {
				size = axis == 0 ? previous.rect.w : previous.rect.h
			}
			if edge + (size + list.box.gap) / 2 < preview_edge {
				insert += 1
			}
			edge += size + list.box.gap
		}
	}
	state.last_frame = ui.frame
	state.last_index = payload.index
	state.last_insert = insert

	result.dragging = payload.index
	result.insert = insert
	reorder_relink(ui, state, dragged, insert)

	if drag.dropped {
		result.moved = insert != dragged
		result.from = payload.index
		result.to = state.items[insert].index
		item := state.items[dragged]
		if motion := peek_state(ui, sub_id(item.id, POSITION_TAG), Layout_Motion); motion != nil {
			at := [2]f32{preview.x - list_rect.rect.x, preview.y - list_rect.rect.y}
			motion.from = at
			motion.to = at
			motion.shown = at
			motion.motion = {}
		}
	}
}

@(private)
reorder_insert_2d :: proc(ui: ^Context, state: ^Reorder_State, dragged, index: int, list_rect: Rect) -> int {
	count := len(state.items)
	shown := dragged
	if state.last_frame + 1 == ui.frame && state.last_index == index {
		shown = clamp(state.last_insert, 0, count - 1)
	}

	pick := Reorder_Pick {
		slot     = dragged,
		pointer  = ui.pointer.pos,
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
reorder_slot_pick :: proc(ui: ^Context, pick: ^Reorder_Pick, id: Id, slot: int) {
	previous, found := ui.previous[id]
	if !found do return

	rect := previous.rect
	if motion := peek_state(ui, sub_id(id, POSITION_TAG), Layout_Motion); motion != nil {
		rect.x = pick.list.x + motion.to[0]
		rect.y = pick.list.y + motion.to[1]
	}

	pointer := pick.pointer
	nearest := Vec2{clamp(pointer.x, rect.x, rect.x + rect.w), clamp(pointer.y, rect.y, rect.y + rect.h)}
	distance := vlen(pointer - nearest)
	center := vlen(pointer - rect_center(rect))
	if distance < pick.distance || (distance == pick.distance && center < pick.center) {
		pick.slot = slot
		pick.distance = distance
		pick.center = center
	}
}

@(private)
reorder_relink :: proc(ui: ^Context, state: ^Reorder_State, dragged, insert: int) {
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
	ui: ^Context,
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
	ui.reorder = state
	return true
}

@(private)
reorder_item_end :: proc(ui: ^Context, index: int, box: Box, loc: runtime.Source_Code_Location, ok: bool) {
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
reorder_item :: proc(ui: ^Context, index: int, box: Box = {}, loc := #caller_location) -> bool {
	assert(ui.reorder != nil, "doui: reorder_item outside reorder")
	id := make_id(ui, loc, box.key)
	item_box := box
	if !item_box.transition.off {
		properties := transition_properties(item_box.transition)
		item_box.transition.properties = properties + {.Position}
	}
	node_idx := enter_node(ui, id, item_box)
	append(&ui.reorder.items, Reorder_Item{node = node_idx, id = id, index = index})
	return true
}

vlen :: proc(v: Vec2) -> f32 {
	return math.sqrt(v.x * v.x + v.y * v.y)
}
