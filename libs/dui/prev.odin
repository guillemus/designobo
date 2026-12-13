package dui

// What each painted node was last frame, kept in node order. Frames mostly build the same nodes
// in the same order, so a node is found at the position the build has reached, without hashing;
// prev_index finds the rest, and only changes for nodes that moved.

// The index of id in ui.previous, or -1. build: id belongs to the node being built (or just
// built), so the position found is where the next ones will be too.
@(private)
prev_find :: #force_inline proc(ui: ^UI, id: Id, build := false) -> i32 {
	entries := ui.previous[:]
	if id == 0 || len(entries) == 0 do return -1
	if id == ui.prev_last do return ui.prev_last_at

	next := i32(len(ui.nodes)) + ui.prev_shift
	if next >= 0 && int(next) < len(entries) && entries[next].id == id {
		ui.prev_last, ui.prev_last_at = id, next
		return next
	}
	prev_at := next - 1
	if prev_at >= 0 && int(prev_at) < len(entries) && entries[prev_at].id == id {
		ui.prev_last, ui.prev_last_at = id, prev_at
		return prev_at
	}

	return prev_find_map(ui, id, build)
}

@(private = "file")
prev_find_map :: proc(ui: ^UI, id: Id, build: bool) -> i32 {
	entries := ui.previous[:]
	at, ok := ui.prev_index[id]
	if !ok || int(at) >= len(entries) || entries[at].id != id do return -1

	ui.prev_last, ui.prev_last_at = id, at
	if build do ui.prev_shift = at - i32(len(ui.nodes))
	return at
}

@(private)
prev_build :: proc(ui: ^UI, id: Id) -> i32 {
	return prev_find(ui, id, true)
}

// id's node as it was painted last frame.
prev_get :: proc(ui: ^UI, id: Id, build := false) -> (Prev, bool) #optional_ok {
	at := prev_find(ui, id, build)
	if at < 0 do return {}, false

	return ui.previous[at], true
}

// Where culling last saw id: painted last frame, or culled since. A culled run's spacer has its
// first item's id, but not that item's rect.
@(private)
painted_whole :: proc(ui: ^UI, at: i32) -> bool {
	return at >= 0 && .Culled not_in ui.previous[at].flags
}

@(private)
rem_group_add :: #force_inline proc(ui: ^UI, grp: Remembered_Group) -> i32 {
	n := len(ui.rem_groups)
	if n > 0 && ui.rem_groups[n - 1] == grp {
		return i32(n - 1)
	}
	idx := i32(n)
	append(&ui.rem_groups, grp)
	return idx
}

@(private)
rem_put :: proc(ui: ^UI, id: Id, rect: Rect, grp: Remembered_Group) -> i32 {
	gidx := rem_group_add(ui, grp)
	if idx, ok := ui.rem_index[id]; ok {
		ui.rem_items[idx] = {id = id, rect = rect, group = gidx}
		return idx
	}
	idx := i32(len(ui.rem_items))
	append(&ui.rem_items, Remembered_Item{id = id, rect = rect, group = gidx})
	ui.rem_index[id] = idx
	return idx
}

@(private)
rem_delete :: #force_inline proc(ui: ^UI, id: Id) {
	if idx, ok := ui.rem_index[id]; ok {
		ui.rem_items[idx].group = -1
		delete_key(&ui.rem_index, id)
	}
}

@(private)
rem_delete_idx :: #force_inline proc(ui: ^UI, idx: i32, id: Id) {
	if idx >= 0 && int(idx) < len(ui.rem_items) && ui.rem_items[idx].id == id {
		ui.rem_items[idx].group = -1
		delete_key(&ui.rem_index, id)
	} else {
		rem_delete(ui, id)
	}
}

@(private)
rem_compact :: proc(ui: ^UI) {
	if len(ui.rem_index) > REMEMBERED_LIMIT {
		clear(&ui.rem_items)
		clear(&ui.rem_groups)
		clear(&ui.rem_index)
		return
	}
	if len(ui.rem_items) <= 4096 || len(ui.rem_items) <= 2 * len(ui.rem_index) + 1024 {
		return
	}
	write := 0
	for read in 0 ..< len(ui.rem_items) {
		item := ui.rem_items[read]
		if item.group < 0 do continue
		if write != read {
			ui.rem_items[write] = item
			ui.rem_index[item.id] = i32(write)
		}
		write += 1
	}
	resize(&ui.rem_items, write)
}

@(private)
remembered_get :: proc(ui: ^UI, id: Id, painted: i32) -> (Remembered, bool) {
	if painted_whole(ui, painted) {
		entry := ui.previous[painted]
		return {entry.rect, entry.clip, entry.scroll_offset, entry.scroller, entry.parent_width}, true
	}

	idx, ok := ui.rem_index[id]
	if !ok do return {}, false
	item := &ui.rem_items[idx]
	if item.group < 0 do return {}, false
	grp := &ui.rem_groups[item.group]
	return {item.rect, grp.clip, grp.scroll_offset, grp.scroller, grp.parent_width}, true
}

// After painting: the frame's records become the previous ones. Only nodes that changed
// position are written to the index; entries it holds for gone nodes fail the id check.
@(private)
prev_swap :: proc(ui: ^UI) {
	old := ui.previous[:]
	fresh := ui.current[:]
	if len(ui.prev_index) > 2 * len(fresh) + 1024 {
		clear(&ui.prev_index)
		old = nil
	}

	has_rem := len(ui.rem_index) > 0
	for entry, at in fresh {
		if entry.id == 0 do continue
		if at < len(old) &&
		   old[at].id == entry.id &&
		   (.Culled in old[at].flags) == (.Culled in entry.flags) {
			continue
		}

		ui.prev_index[entry.id] = i32(at)
		if has_rem && .Culled not_in entry.flags {
			rem_delete(ui, entry.id)
		}
	}

	ui.previous, ui.current = ui.current, ui.previous
	ui.prev_last = 0
	ui.prev_shift = 0
}
