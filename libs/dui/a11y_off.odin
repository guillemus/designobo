package dui

// The tree left out: a native host sets UI.a11y_off while no assistive technology reads the tree,
// and build_a11y then builds only what the rest of dui needs of it.

// Whether a live region may read something out: one is in the tree, or one was before.
@(private)
a11y_live_anywhere :: proc(ui: ^UI) -> bool {
	if len(ui.live_seen) > 0 || len(ui.live_rows) > 0 do return true

	for &info in ui.node_a11ys {
		if info.live == .Polite || info.live == .Assertive do return true
		if info.role == .Status || info.role == .Log || info.role == .Alert do return true
	}
	for &node in ui.nodes {
		if node.a11y_idx >= 0 do continue
		if node.role == .Status || node.role == .Log || node.role == .Alert do return true
	}

	return false
}

// With the tree left out, a memo recorded in this build still keeps its part of the tree, as with
// the tree on, for when it is back: the ones the walk would reach unfolded record theirs. False
// while a modal layer or a menu is open, which take the whole walk.
@(private)
a11y_memos_record :: proc(ui: ^UI) -> bool {
	clear(&ui.a11y)
	clear(&ui.a11y_hashes)
	ui.a11y_hash = 0
	ui.a11y_frame = 0
	if len(ui.memos) == 0 do return true

	a11y_layers_find(ui)
	if ui.a11y_modal > 0 || len(ui.a11y_menus) > 0 do return false

	wf := A11y_Walk_Flags {
		has_transforms = len(ui.prev_frames) > 1,
		kept           = make([dynamic][2]int, ui.temp),
	}
	holders := make([dynamic]i32, ui.temp)
	node_idx: i32
	for node_idx < i32(len(ui.nodes)) {
		node := &ui.nodes[node_idx]
		invariant(node.end >= node_idx, "dui: a node's subtree ends before it")
		if .Hidden_A11y in node.flags {
			node_idx = node.end + 1
			continue
		}
		if .Memo_Record not_in node.bits {
			node_idx += 1
			continue
		}

		clear(&holders)
		for holder := node.parent; holder >= 0; holder = ui.nodes[holder].parent {
			append(&holders, holder)
		}
		folded := false
		disabled := false
		#reverse for holder in holders {
			folded = a11y_folds_children(ui, holder, folded)
			disabled ||= .Disabled in ui.nodes[holder].flags
		}
		if !folded {
			clear(&ui.a11y)
			a11y_walk(ui, &wf, node_idx, -1, false, disabled)
		}
		node_idx = node.end + 1
	}
	clear(&ui.a11y)
	return true
}

// The accessibility tree of the last frame. While the host leaves it out (UI.a11y_off), this
// builds it, so call it between frames: after frame_end and before the next frame_begin.
a11y_now :: proc(ui: ^UI) -> []A11y_Node {
	if !ui.a11y_off || ui.a11y_frame == ui.frame || ui.in_frame || len(ui.nodes) == 0 {
		return ui.a11y[:]
	}

	ui.a11y_off = false
	_ = build_a11y(ui)
	ui.a11y_off = true
	ui.out.a11y = ui.a11y[:]
	return ui.a11y[:]
}

// Builds the accessibility tree again from the next build, or leaves it out. Turned on between
// frames, the last frame's tree is built at once. For a host that knows whether AT reads it.
a11y_tree_set :: proc(ui: ^UI, on: bool) {
	if on == !ui.a11y_off do return

	if on do _ = a11y_now(ui)
	ui.a11y_off = !on
}

// Whether focus is on a password field, which keeps secure input on; with the tree left out, from
// the focused node and the ones holding it.
@(private)
a11y_focus_password :: proc(ui: ^UI) -> bool {
	if ui.focus == 0 do return false

	if !ui.a11y_off || ui.a11y_frame == ui.frame {
		for node in ui.a11y {
			if node.id == ui.focus do return node.role == .Password_Field
		}
		return false
	}

	at := prev_find(ui, ui.focus)
	if at < 0 || int(at) >= len(ui.nodes) || ui.nodes[at].id != ui.focus {
		at = find_node(ui, ui.focus)
	}
	if at < 0 || node_role(ui, &ui.nodes[at]) != .Password_Field do return false

	for holder := at; holder >= 0; holder = ui.nodes[holder].parent {
		if .Hidden_A11y in ui.nodes[holder].flags do return false
	}
	return true
}
