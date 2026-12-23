package dui

import "core:slice"
import "core:strings"
import "core:unicode/utf8"

TYPEAHEAD_RESET :: 0.7

register_focus :: proc(ui: ^UI, node_idx: i32) {
	node := &ui.nodes[node_idx]
	trap := ui.traps[len(ui.traps) - 1] if len(ui.traps) > 0 else 0
	entry := Focus_Entry {
		id   = node.id,
		node = node_idx,
		trap = trap,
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
		}
	}
	array_push(&ui.focus_order, entry)
	if ui.label_focus {
		ui.label_focus = false
		if entry.tab && .Disabled not_in node.flags {
			set_focus(ui, node.id, false)
		}
	}
}

set_focus :: proc(ui: ^UI, id: Id, keyboard: bool) {
	ui.tab_start = 0
	ui.focus_orphan = 0
	if ui.focus != id {
		ui.focus = id
		ui.key_press = 0
		ui.dirty = true
	}
	ui.focus_visible = keyboard && id != 0
	ui.focus_by_key = keyboard && id != 0
	invariant(!ui.focus_visible || ui.focus != 0, "dui: focus is visible with nothing focused")
	invariant(!ui.focus_by_key || ui.focus != 0, "dui: keyboard focus with nothing focused")
}

// Applied at frame end, and only if id is a live, enabled, focusable element.
focus :: proc(ui: ^UI, id: Id, prevent_scroll := false) {
	previous, known := prev_get(ui, id)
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

blur :: proc(ui: ^UI) {
	set_focus(ui, 0, false)
}

mark_stop :: proc(ui: ^UI, id: Id) {
	for entry_idx := len(ui.focus_order) - 1; entry_idx >= 0; entry_idx -= 1 {
		entry := &ui.focus_order[entry_idx]
		if entry.id == id {
			entry.stop = true
			return
		}
	}
}

@(private)
active_trap :: proc(ui: ^UI) -> Id {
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
tab_candidates :: proc(ui: ^UI) -> [dynamic]Focus_Entry {
	trap := active_trap(ui)
	candidates := make([dynamic]Focus_Entry, 0, len(ui.focus_order), ui.temp)

	// Each group's stop, worked out in one pass as group_stop does.
	stops: map[Id]Group_Stop
	for entry in ui.focus_order {
		if entry.group == 0 do continue

		if stops == nil do stops = make(map[Id]Group_Stop, 16, ui.temp)
		group := stops[entry.group]
		if group.focused do continue

		if entry.id == ui.focus {
			group.focused = true
			group.stop = entry.id
		} else {
			if group.first == 0 do group.first = entry.id
			if entry.stop && group.stop == 0 do group.stop = entry.id
		}
		stops[entry.group] = group
	}

	for entry in ui.focus_order {
		if !entry.tab do continue
		if trap != 0 && !node_inside_layer(ui, entry.node, trap) {
			continue
		}
		if focus_hidden(ui, entry.id) do continue

		if entry.group != 0 {
			group := stops[entry.group]
			stop := group.stop
			if stop == 0 do stop = group.first
			when DUI_ASSERTS {
				invariant(stop == group_stop(ui, entry.group), "dui: a group's stop differs from group_stop")
			}
			if stop != entry.id do continue
		}
		append(&candidates, entry)
	}

	// Without Full Keyboard Access, Tab moves only between text fields and lists, as on macOS.
	if !ui.system.full_keyboard_access {
		typed := make([dynamic]Focus_Entry, 0, len(candidates), ui.temp)
		for entry in candidates {
			node := &ui.nodes[entry.node]
			#partial switch node_role(ui, node) {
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
focus_hidden :: proc(ui: ^UI, id: Id) -> bool {
	current := id
	for depth := 0; current != 0 && depth < MAX_CHAIN_DEPTH; depth += 1 {
		entry := prev_get(ui, current) or_return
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
nearest_stop :: proc(ui: ^UI, gone: Id) -> Id {
	gone_order := -1
	for id, order_idx in ui.prev_order {
		if id == gone {
			gone_order = order_idx
			break
		}
	}
	if gone_order < 0 do return 0

	candidates := tab_candidates(ui)
	// Where each one was in the last order, the first time it was there.
	orders := make(map[Id]int, len(ui.prev_order), ui.temp)
	for id, order_idx in ui.prev_order {
		if id not_in orders do orders[id] = order_idx
	}
	ancestor := prev_get(ui, gone).parent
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

				order_idx := orders[entry.id] or_continue
				if order_idx < gone_order && order_idx > before_at {
					before = entry.id
					before_at = order_idx
				}
				if order_idx > gone_order && order_idx < after_at {
					after = entry.id
					after_at = order_idx
				}
			}
			if before != 0 do return before
			if after != 0 do return after
		}
		previous := prev_get(ui, ancestor) or_break
		if .Layer in previous.flags do break

		ancestor = previous.parent
	}
	return 0
}

// Looks for where focus goes when the control that had it is gone and some of what was around it is
// not built. What was before it is noted, then the next build builds everything, and the tab stop
// nearest to where it was takes the focus.
@(private)
Focus_Search :: struct {
	// Until the next build is done, with nothing focused.
	waits:     bool,
	gone:      Id,
	frame:     u64,
	keyboard:  bool,
	// What came before it in the last build, built or not, the nearest first; what holds it too.
	before:    [dynamic]Id,
	// What it was inside of, from the inside out, up to a layer.
	ancestors: [dynamic]Id,
	// What was there to take focus: the stops in the last build, and what was not built in it.
	stops:     [dynamic]Id,
	unbuilt:   [dynamic]Id,
	// A row of a rows list that is gone with the focus in it, and the rows that were before it.
	row:       Id,
	rows:      [dynamic]Id,
	// That list, until the search is over.
	list:      Id,
}

@(private)
focus_search_start :: proc(ui: ^UI, gone: Id, keyboard: bool) {
	search := &ui.focus_search
	search.gone = gone
	search.frame = ui.frame
	search.keyboard = keyboard

	// Focus was sent to one that never took it, as a disabled row.
	if !slice.contains(ui.prev_order[:], gone) {
		focus_search_take(ui, 0)
		return
	}

	all_built := len(ui.cull_items) == 0 && search.row == 0
	if all_built && len(ui.prev_cull_items) == 0 {
		focus_search_take(ui, nearest_stop(ui, gone))
		return
	}

	focus_search_note(ui, gone)
	search.waits = true
	ui.dirty = true
	ui.full_next = true
}

@(private)
focus_search_end :: proc(ui: ^UI) {
	search := &ui.focus_search
	if !search.waits do return

	search.waits = false
	if ui.focus != 0 || ui.focus_restore != 0 do return

	if in_focus_order(ui, search.gone) {
		set_focus(ui, search.gone, search.keyboard)
		return
	}
	focus_search_take(ui, focus_search_find(ui))
}

@(private = "file")
focus_search_take :: proc(ui: ^UI, near: Id) {
	if near == 0 {
		ui.focus_orphan = 3
		return
	}

	set_focus(ui, near, ui.focus_search.keyboard)
	ui.focus_dropped = ui.focus_search.gone
	ui.focus_dropped_frame = ui.focus_search.frame
	ui.focus_fallback = near
	// What is beside it now may be out of view, and is to stay built from here on.
	ui.full_next = !ui.no_cull
}

@(private = "file")
focus_search_note :: proc(ui: ^UI, gone: Id) {
	search := &ui.focus_search
	clear(&search.before)
	clear(&search.ancestors)
	gone_at := prev_find(ui, gone)
	if gone_at < 0 do return

	ancestor := ui.previous[gone_at].parent
	for depth := 0; ancestor != 0 && depth < MAX_CHAIN_DEPTH; depth += 1 {
		append(&search.ancestors, ancestor)
		previous := prev_get(ui, ancestor) or_break
		if .Layer in previous.flags do break

		ancestor = previous.parent
	}

	clear(&search.stops)
	clear(&search.unbuilt)
	append(&search.stops, ..ui.prev_order[:])
	for item in ui.prev_cull_items do append(&search.unbuilt, item.id)

	// A run of what was not built has one record, with the id of its first.
	culled := ui.prev_cull_items[:]
	run_starts := make([dynamic]int, 0, 16, ui.temp)
	item_idx := 0
	for entry in ui.previous[:gone_at] {
		if entry.id == 0 || .Culled not_in entry.flags do continue

		for item_idx < len(culled) && culled[item_idx].id != entry.id do item_idx += 1
		append(&run_starts, item_idx)
	}
	run_end := len(culled)
	for entry in ui.previous[gone_at:] {
		if entry.id == 0 || .Culled not_in entry.flags do continue

		for item, idx in culled[item_idx:] {
			if item.id != entry.id do continue

			run_end = item_idx + idx
			break
		}
		break
	}

	#reverse for entry in ui.previous[:gone_at] {
		if entry.id == 0 do continue

		if .Culled in entry.flags {
			run_start := pop(&run_starts)
			#reverse for item in culled[run_start:run_end] do append(&search.before, item.id)
			run_end = run_start
			continue
		}
		append(&search.before, entry.id)
		if entry.id == search.row do append(&search.before, ..search.rows[:])
	}
}

// was_there has the stops there were, and as false what was not built, which may have held any.
@(private = "file")
focus_search_knows :: proc(ui: ^UI, was_there: map[Id]bool, entry: Focus_Entry) -> bool {
	if entry.id in was_there do return true

	node_idx := entry.node
	for depth := 0; node_idx >= 0 && depth < MAX_CHAIN_DEPTH; depth += 1 {
		node := &ui.nodes[node_idx]
		built, known := was_there[node.id]
		if known && !built do return true
		// A list doesn't say which of its rows were there.
		if node.parent >= 0 && ui.focus_search.list != 0 && ui.nodes[node.parent].id == ui.focus_search.list {
			return true
		}
		node_idx = node.parent
	}
	return false
}

// As nearest_stop, but by the nearest thing before the one that is gone that is still there,
// which may not have been built when it went.
@(private = "file")
focus_search_find :: proc(ui: ^UI) -> Id {
	search := &ui.focus_search
	node_of := make(map[Id]i32, len(ui.nodes), ui.temp)
	for &node, node_idx in ui.nodes {
		if node.id != 0 && .Culled not_in node.flags do node_of[node.id] = i32(node_idx)
	}

	// Where the one that is gone would be: after all that came before it.
	place := i32(-1)
	for id in search.before {
		node_idx := node_of[id] or_continue
		place = ui.nodes[node_idx].end + 1
		for ancestor in search.ancestors {
			if ancestor == id do place = node_idx + 1
		}
		break
	}
	if place < 0 do return 0

	// One that is new is not taken, as it isn't by nearest_stop.
	was_there := make(map[Id]bool, len(search.stops) + len(search.unbuilt), ui.temp)
	for id in search.stops do was_there[id] = true
	for id in search.unbuilt do was_there[id] = false
	candidates := make([dynamic]Focus_Entry, 0, len(ui.focus_order), ui.temp)
	for entry in tab_candidates(ui) {
		if focus_search_knows(ui, was_there, entry) do append(&candidates, entry)
	}

	for ancestor in search.ancestors {
		ancestor_idx := node_of[ancestor] or_continue
		ancestor_end := ui.nodes[ancestor_idx].end
		before, after: Id
		for entry in candidates {
			if entry.node < ancestor_idx || entry.node > ancestor_end do continue

			if entry.node < place {
				before = entry.id
			} else if after == 0 {
				after = entry.id
			}
		}
		if before != 0 do return before
		if after != 0 do return after
	}
	return 0
}

@(private)
node_inside_layer :: proc(ui: ^UI, node: i32, layer: Id) -> bool {
	node_idx := node
	for depth := 0; node_idx >= 0 && depth < MAX_CHAIN_DEPTH; depth += 1 {
		if ui.nodes[node_idx].id == layer do return true

		node_idx = ui.nodes[node_idx].parent
	}
	return false
}

node_inside :: proc(ui: ^UI, node: i32, ancestor: i32) -> bool {
	node_idx := node
	for depth := 0; node_idx >= 0 && depth < MAX_CHAIN_DEPTH; depth += 1 {
		if node_idx == ancestor do return true

		node_idx = ui.nodes[node_idx].parent
	}
	return false
}

@(private)
Group_Stop :: struct {
	first:   Id,
	stop:    Id,
	focused: bool,
}

@(private)
group_stop :: proc(ui: ^UI, group: Id) -> Id {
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

focus_next :: proc(ui: ^UI, backwards: bool) {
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
pane_of :: proc(ui: ^UI, node: i32) -> i32 {
	node_idx := ui.nodes[node].parent
	for depth := 0; node_idx >= 0 && depth < MAX_CHAIN_DEPTH; depth += 1 {
		parent := &ui.nodes[node_idx]
		if .Layer in parent.flags do break

		role := node_role(ui, parent)
		is_pane_role := role == .Group || role == .Toolbar
		if is_pane_role && node_a11y_label(ui, parent) != "" {
			return node_idx
		}
		node_idx = parent.parent
	}
	return -1
}

// F6 on Windows and Linux: focus the first stop of the next labelled group or toolbar.
focus_pane :: proc(ui: ^UI, backwards: bool) {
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
	invariant(len(firsts) == len(panes), "dui: focus panes and their first stops differ in count")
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
roving_begin :: proc(ui: ^UI, group: Id, every := false) {
	append(&ui.groups, group)
	if ui.group_starts == nil do ui.group_starts = make(map[Id]i32, 16, ui.temp)
	if group not_in ui.group_starts do ui.group_starts[group] = i32(len(ui.focus_order))
	if every {
		ui.roving_every = group
	}
}

roving_end :: proc(ui: ^UI, group: Id, options: Roving) -> Id {
	invariant(len(ui.groups) > 0, "dui: roving_end called with no roving group open")
	invariant(
		len(ui.groups) > 0 && ui.groups[len(ui.groups) - 1] == group,
		"dui: roving_end closed the wrong roving group",
	)
	pop(&ui.groups)
	if ui.roving_every == group {
		ui.roving_every = 0
	}
	when DUI_ASSERTS {
		every_open := ui.roving_every == 0
		for open_group in ui.groups {
			if open_group == ui.roving_every do every_open = true
		}
		invariant(every_open, "dui: the roving group that takes every focusable is not open")
	}

	// Its members joined after it first began.
	start := ui.group_starts[group]
	when DUI_ASSERTS {
		for entry in ui.focus_order[:start] {
			invariant(entry.group != group, "dui: a roving group has a member from before it began")
		}
	}
	members := make([dynamic]Focus_Entry, 0, 16, ui.temp)
	focus_idx := -1
	for entry in ui.focus_order[start:] {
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

	invariant(target >= 0 && target < len(members), "dui: roving focus target is outside the group")
	set_focus(ui, members[target].id, true)
	return members[target].id
}

typeahead_match :: proc(ui: ^UI, members: []Focus_Entry, current: int, typed: string) -> int {
	labels := make([]string, len(members), ui.temp)
	for member, member_idx in members {
		labels[member_idx] = node_a11y_label(ui, &ui.nodes[member.node])
	}
	return typeahead_index(ui, members[0].group, labels, current, typed)
}

// Each list, menu or tree types its own search: a pause, or typing into another, starts afresh.
// An empty label never matches, for a disabled row.
@(private)
typeahead_index :: proc(ui: ^UI, owner: Id, labels: []string, current: int, typed: string) -> int {
	invariant(len(labels) > 0, "dui: typeahead ran over no labels")
	if ui.time - ui.typeahead_time > TYPEAHEAD_RESET || ui.typeahead_owner != owner {
		clear(&ui.typeahead)
	}
	// A space starts no search: it is Space selecting or opening the row.
	if len(ui.typeahead) == 0 && strings.trim_space(typed) == "" {
		return -1
	}
	ui.typeahead_owner = owner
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

	// One letter, or the same one again, goes on past the current row; more refine from it.
	start := current
	if same_rune do start = current + 1

	invariant(len(query) > 0, "dui: typeahead query is empty")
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
