package dui

// What each painted node was last frame, kept in node order. Frames mostly build the same nodes
// in the same order, so a node is found at the position the build has reached, without hashing;
// prev_index finds the rest, and only changes for nodes that moved.

// The index of id in ui.previous, or -1. build: id belongs to the node being built (or just
// built), so the position found is where the next ones will be too.
@(private)
prev_find :: proc(ui: ^UI, id: Id, build := false) -> i32 {
	entries := ui.previous[:]
	if id == 0 || len(entries) == 0 do return -1
	if id == ui.prev_last do return ui.prev_last_at

	next := i32(len(ui.nodes)) + ui.prev_shift
	for at in ([2]i32{next, next - 1}) {
		if at >= 0 && int(at) < len(entries) && entries[at].id == id {
			ui.prev_last, ui.prev_last_at = id, at
			return at
		}
	}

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
remembered_get :: proc(ui: ^UI, id: Id, painted: i32) -> (Remembered, bool) {
	if !painted_whole(ui, painted) do return ui.remembered[id]

	entry := ui.previous[painted]
	return {entry.rect, entry.clip, entry.scroll_offset, entry.scroller, entry.parent_width}, true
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

	for entry, at in fresh {
		if entry.id == 0 do continue
		if at < len(old) && old[at].id == entry.id do continue

		ui.prev_index[entry.id] = i32(at)
	}

	ui.previous, ui.current = ui.current, ui.previous
	ui.prev_last = 0
	ui.prev_shift = 0
}
