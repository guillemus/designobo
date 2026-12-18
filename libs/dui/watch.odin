package dui

// What the last build asked about the pointer. A pointer move that none of it can see runs no
// frame (pointer_move_unseen), so every read of where the pointer is goes through this file.
@(private)
Pointer_Watch :: struct {
	// Something read the pointer's position or whether it moved.
	position:   bool,
	// Something read the whole hit chain or the hot node, not one node's hover.
	chain:      bool,
	// Something asked whether the pointer is over anything at all.
	over_any:   bool,
	// The nodes whose hover was asked for.
	hovers:     [dynamic]Id,
	// The rects asked about in pointer_in, with the answer given.
	rects:      [dynamic]Watched_Rect,
	inside:     bool,
	old_chain:  [dynamic]Id,
	// One bit for each id on the hit chain, so most nodes are known off it without a look.
	chain_bits: u64,
}

@(private)
chain_bit :: #force_inline proc(id: Id) -> u64 {
	return 1 << (u64(id) & 63)
}

@(private)
Watched_Rect :: struct {
	rect:   Rect,
	inside: bool,
}

// Whether the pointer is inside rect. Unlike pointer_pos, moves that leave the answer as it is
// run no frame.
pointer_in :: proc(ui: ^UI, rect: Rect) -> bool {
	inside := ui.pointer.inside && rect_contains(rect, ui.pointer.raw_pos)
	append(&ui.watch.rects, Watched_Rect{rect, inside})
	return inside
}

// Where the pointer is, in window points. A build that reads it runs again on every move.
pointer_pos :: proc(ui: ^UI) -> Vec2 {
	ui.watch.position = true
	return ui.pointer.raw_pos
}

// Whether the pointer moved since the last frame.
pointer_moved :: proc(ui: ^UI) -> bool {
	ui.watch.position = true
	return ui.pointer.raw_moved
}

@(private)
hit_chain :: proc(ui: ^UI) -> []Id {
	ui.watch.chain = true
	return ui.chain[:]
}

@(private)
hot_node :: proc(ui: ^UI) -> Id {
	ui.watch.chain = true
	return ui.hot
}

@(private)
watch_hover :: proc(ui: ^UI, id: Id) {
	hovers := &ui.watch.hovers
	if count := len(hovers); count > 0 && hovers[count - 1] == id do return

	append(hovers, id)
}

@(private)
watch_begin :: proc(ui: ^UI) {
	ui.watch.position = false
	ui.watch.chain = false
	ui.watch.over_any = false
	clear(&ui.watch.hovers)
	clear(&ui.watch.rects)
}

@(private)
hover_watched :: proc(ui: ^UI, id: Id) -> bool {
	for watched in ui.watch.hovers {
		if watched == id do return true
	}
	return false
}

@(private)
pointer_acted :: proc(pointer: Pointer) -> bool {
	return(
		pointer.pressed != {} ||
		pointer.released != {} ||
		pointer.wheel != {} ||
		pointer_zoomed(pointer) ||
		pointer.pinch != .None \
	)
}

// Whether a frame now would show what the last one did: the only input since then is the pointer
// moving, nothing in the last build read where it is, and no node whose hover was asked for
// gained or lost it. A host then runs no frame.
pointer_move_unseen :: proc(ui: ^UI) -> bool {
	pointer := &ui.pointer
	watch := &ui.watch
	if ui.in_frame || ui.frame == 0 do return false
	if len(ui.pending) > 0 || ui.keys_changed || pointer_acted(pointer^) do return false
	if ui.repaint || ui.out.rerun || ui.out.next_frame || ui.out.hide_pointer do return false
	if pointer.down != {} || ui.active != 0 || ui.drag.active || ui.drag_over do return false
	if ui.touch.down || ui.touch.fling != {} do return false
	if watch.position || watch.chain || pointer.inside != watch.inside do return false
	for watched in watch.rects {
		if rect_contains(watched.rect, pointer.raw_pos) != watched.inside do return false
	}
	// A watched clipboard is read in frames, which moves used to keep coming.
	clip := &ui.clip_watch
	if clip.watching &&
	   ui.host.clipboard_count != nil &&
	   ui.host.clipboard_count(ui.host.user) != clip.seen {
		return false
	}

	clear(&watch.old_chain)
	append(&watch.old_chain, ..ui.chain[:])
	old_hot := ui.hot
	compute_chain(ui)
	if ui.hot == old_hot do return true

	unseen := pick_cursor(ui) == ui.out.cursor
	if watch.over_any && (old_hot == 0) != (ui.hot == 0) do unseen = false
	for id in watch.old_chain {
		if !unseen do break
		unseen = pointer_over_raw(ui, id) || !hover_watched(ui, id)
	}
	for id in ui.chain {
		if !unseen do break
		was_over := false
		for old_id in watch.old_chain {
			if old_id == id {
				was_over = true
				break
			}
		}
		unseen = was_over || !hover_watched(ui, id)
	}
	// Asking again before the frame runs gets the same answer.
	if !unseen {
		clear(&ui.chain)
		append(&ui.chain, ..watch.old_chain[:])
		watch.chain_bits = 0
		for id in ui.chain do watch.chain_bits |= chain_bit(id)
		ui.hot = old_hot
	}
	return unseen
}
