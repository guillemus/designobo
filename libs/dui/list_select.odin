package dui

import "core:slice"
import "core:strings"

LIST_STATE_TAG :: 0x1157
OPTION_KEY_TAG :: 0x6b6579
LIST_DRAG_THRESHOLD :: 4

// Selection of a multi-select listbox, by option key (the option's `key`, else its index).
// The list sets the flags for one frame when they happen.
Selection :: struct {
	keys:        [dynamic]u64,
	anchor:      Maybe(u64),
	changed:     bool,
	open:        bool,
	delete:      bool,
	renamed:     bool,
	rename_key:  u64,
	rename_text: string,
}

selection_has :: proc(selection: ^Selection, key: u64) -> bool {
	for selected in selection.keys {
		if selected == key do return true
	}
	return false
}

selection_add :: proc(selection: ^Selection, key: u64) {
	if !selection_has(selection, key) {
		append(&selection.keys, key)
	}
}

selection_remove :: proc(selection: ^Selection, key: u64) {
	for selected, key_idx in selection.keys {
		if selected == key {
			ordered_remove(&selection.keys, key_idx)
			return
		}
	}
}

selection_set :: proc(selection: ^Selection, keys: ..u64) {
	clear(&selection.keys)
	for key in keys {
		selection_add(selection, key)
	}
}

selection_clear :: proc(selection: ^Selection) {
	clear(&selection.keys)
}

@(private)
List_Press_Mode :: enum u8 {
	None,
	Click,
	Collapse,
	Marquee,
	Drag,
}

@(private)
List_Press :: struct {
	mode:     List_Press_Mode,
	key:      u64,
	from:     u64,
	add:      bool,
	remove:   bool,
	moved:    bool,
	focused:  bool,
	selected: bool,
}

@(private)
List_State :: struct {
	count:           int,
	drags:           bool,
	cursor:          Id,
	cursor_key:      u64,
	cursor_culled:   bool,
	had_focus:       bool,
	press:           List_Press,
	base:            [dynamic]u64,
	sel_index:       int,
	sel_key:         u64,
	sel_known:       bool,
	delete_pending:  bool,
	delete_at:       int,
	delete_count:    int,
	delete_frame:    u64,
	rename:          bool,
	rename_key:      u64,
	rename_field:    Id,
	rename_focused:  bool,
	rename_buf:      strings.Builder,
	rename_wait:     bool,
	rename_wait_at:  f64,
	rename_wait_key: u64,
	reveal_key:      Maybe(u64),
}

@(private)
list_state_destroy :: proc(ui: ^UI, data: rawptr) {
	state := (^List_State)(data)
	delete(state.base)
	strings.builder_destroy(&state.rename_buf)
}

@(private)
list_index_of :: proc(list: ^List_Ctx, key: u64) -> int {
	for item_key, idx in list.keys {
		if item_key == key do return idx
	}
	return -1
}

@(private)
list_cursor :: proc(ui: ^UI, list: ^List_Ctx) -> int {
	for id, idx in list.ids {
		if id == ui.focus do return idx
	}
	return -1
}

@(private)
list_anchor :: proc(list: ^List_Ctx, fallback: int) -> int {
	if anchor, ok := list.multi.anchor.?; ok {
		if idx := list_index_of(list, anchor); idx >= 0 {
			return idx
		}
	}
	if fallback >= 0 do return fallback

	if list.state.cursor_key != 0 || list.state.cursor != 0 {
		if idx := list_index_of(list, list.state.cursor_key); idx >= 0 {
			return idx
		}
	}
	return 0
}

@(private)
list_add_range :: proc(list: ^List_Ctx, from_idx, to_idx: int) {
	invariant(len(list.ids) == len(list.keys), "dui: list ids and keys lengths differ")
	invariant(len(list.disabled) == len(list.keys), "dui: list disabled and keys lengths differ")
	low_idx := min(from_idx, to_idx)
	high_idx := max(from_idx, to_idx)
	for idx in max(low_idx, 0) ..= min(high_idx, len(list.keys) - 1) {
		if !list.disabled[idx] {
			selection_add(list.multi, list.keys[idx])
		}
	}
}

@(private)
list_remove_range :: proc(list: ^List_Ctx, from_idx, to_idx: int) {
	invariant(len(list.ids) == len(list.keys), "dui: list ids and keys lengths differ")
	invariant(len(list.disabled) == len(list.keys), "dui: list disabled and keys lengths differ")
	low_idx := min(from_idx, to_idx)
	high_idx := max(from_idx, to_idx)
	for idx in max(low_idx, 0) ..= min(high_idx, len(list.keys) - 1) {
		selection_remove(list.multi, list.keys[idx])
	}
}

@(private)
list_toggle :: proc(list: ^List_Ctx, idx: int) {
	key := list.keys[idx]
	if selection_has(list.multi, key) {
		selection_remove(list.multi, key)
	} else if !list.disabled[idx] {
		selection_add(list.multi, key)
	}
	list.multi.anchor = key
}

@(private)
list_select_only :: proc(list: ^List_Ctx, idx: int) {
	selection_clear(list.multi)
	if !list.disabled[idx] {
		selection_add(list.multi, list.keys[idx])
	}
	list.multi.anchor = list.keys[idx]
}

@(private)
list_focus_row :: proc(ui: ^UI, list: ^List_Ctx, idx: int, keyboard: bool) {
	set_focus(ui, list.ids[idx], keyboard)
	ui.reveal = list.ids[idx]
	ui.dirty = true
}

// Arrow, Home/End and typeahead moves for lists with unbuilt rows, which roving focus can't reach.
@(private)
list_nav :: proc(ui: ^UI, list: ^List_Ctx, cursor: int) -> Id {
	enabled := proc(list: ^List_Ctx, from, step: int) -> int {
		idx := from
		for idx >= 0 && idx < len(list.ids) {
			if !list.disabled[idx] do return idx

			idx += step
		}
		return -1
	}

	// Disabled rows get no label, so the search goes past them as roving focus does.
	enabled_labels := make([]string, len(list.labels), ui.temp)
	for label, idx in list.labels {
		if !list.disabled[idx] do enabled_labels[idx] = label
	}

	target := cursor
	for &event in ui.events {
		if event.handled do continue

		next := -1
		if event.kind == .Key && event.mods == {} {
			#partial switch event.key {
			case .Down:
				next = enabled(list, target + 1, 1)
			case .Up:
				next = enabled(list, target - 1, -1)
			case .Home:
				next = enabled(list, 0, 1)
			case .End:
				next = enabled(list, len(list.ids) - 1, -1)
			case:
				continue
			}
		} else if event.kind == .Text {
			next = typeahead_index(ui, list.id, enabled_labels, target, event.text)
		} else {
			continue
		}
		event.handled = true
		if next >= 0 do target = next
	}

	if target == cursor do return 0

	invariant(target >= 0 && target < len(list.ids), "dui: list nav target is outside the list")
	list_focus_row(ui, list, target, true)
	list.state.reveal_key = list.keys[target]
	if is_culled(ui, list.ids[target]) {
		// the row joins the focus order next frame; hold focus on the list until then
		set_focus(ui, list.id, true)
		list.state.cursor = list.ids[target]
		list.state.cursor_key = list.keys[target]
		list.state.cursor_culled = true
	}
	return list.ids[target]
}

@(private)
list_page_target :: proc(ui: ^UI, list: ^List_Ctx, from, step: int) -> int {
	view, has_view := prev_get(ui, list.id)
	start, has_start := prev_get(ui, list.ids[from])
	if !has_view || !has_start {
		return clamp(from + step * 10, 0, len(list.ids) - 1)
	}

	page := view.rect.h - 8
	target := from
	if step > 0 {
		for idx in from + 1 ..< len(list.ids) {
			row, ok := prev_get(ui, list.ids[idx])
			if !ok || row.rect.y - start.rect.y > page + 0.5 {
				break
			}

			target = idx
		}
		if target == from {
			target = min(from + 1, len(list.ids) - 1)
		}
	} else {
		for idx := from - 1; idx >= 0; idx -= 1 {
			row, ok := prev_get(ui, list.ids[idx])
			if !ok || start.rect.y - row.rect.y > page + 0.5 {
				break
			}

			target = idx
		}
		if target == from {
			target = max(from - 1, 0)
		}
	}
	return target
}

@(private)
list_row_at :: proc(ui: ^UI, list: ^List_Ctx) -> int {
	view, has_view := prev_get(ui, list.id)
	if !has_view || len(list.ids) == 0 {
		return -1
	}

	// Where the list and its rows were laid out, which a scroll moves: build again then.
	append(&ui.rect_reads, Rect_Read{list.id, view.rect})
	y := clamp(pointer_pos(ui).y, view.rect.y + 1, view.rect.y + view.rect.h - 1)
	best := -1
	for id, idx in list.ids {
		row, ok := prev_get(ui, id)
		if !ok {
			// A row new to the list: build again once it is laid out.
			append(&ui.rect_reads, Rect_Read{id, {}})
			continue
		}

		if row.rect.y <= y {
			best = idx
		}
		if y < row.rect.y + row.rect.h {
			append(&ui.rect_reads, Rect_Read{id, row.rect})
			break
		}
	}
	if best < 0 do best = 0
	return best
}

@(private)
list_on_scrollbar :: proc(ui: ^UI, list_id: Id) -> bool {
	return(
		pointer_over(ui, sub_id(list_id, SCROLLBAR_TAG)) ||
		pointer_over(ui, sub_id(list_id, SCROLLBAR_TAG + 0x100)) \
	)
}

@(private)
list_keys :: proc(ui: ^UI, list: ^List_Ctx, cursor_at: int) {
	cursor := cursor_at
	multi := list.multi
	state := list.state
	is_mac := ui.host.platform == .Mac
	last := len(list.ids) - 1
	if last < 0 do return

	for &event in ui.events {
		if event.kind != .Key || event.handled do continue

		mods := event.mods
		target := -1
		mode := 0
		toggle := false

		#partial switch event.key {
		case .Up, .Down:
			step := -1
			if event.key == .Down do step = 1
			switch {
			case is_mac && mods == {.Cmd}:
				target = 0
				if step > 0 do target = last
				mode = 0
				if multi != nil do mode = 2
			case multi != nil && (mods == {.Shift} || (!is_mac && mods == {.Ctrl, .Shift})):
				target = clamp(cursor + step, 0, last)
				mode = 1
			case multi != nil && !is_mac && mods == {.Ctrl}:
				target = clamp(cursor + step, 0, last)
				mode = 2
			}
		case .Home, .End:
			if multi != nil && mods == {.Shift} {
				target = 0
				if event.key == .End do target = last
				mode = 1
			}
		case .Page_Up, .Page_Down:
			step := -1
			if event.key == .Page_Down do step = 1
			if multi != nil && mods == {.Shift} {
				target = list_page_target(ui, list, cursor, step)
				mode = 1
			} else if !is_mac && mods == {} {
				target = list_page_target(ui, list, cursor, step)
			}
		case .Space:
			if multi != nil && !is_mac && mods == {.Ctrl} {
				toggle = true
			}
		case .A:
			if multi != nil && mods == {primary_mod(ui)} {
				for key, idx in list.keys {
					if !list.disabled[idx] {
						selection_add(multi, key)
					}
				}
				event.handled = true
			}
		case .Escape:
			if multi != nil && mods == {} && len(ui.open_layers) == 0 && len(multi.keys) > 0 {
				selection_clear(multi)
				event.handled = true
			}
		case .Delete, .Backspace:
			if multi != nil && list.deletable && (mods == {} || mods == {primary_mod(ui)}) {
				event.handled = true
				if len(multi.keys) > 0 {
					multi.delete = true
					first := last + 1
					for key, idx in list.keys {
						if selection_has(multi, key) {
							first = min(first, idx)
						}
					}
					state.delete_pending = true
					state.delete_at = first
					state.delete_count = len(list.keys)
					state.delete_frame = ui.frame
				}
			}
		}

		if toggle {
			event.handled = true
			list_toggle(list, cursor)
			continue
		}
		if target < 0 do continue

		invariant(target < len(list.keys), "dui: list key target is outside the list")
		event.handled = true
		switch mode {
		case 0:
			if multi != nil {
				list_select_only(list, target)
			} else if !list.disabled[target] && list.selected^ != target && !list.none {
				list.selected^ = target
				list.changed = true
			}
		case 1:
			anchor := list_anchor(list, cursor)
			invariant(anchor >= 0 && anchor < len(list.keys), "dui: list anchor is outside the list")
			multi.anchor = list.keys[anchor]
			selection_clear(multi)
			list_add_range(list, anchor, target)
		}
		list_focus_row(ui, list, target, true)
		cursor = target
	}
}

@(private)
list_pointer :: proc(ui: ^UI, list: ^List_Ctx, cursor_before: int) {
	multi := list.multi
	state := list.state
	press := &state.press
	mods := ui.mods
	toggle_mod := primary_mod(ui)

	if list.pressed >= 0 {
		idx := list.pressed
		invariant(idx < len(list.keys), "dui: pressed list row is outside the list")
		key := list.keys[idx]
		press^ = {
			mode     = .Marquee,
			key      = key,
			from     = key,
			focused  = state.had_focus,
			selected = selection_has(multi, key),
		}
		clear(&state.base)
		switch {
		case .Shift in mods:
			anchor := list_anchor(list, cursor_before)
			invariant(anchor >= 0 && anchor < len(list.keys), "dui: list anchor is outside the list")
			multi.anchor = list.keys[anchor]
			press.from = list.keys[anchor]
			if toggle_mod in mods {
				press.add = true
				for selected in multi.keys {
					append(&state.base, selected)
				}
			} else {
				selection_clear(multi)
			}
			list_add_range(list, anchor, idx)
		case toggle_mod in mods:
			if selection_has(multi, key) {
				selection_remove(multi, key)
				press.remove = true
			} else {
				selection_add(multi, key)
			}
			multi.anchor = key
			press.add = true
			for selected in multi.keys {
				append(&state.base, selected)
			}
		case:
			if selection_has(multi, key) && (len(multi.keys) > 1 || state.drags) {
				press.mode = .Collapse
			} else {
				list_select_only(list, idx)
			}
		}
	}

	if press.mode != .None && ui.pointer.down[.Left] && press.moved && press.mode == .Marquee {
		row := list_row_at(ui, list)
		from := list_index_of(list, press.from)
		if row >= 0 && from >= 0 {
			before := slice.clone(multi.keys[:], ui.temp)
			if press.add {
				selection_set(multi, ..state.base[:])
			} else {
				selection_clear(multi)
			}
			if press.remove {
				list_remove_range(list, from, row)
			} else {
				list_add_range(list, from, row)
			}
			// The rows are built already: build again to show what the drag covers now.
			if !slice.equal(before, multi.keys[:]) do ui.dirty = true
		}
		ui.auto_scroll_hold = list.id
	}

	if press.mode != .None && !ui.pointer.down[.Left] {
		if press.mode == .Collapse && !press.moved {
			if idx := list_index_of(list, press.key); idx >= 0 {
				list_select_only(list, idx)
			}
		}
		press^ = {}
	}

	background := !list_on_scrollbar(ui, list.id) && is_hovered(ui, list.id) && list.hovered < 0
	if ui.pointer.pressed[.Left] && background && mods & {.Shift, .Cmd, .Ctrl} == {} {
		selection_clear(multi)
	}
	if ui.pointer.pressed[.Right] {
		if list.right >= 0 {
			invariant(list.right < len(list.keys), "dui: right-clicked list row is outside the list")
			if !selection_has(multi, list.keys[list.right]) {
				list_select_only(list, list.right)
			}
		} else if background {
			selection_clear(multi)
		}
	}
}

@(private)
list_track_single :: proc(ui: ^UI, list: ^List_Ctx) {
	state := list.state
	keyed := false
	for key, idx in list.keys {
		if key != u64(idx) {
			keyed = true
			break
		}
	}

	selected := list.selected
	if keyed && state.sel_known && selected^ == state.sel_index {
		now := list_index_of(list, state.sel_key)
		if now != selected^ {
			selected^ = now
			ui.dirty = true
		}
	}

	state.sel_known = selected^ >= 0 && selected^ < len(list.keys)
	state.sel_index = selected^
	if state.sel_known {
		state.sel_key = list.keys[selected^]
	}
}

@(private)
list_after_delete :: proc(ui: ^UI, list: ^List_Ctx) {
	state := list.state
	if !state.delete_pending do return

	if len(list.keys) < state.delete_count {
		state.delete_pending = false
		if len(list.keys) == 0 do return

		idx := min(state.delete_at, len(list.keys) - 1)
		list_select_only(list, idx)
		list_focus_row(ui, list, idx, ui.focus_visible)
	} else if ui.frame > state.delete_frame + 3 {
		state.delete_pending = false
	}
}

@(private)
list_prune :: proc(list: ^List_Ctx) {
	multi := list.multi
	for key_idx := len(multi.keys) - 1; key_idx >= 0; key_idx -= 1 {
		if list_index_of(list, multi.keys[key_idx]) < 0 {
			ordered_remove(&multi.keys, key_idx)
		}
	}
	when DUI_ASSERTS {
		for key in multi.keys {
			invariant(list_index_of(list, key) >= 0, "dui: selected key is not in the list")
		}
	}
}

@(private)
same_keys :: proc(first_keys, second_keys: []u64) -> bool {
	if len(first_keys) != len(second_keys) do return false

	for key in first_keys {
		found := false
		for other in second_keys {
			if other == key {
				found = true
				break
			}
		}
		if !found do return false
	}
	return true
}

@(private)
list_rename_begin :: proc(ui: ^UI, list: ^List_Ctx, idx: int) {
	state := list.state
	state.rename = true
	state.rename_key = list.keys[idx]
	state.rename_field = 0
	state.rename_focused = false
	state.rename_wait = false
	strings.builder_reset(&state.rename_buf)
	strings.write_string(&state.rename_buf, list.labels[idx])
	ui.dirty = true
}

@(private)
list_rename_end :: proc(ui: ^UI, list: ^List_Ctx, commit, refocus: bool) {
	state := list.state
	if !state.rename do return

	state.rename = false
	text := strings.trim_space(strings.to_string(state.rename_buf))
	idx := list_index_of(list, state.rename_key)
	if commit && idx >= 0 && text != list.labels[idx] {
		list.multi.renamed = true
		list.multi.rename_key = state.rename_key
		list.multi.rename_text = tclone(ui, text)
		state.reveal_key = state.rename_key
	}
	if refocus && idx >= 0 {
		list_focus_row(ui, list, idx, ui.focus_visible)
	}
	ui.dirty = true
}

@(private)
list_rename_keys :: proc(ui: ^UI, list: ^List_Ctx, cursor: int) {
	state := list.state
	multi := list.multi
	if !list.renamable || cursor < 0 || state.rename {
		return
	}

	if len(multi.keys) != 1 || multi.keys[0] != list.keys[cursor] {
		return
	}

	key := Key.F2
	if ui.host.platform == .Mac do key = Key.Enter
	if key_pressed(ui, key) do list_rename_begin(ui, list, cursor)
}
