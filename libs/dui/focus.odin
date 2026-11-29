package dui

import "core:strings"
import "core:unicode/utf8"

TYPEAHEAD_RESET :: 0.7

register_focus :: proc(ui: ^Context, node_idx: i32) {
	node := &ui.nodes[node_idx]
	entry := Focus_Entry {
		id   = node.id,
		node = node_idx,
		trap = node.trap,
		tab  = .No_Tab not_in node.flags,
	}

	if len(ui.groups) > 0 {
		group := ui.groups[len(ui.groups) - 1]
		joins := .Roving_Item in node.flags || (ui.roving_every != 0 && group == ui.roving_every)
		if !joins && ui.toolbar != nil && ui.toolbar.group == group {
			joins = .Text_Input not_in node.flags
		}
		if joins {
			entry.group = group
			node.group = group
		}
	}
	append(&ui.focus_order, entry)
	if ui.label_focus {
		ui.label_focus = false
		if entry.tab && .Disabled not_in node.flags {
			set_focus(ui, node.id, false)
		}
	}
}

set_focus :: proc(ui: ^Context, id: Id, keyboard: bool) {
	ui.tab_start = 0
	ui.focus_orphan = 0
	if ui.focus != id {
		ui.focus = id
		ui.key_press = 0
		ui.dirty = true
	}
	ui.focus_visible = keyboard && id != 0
	ui.focus_by_key = keyboard
}

// Applied at frame end, and only if id is a live, enabled, focusable element.
focus :: proc(ui: ^Context, id: Id, prevent_scroll := false) {
	previous, known := ui.previous[id]
	if !known {
		ui.pending_focus = id
		ui.pending_scroll = !prevent_scroll
		return
	}
	if .Focusable not_in previous.flags || .Disabled in previous.flags || focus_hidden(ui, id) {
		return
	}

	if ui.focus != id && !prevent_scroll {
		ui.reveal = id
	}
	set_focus(ui, id, ui.keyboard_mode)
}

blur :: proc(ui: ^Context) {
	set_focus(ui, 0, false)
}

mark_stop :: proc(ui: ^Context, id: Id) {
	for entry_idx := len(ui.focus_order) - 1; entry_idx >= 0; entry_idx -= 1 {
		entry := &ui.focus_order[entry_idx]
		if entry.id == id {
			entry.stop = true
			return
		}
	}
}

@(private)
active_trap :: proc(ui: ^Context) -> Id {
	best: Id
	best_opened: u64
	for layer in ui.layers {
		if layer.modal && (best == 0 || layer.opened >= best_opened) {
			best = layer.id
			best_opened = layer.opened
		}
	}
	return best
}

@(private)
tab_candidates :: proc(ui: ^Context) -> [dynamic]Focus_Entry {
	trap := active_trap(ui)
	candidates := make([dynamic]Focus_Entry, 0, len(ui.focus_order), ui.temp)

	for entry in ui.focus_order {
		if !entry.tab do continue
		if trap != 0 && !node_inside_layer(ui, entry.node, trap) {
			continue
		}
		if focus_hidden(ui, entry.id) do continue

		if entry.group != 0 {
			stop := group_stop(ui, entry.group)
			if stop != entry.id do continue
		}
		append(&candidates, entry)
	}

	// Without Full Keyboard Access, Tab moves only between text fields and lists, as on macOS.
	if !ui.system.full_keyboard_access {
		typed := make([dynamic]Focus_Entry, 0, len(candidates), ui.temp)
		for entry in candidates {
			node := &ui.nodes[entry.node]
			#partial switch node.a11y.role {
			case .Text_Field, .Text_Area, .Password_Field, .Combobox, .Listbox:
				append(&typed, entry)
			case:
				if .Text_Input in node.flags {
					append(&typed, entry)
				}
			}
		}
		if len(typed) > 0 do return typed
	}
	return candidates
}

// Zero-size, or inside a zero-size ancestor, as of the last layout.
focus_hidden :: proc(ui: ^Context, id: Id, rects: ^map[Id]Prev = nil) -> bool {
	rects := rects
	if rects == nil {
		rects = &ui.previous
	}
	current := id
	for depth := 0; current != 0 && depth < MAX_CHAIN_DEPTH; depth += 1 {
		entry := rects[current] or_return
		if entry.rect.w <= 0 || entry.rect.h <= 0 {
			return true
		}
		if .Layer in entry.flags do return false

		current = entry.parent
	}
	return false
}

// The tab stop nearest to a focused element that is gone: walking up its old ancestors,
// the closest stop before it in the first one that still has any, else the closest after.
@(private)
nearest_stop :: proc(ui: ^Context, gone: Id) -> Id {
	gone_order := -1
	for id, order_idx in ui.prev_order {
		if id == gone {
			gone_order = order_idx
			break
		}
	}
	if gone_order < 0 do return 0

	candidates := tab_candidates(ui)
	ancestor := ui.previous[gone].parent
	for depth := 0; ancestor != 0 && depth < MAX_CHAIN_DEPTH; depth += 1 {
		ancestor_idx := find_node(ui, ancestor)
		if ancestor_idx >= 0 {
			before, after: Id
			before_at := -1
			after_at := len(ui.prev_order)
			for entry in candidates {
				if entry.id == gone || !node_inside(ui, entry.node, ancestor_idx) {
					continue
				}

				for id, order_idx in ui.prev_order {
					if id != entry.id do continue

					if order_idx < gone_order && order_idx > before_at {
						before = id
						before_at = order_idx
					}
					if order_idx > gone_order && order_idx < after_at {
						after = id
						after_at = order_idx
					}
					break
				}
			}
			if before != 0 do return before
			if after != 0 do return after
		}
		previous := ui.previous[ancestor] or_break
		if .Layer in previous.flags do break

		ancestor = previous.parent
	}
	return 0
}

@(private)
node_inside_layer :: proc(ui: ^Context, node: i32, layer: Id) -> bool {
	node_idx := node
	for depth := 0; node_idx >= 0 && depth < MAX_CHAIN_DEPTH; depth += 1 {
		if ui.nodes[node_idx].id == layer do return true

		node_idx = ui.nodes[node_idx].parent
	}
	return false
}

node_inside :: proc(ui: ^Context, node: i32, ancestor: i32) -> bool {
	node_idx := node
	for depth := 0; node_idx >= 0 && depth < MAX_CHAIN_DEPTH; depth += 1 {
		if node_idx == ancestor do return true

		node_idx = ui.nodes[node_idx].parent
	}
	return false
}

@(private)
group_stop :: proc(ui: ^Context, group: Id) -> Id {
	first: Id
	stop: Id
	for entry in ui.focus_order {
		if entry.group != group do continue

		if entry.id == ui.focus do return entry.id

		if first == 0 {
			first = entry.id
		}
		if entry.stop && stop == 0 {
			stop = entry.id
		}
	}

	if stop != 0 do return stop

	return first
}

focus_next :: proc(ui: ^Context, backwards: bool) {
	candidates := tab_candidates(ui)
	if len(candidates) == 0 do return

	from := ui.focus
	if ui.tab_start != 0 {
		from = ui.tab_start
	}
	from_idx := -1
	for entry, candidate_idx in candidates {
		if entry.id == from {
			from_idx = candidate_idx
			break
		}
	}

	if from_idx < 0 {
		focused_node := -1
		for entry in ui.focus_order {
			if entry.id == from {
				focused_node = int(entry.node)
			}
		}

		if focused_node >= 0 {
			for entry, candidate_idx in candidates {
				if int(entry.node) > focused_node {
					from_idx = candidate_idx - 1
					if backwards {
						from_idx = candidate_idx
					}
					break
				}
			}

			if from_idx < 0 {
				from_idx = len(candidates) - 1
				if backwards {
					from_idx = 0
				}
			}
		}
	}

	next: int
	if from_idx < 0 {
		next = 0
		if backwards {
			next = len(candidates) - 1
		}
	} else if backwards {
		next = (from_idx - 1 + len(candidates)) % len(candidates)
	} else {
		next = (from_idx + 1) % len(candidates)
	}
	set_focus(ui, candidates[next].id, true)
}

@(private)
pane_of :: proc(ui: ^Context, node: i32) -> i32 {
	node_idx := ui.nodes[node].parent
	for depth := 0; node_idx >= 0 && depth < MAX_CHAIN_DEPTH; depth += 1 {
		parent := &ui.nodes[node_idx]
		if .Layer in parent.flags do break

		is_pane_role := parent.a11y.role == .Group || parent.a11y.role == .Toolbar
		if is_pane_role && parent.a11y.label != "" {
			return node_idx
		}
		node_idx = parent.parent
	}
	return -1
}

// F6 on Windows and Linux: focus the first stop of the next labelled group or toolbar.
focus_pane :: proc(ui: ^Context, backwards: bool) {
	candidates := tab_candidates(ui)
	panes := make([dynamic]i32, 0, 8, ui.temp)
	firsts := make([dynamic]Id, 0, 8, ui.temp)
	current := -1
	for entry in candidates {
		pane := pane_of(ui, entry.node)
		if pane < 0 do continue

		pane_idx := -1
		for known, known_idx in panes {
			if known == pane {
				pane_idx = known_idx
			}
		}
		if pane_idx < 0 {
			pane_idx = len(panes)
			append(&panes, pane)
			append(&firsts, entry.id)
		}
		if entry.id == ui.focus {
			current = pane_idx
		}
	}
	if len(panes) == 0 do return

	next := 0
	if current >= 0 {
		step := 1
		if backwards {
			step = len(panes) - 1
		}
		next = (current + step) % len(panes)
	} else if backwards {
		next = len(panes) - 1
	}
	set_focus(ui, firsts[next], true)
}

Roving :: struct {
	horizontal: bool,
	vertical:   bool,
	loop:       bool,
	typeahead:  bool,
	home_end:   bool,
}

// With every set, each focusable inside joins the group, as in a toolbar.
roving_begin :: proc(ui: ^Context, group: Id, every := false) {
	append(&ui.groups, group)
	if every {
		ui.roving_every = group
	}
}

roving_end :: proc(ui: ^Context, group: Id, options: Roving) -> Id {
	pop(&ui.groups)
	if ui.roving_every == group {
		ui.roving_every = 0
	}

	members := make([dynamic]Focus_Entry, 0, 16, ui.temp)
	focus_idx := -1
	for entry in ui.focus_order {
		if entry.group != group do continue

		if entry.id == ui.focus {
			focus_idx = len(members)
		}
		append(&members, entry)
	}

	if focus_idx < 0 || len(members) == 0 {
		return 0
	}
	if options.typeahead {
		ui.ime.text = true
	}

	target := -1
	for &event in ui.events {
		if event.handled do continue

		if event.kind == .Key && event.mods == {} {
			step := 0
			#partial switch key_mirrored(ui, event.key) {
			case .Down:
				if options.vertical {
					step = 1
				}
			case .Up:
				if options.vertical {
					step = -1
				}
			case .Right:
				if options.horizontal {
					step = 1
				}
			case .Left:
				if options.horizontal {
					step = -1
				}
			case .Home:
				if options.home_end {
					target = 0
					event.handled = true
					continue
				}
			case .End:
				if options.home_end {
					target = len(members) - 1
					event.handled = true
					continue
				}
			}

			if step == 0 do continue

			current := focus_idx
			if target >= 0 {
				current = target
			}

			next := current + step
			if next < 0 {
				next = 0
				if options.loop {
					next = len(members) - 1
				}
			}
			if next >= len(members) {
				next = len(members) - 1
				if options.loop {
					next = 0
				}
			}

			target = next
			event.handled = true
		} else if event.kind == .Text && options.typeahead {
			current := focus_idx
			if target >= 0 {
				current = target
			}

			match := typeahead_match(ui, members[:], current, event.text)
			if match >= 0 {
				target = match
			}
			event.handled = true
		}
	}

	if target < 0 || target == focus_idx {
		return 0
	}

	set_focus(ui, members[target].id, true)
	return members[target].id
}

typeahead_match :: proc(ui: ^Context, members: []Focus_Entry, current: int, typed: string) -> int {
	labels := make([]string, len(members), ui.temp)
	for member, member_idx in members {
		labels[member_idx] = ui.nodes[member.node].a11y.label
	}
	return typeahead_index(ui, labels, current, typed)
}

@(private)
typeahead_index :: proc(ui: ^Context, labels: []string, current: int, typed: string) -> int {
	if ui.time - ui.typeahead_time > TYPEAHEAD_RESET {
		clear(&ui.typeahead)
	}
	ui.typeahead_time = ui.time
	append(&ui.typeahead, typed)

	query := strings.to_lower(string(ui.typeahead[:]), ui.temp)

	same_rune := true
	first_rune, _ := utf8.decode_rune_in_string(query)
	for r in query {
		if r != first_rune {
			same_rune = false
		}
	}

	member_count := len(labels)

	start := current
	if same_rune && len(query) > 1 {
		start = current + 1
	}
	if len(query) == 1 {
		start = current + 1
	}

	key := query
	if same_rune {
		key = query[:utf8.rune_size(first_rune)]
	}

	for k in 0 ..< member_count {
		member_idx := (start + k) % member_count
		label := strings.to_lower(labels[member_idx], ui.temp)
		if strings.has_prefix(label, key) do return member_idx
	}
	return -1
}
