package dui

State_Entry :: struct {
	data:    rawptr,
	type:    typeid,
	frame:   u64,
	destroy: proc(ui: ^UI, data: rawptr),
	// Every box it sits in: a box culled at any depth above it keeps it.
	path:    [dynamic]Id,
}

@(private)
state_path :: proc(ui: ^UI, entry: ^State_Entry) {
	clear(&entry.path)
	for node_idx in ui.stack {
		append(&entry.path, ui.nodes[node_idx].id)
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
	if len(ui.memo_stack) > 0 do append(&ui.memo_states, id)
	if entry, ok := &ui.states[id]; ok {
		invariant(entry.data != nil, "dui: live state has no data")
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
		path    = make([dynamic]Id, 0, len(ui.stack), ui.allocator),
	}
	state_path(ui, &ui.states[id])

	return new_state, true
}

@(private)
keep_state :: proc(ui: ^UI, id: Id) {
	if len(ui.memo_stack) > 0 do append(&ui.memo_states, id)
	if entry, ok := &ui.states[id]; ok {
		invariant(entry.data != nil, "dui: live state has no data")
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
	invariant(entry.data != nil, "dui: state freed twice")
	if entry.type == Box_Motion {
		ui.box_motion_count -= 1
		invariant(ui.box_motion_count >= 0, "dui: box motion count went negative")
	}
	if entry.destroy != nil {
		entry.destroy(ui, entry.data)
	}

	free(entry.data, ui.allocator)
	entry.data = nil
	delete(entry.path)
}

gc_states :: proc(ui: ^UI) {
	dead_ids: [dynamic]Id
	culled_set: map[Id]bool
	culled_built := false
	has_culled := len(ui.cull_items) > 0 || len(ui.hidden_states) > 0

	for id, &entry in ui.states {
		invariant(entry.frame <= ui.frame, "dui: state from a later frame")
		if entry.frame >= ui.frame do continue
		if has_culled && len(entry.path) > 0 {
			if !culled_built {
				culled_built = true
				culled_set = make(map[Id]bool, len(ui.cull_items) + len(ui.hidden_states), ui.temp)
				for hid in ui.hidden_states do culled_set[hid] = true
				for item in ui.cull_items do culled_set[item.id] = true
			}
			hidden := false
			for box_id in entry.path {
				if box_id in culled_set {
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

	when DUI_ASSERTS {
		box_motions: i32
		for _, entry in ui.states {
			if entry.type == Box_Motion do box_motions += 1
		}
		invariant(ui.box_motion_count == box_motions, "dui: box motion count differs from box motion states")
	}
}
