package doui

Region_State :: struct {
	captured: [Mouse_Button]bool,
	last:     Vec2,
	tracking: bool,
}

REGION_STATE_TAG :: 0x7e610

@(private)
pointer_zoomed :: proc(pointer: Pointer) -> bool {
	return pointer.zoom != 0 && pointer.zoom != 1
}

@(private)
region_trampoline :: proc(ui: ^Context, node: ^Node) {
	slots := ([^]rawptr)(node.draw_data)
	draw := (^Draw_Proc)(&slots[0])^
	data := slots[1]
	rect := Rect{node.x, node.y, node.w, node.h}
	clip := node.clip_rect

	set_clip(ui, rect_intersect(clip, rect), true)
	draw_host(ui, rect, data)
	if draw != nil {
		draw(ui, rect, data)
	}
	set_clip(ui, clip, clip != ui.full_clip)
}

region :: proc {
	region_typed,
	region_plain,
	region_bare,
}

region_typed :: proc(
	ui: ^Context,
	box: Box,
	draw: proc(ui: ^Context, rect: Rect, data: ^$T),
	data: ^T,
	loc := #caller_location,
) -> Region {
	return region_raw(ui, box, transmute(Draw_Proc)draw, data, loc)
}

region_plain :: proc(ui: ^Context, box: Box, draw: proc(ui: ^Context, rect: Rect), loc := #caller_location) -> Region {
	return region_raw(ui, box, draw_plain_tramp, rawptr(draw), loc)
}

region_bare :: proc(ui: ^Context, box: Box, loc := #caller_location) -> Region {
	return region_raw(ui, box, nil, nil, loc)
}

region_raw :: proc(
	ui: ^Context,
	box: Box,
	draw: Draw_Proc = nil,
	data: rawptr = nil,
	loc := #caller_location,
) -> Region {
	id := make_id(ui, loc, box.key)
	region_box := box
	region_box.clip = true
	region_box.clickable = true
	new_node_idx := add_node(ui, id, .Box, region_box, {.Region})

	slots := make([]rawptr, 2, ui.temp)
	(^Draw_Proc)(&slots[0])^ = draw
	slots[1] = data

	ui.nodes[new_node_idx].draw = region_trampoline
	ui.nodes[new_node_idx].draw_data = &slots[0]
	ui.last_id = id
	ui.last_node = new_node_idx

	out: Region
	out.result = interact(ui, id)
	out.mods = ui.mods
	out.zoom = 1

	region_state, _ := get_state(ui, sub_id(id, REGION_STATE_TAG), Region_State)
	pointer := &ui.pointer
	pos := pointer.pos
	out.pointer = pos - {out.rect.x, out.rect.y}

	captured := false
	for button in Mouse_Button {
		if pointer.pressed[button] && out.hovered {
			out.went_down[button] = true
			region_state.captured[button] = true
		}

		if region_state.captured[button] && !pointer.down[button] {
			out.went_up[button] = true
			region_state.captured[button] = false
		}

		out.held[button] = region_state.captured[button] || out.went_up[button]
		captured = captured || region_state.captured[button]
	}

	tracking := out.hovered || captured || out.went_up != {}
	if tracking {
		if region_state.tracking {
			out.delta = pos - region_state.last
		}
		region_state.last = pos
	}
	region_state.tracking = tracking

	if ui.wheel_target == id && pointer.wheel != {} {
		out.wheel = pointer.wheel
		pointer.wheel = {}
	}

	if tracking && pointer_zoomed(pointer^) {
		out.zoom = pointer.zoom
		pointer.zoom = 1
	}

	dragged := captured && out.delta != {}
	if dragged || out.wheel != {} || out.zoom != 1 || out.went_down != {} || out.went_up != {} {
		ui.dirty = true
	}
	return out
}
