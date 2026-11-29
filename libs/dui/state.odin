package dui

State_Entry :: struct {
	data:    rawptr,
	type:    typeid,
	frame:   u64,
	destroy: proc(ui: ^Context, data: rawptr),
	path:    [16]Id,
	depth:   int,
}

@(private)
state_path :: proc(ui: ^Context, entry: ^State_Entry) {
	entry.depth = min(len(ui.stack), len(entry.path))
	for depth_idx in 0 ..< entry.depth {
		node_idx := ui.stack[depth_idx]
		entry.path[depth_idx] = ui.nodes[node_idx].id
	}
}

@(private)
state_hidden :: proc(ui: ^Context, entry: ^State_Entry) -> bool {
	if len(ui.culled) == 0 do return false

	for depth_idx in 0 ..< entry.depth {
		if entry.path[depth_idx] in ui.culled {
			return true
		}
	}
	return false
}

get_state :: proc(
	ui: ^Context,
	id: Id,
	$T: typeid,
	destroy: proc(ui: ^Context, data: rawptr) = nil,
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
keep_state :: proc(ui: ^Context, id: Id) {
	if entry, ok := &ui.states[id]; ok {
		entry.frame = ui.frame
		state_path(ui, entry)
	}
}

peek_state :: proc(ui: ^Context, id: Id, $T: typeid) -> ^T {
	if entry, ok := ui.states[id]; ok && entry.type == T {
		return (^T)(entry.data)
	}

	return nil
}

state :: proc(ui: ^Context, $T: typeid, loc := #caller_location) -> ^T {
	scope_hash := mix(u64(current_scope(ui)), loc_hash(loc))
	state_hash := mix(scope_hash, 0x5717e)

	call_state, _ := get_state(ui, Id(state_hash), T)
	return call_state
}

state_free :: proc(ui: ^Context, entry: ^State_Entry) {
	if entry.destroy != nil {
		entry.destroy(ui, entry.data)
	}

	free(entry.data, ui.allocator)
	entry.data = nil
}

gc_states :: proc(ui: ^Context) {
	dead_ids := make([dynamic]Id, 0, 8, ui.temp)
	for id, &entry in ui.states {
		is_dead := entry.frame < ui.frame && !state_hidden(ui, &entry)
		if is_dead do append(&dead_ids, id)
	}

	for id in dead_ids {
		entry := &ui.states[id]
		state_free(ui, entry)
		delete_key(&ui.states, id)
	}
}
