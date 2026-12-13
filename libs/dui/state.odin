package dui

State_Entry :: struct {
	data:    rawptr,
	type:    typeid,
	frame:   u64,
	destroy: proc(ui: ^UI, data: rawptr),
	path:    [16]Id,
	depth:   int,
}

@(private)
state_path :: proc(ui: ^UI, entry: ^State_Entry) {
	entry.depth = min(len(ui.stack), len(entry.path))
	for depth_idx in 0 ..< entry.depth {
		node_idx := ui.stack[depth_idx]
		entry.path[depth_idx] = ui.nodes[node_idx].id
	}
}

get_state :: proc(
	ui: ^UI,
	id: Id,
	$T: typeid,
	destroy: proc(ui: ^UI, data: rawptr) = nil,
) -> (
	state: ^T,
	fresh: bool,
) {
	if entry, ok := &ui.states[id]; ok {
		if entry.type == T {
			entry.frame = ui.frame
			state_path(ui, entry)
			return (^T)(entry.data), false
		}

		state_free(ui, entry)
		delete_key(&ui.states, id)
	}

	new_state := new(T, ui.allocator)
	ui.states[id] = {
		data    = new_state,
		type    = T,
		frame   = ui.frame,
		destroy = destroy,
	}
	state_path(ui, &ui.states[id])

	return new_state, true
}

@(private)
keep_state :: proc(ui: ^UI, id: Id) {
	if entry, ok := &ui.states[id]; ok {
		entry.frame = ui.frame
		state_path(ui, entry)
	}
}

peek_state :: proc(ui: ^UI, id: Id, $T: typeid) -> ^T {
	if entry, ok := ui.states[id]; ok && entry.type == T {
		return (^T)(entry.data)
	}

	return nil
}

state :: proc(ui: ^UI, $T: typeid, loc := #caller_location) -> ^T {
	scope_hash := mix(u64(current_scope(ui)), loc_hash(loc))
	state_hash := mix(scope_hash, 0x5717e)

	call_state, _ := get_state(ui, Id(state_hash), T)
	return call_state
}

state_free :: proc(ui: ^UI, entry: ^State_Entry) {
	if entry.type == Box_Motion {
		ui.box_motion_count -= 1
	}
	if entry.destroy != nil {
		entry.destroy(ui, entry.data)
	}

	free(entry.data, ui.allocator)
	entry.data = nil
}

gc_states :: proc(ui: ^UI) {
	dead_ids: [dynamic]Id
	culled_set: map[Id]bool
	culled_built := false
	has_culled := len(ui.cull_items) > 0 || len(ui.hidden_states) > 0

	for id, &entry in ui.states {
		if entry.frame >= ui.frame do continue
		if has_culled && entry.depth > 0 {
			if !culled_built {
				culled_built = true
				culled_set = make(
					map[Id]bool,
					len(ui.cull_items) + len(ui.hidden_states),
					ui.temp,
				)
				for hid in ui.hidden_states do culled_set[hid] = true
				for item in ui.cull_items do culled_set[item.id] = true
			}
			hidden := false
			for depth_idx in 0 ..< entry.depth {
				if entry.path[depth_idx] in culled_set {
					hidden = true
					break
				}
			}
			if hidden do continue
		}
		if dead_ids == nil do dead_ids = make([dynamic]Id, 0, 8, ui.temp)
		append(&dead_ids, id)
	}

	for id in dead_ids {
		entry := &ui.states[id]
		state_free(ui, entry)
		delete_key(&ui.states, id)
	}
}
