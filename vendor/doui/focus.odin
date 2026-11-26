package doui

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

	if .Roving_Item in node.flags && len(ui.groups) > 0 {
		entry.group = ui.groups[len(ui.groups) - 1]
		node.group = entry.group
	}
	append(&ui.focus_order, entry)
}

set_focus :: proc(ui: ^Context, id: Id, keyboard: bool) {
	if ui.focus != id {
		ui.focus = id
		ui.dirty = true
	}
	ui.focus_visible = keyboard && id != 0
	ui.focus_by_key = keyboard
}

focus :: proc(ui: ^Context, id: Id) {
	set_focus(ui, id, ui.keyboard_mode)
}

blur :: proc(ui: ^Context) {
	set_focus(ui, 0, false)
}

mark_stop :: proc(ui: ^Context, id: Id) {
	for entry_idx := len(ui.focus_order) - 1; entry_idx >= 0; entry_idx -= 1 {
		if ui.focus_order[entry_idx].id == id {
			ui.focus_order[entry_idx].stop = true
			return
		}
	}
}

@(private)
active_trap :: proc(ui: ^Context) -> Id {
	best: Id
	best_order: u64
	for layer in ui.layers {
		if layer.modal && layer.order >= best_order {
			best = layer.id
			best_order = layer.order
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
		if trap != 0 && !node_inside_layer(ui, entry.node, trap) do continue

		if entry.group != 0 {
			stop := group_stop(ui, entry.group)
			if stop != entry.id do continue
		}
		append(&candidates, entry)
	}
	return candidates
}

@(private)
node_inside_layer :: proc(ui: ^Context, node: i32, layer: Id) -> bool {
	node_idx := node
	for depth := 0; node_idx >= 0 && depth < MAX_CHAIN_DEPTH; depth += 1 {
		if ui.nodes[node_idx].id == layer {
			return true
		}
		node_idx = ui.nodes[node_idx].parent
	}
	return false
}

node_inside :: proc(ui: ^Context, node: i32, ancestor: i32) -> bool {
	node_idx := node
	for depth := 0; node_idx >= 0 && depth < MAX_CHAIN_DEPTH; depth += 1 {
		if node_idx == ancestor {
			return true
		}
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

		if entry.id == ui.focus {
			return entry.id
		}
		if first == 0 {
			first = entry.id
		}
		if entry.stop && stop == 0 {
			stop = entry.id
		}
	}

	if stop != 0 {
		return stop
	}
	return first
}

focus_next :: proc(ui: ^Context, backwards: bool) {
	candidates := tab_candidates(ui)
	if len(candidates) == 0 do return

	at := -1
	for entry, candidate_idx in candidates {
		if entry.id == ui.focus {
			at = candidate_idx
			break
		}
	}

	if at < 0 {
		focused_node := -1
		for entry in ui.focus_order {
			if entry.id == ui.focus {
				focused_node = int(entry.node)
			}
		}

		if focused_node >= 0 {
			for entry, candidate_idx in candidates {
				if int(entry.node) > focused_node {
					at = candidate_idx - 1
					if backwards {
						at = candidate_idx
					}
					break
				}
			}

			if at < 0 {
				at = len(candidates) - 1
				if backwards {
					at = 0
				}
			}
		}
	}

	next: int
	if at < 0 {
		next = 0
		if backwards {
			next = len(candidates) - 1
		}
	} else if backwards {
		next = (at - 1 + len(candidates)) % len(candidates)
	} else {
		next = (at + 1) % len(candidates)
	}
	set_focus(ui, candidates[next].id, true)
}

Roving :: struct {
	horizontal: bool,
	vertical:   bool,
	loop:       bool,
	typeahead:  bool,
	home_end:   bool,
}

roving_begin :: proc(ui: ^Context, group: Id) {
	append(&ui.groups, group)
}

roving_end :: proc(ui: ^Context, group: Id, options: Roving) -> Id {
	pop(&ui.groups)

	members := make([dynamic]Focus_Entry, 0, 16, ui.temp)
	at := -1
	for entry in ui.focus_order {
		if entry.group != group do continue

		if entry.id == ui.focus {
			at = len(members)
		}
		append(&members, entry)
	}

	if at < 0 || len(members) == 0 {
		return 0
	}

	target := -1
	for &event in ui.events {
		if event.handled do continue

		if event.kind == .Key && event.mods == {} {
			step := 0
			#partial switch event.key {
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

			current := at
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
			current := at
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

	if target < 0 || target == at {
		return 0
	}

	set_focus(ui, members[target].id, true)
	return members[target].id
}

typeahead_match :: proc(ui: ^Context, members: []Focus_Entry, current: int, typed: string) -> int {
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

	member_count := len(members)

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
		member_node := ui.nodes[members[member_idx].node]
		label := strings.to_lower(member_node.a11y.label, ui.temp)
		if strings.has_prefix(label, key) {
			return member_idx
		}
	}
	return -1
}
