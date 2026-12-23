package dui

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:strings"

LIST_LAYER_TAG :: 0x1a
LIST_SCROLL_TAG :: 0x5c

List_Ctx :: struct {
	id:        Id,
	selected:  ^int,
	multi:     ^Selection,
	state:     ^List_State,
	count:     int,
	ids:       [dynamic]Id,
	keys:      [dynamic]u64,
	labels:    [dynamic]string,
	disabled:  [dynamic]bool,
	before:    []u64,
	changed:   bool,
	commit:    int,
	follow:    bool,
	none:      bool,
	deletable: bool,
	renamable: bool,
	finder:    bool,
	node:      i32,
	style:     ^Option_Style,
	box_style: ^Listbox_Style,
	hovered:   int,
	pressed:   int,
	right:     int,
	toggle:    int,
	opened:    bool,
	block:     Id,
	drag_row:  Id,
	drags:     bool,
	culled:    bool,
	stop_cull: bool,
	virtual:   bool,
	rows:      [dynamic]i32,
}

Listbox :: struct {
	width:     Size,
	height:    Size,
	label:     string,
	key:       u64,
	style:     ^Listbox_Style,
	// rows report clicks but never become selected
	none:      bool,
	// multi-select: Delete or Cmd+Backspace sets Selection.delete
	deletable: bool,
	// multi-select: Enter (F2 off macOS) or a slow second click renames the selected row
	renamable: bool,
	// multi-select: Cmd+Down opens the selection, as in Finder
	finder:    bool,
	// skip building rows far outside the viewport; they leave the accessibility tree too
	virtual:   bool,
}

@(private)
list_open :: proc(
	ui: ^UI,
	selected: ^int,
	multi: ^Selection,
	options: Listbox,
	loc: runtime.Source_Code_Location,
) {
	style := options.style
	if style == nil {
		style = &ui.styles.listbox
	}

	id := make_id(ui, loc, options.key)
	state, _ := get_state(ui, sub_id(id, LIST_STATE_TAG), List_State, list_state_destroy)

	if ui.focus == id && state.cursor != 0 {
		previous, ok := prev_get(ui, state.cursor)
		if state.cursor_culled || ok && .Focusable in previous.flags {
			set_focus(ui, state.cursor, ui.focus_visible)
		}
	}
	state.cursor_culled = false

	list_box := surface_layer_box(style.surface, options.width, .Listbox, options.label)
	list_box.height = options.height
	list_box.focusable = true
	if list_box.width == {} {
		list_box.width = grow()
	}

	list_idx := scroll_begin(ui, id, list_box, false)
	if multi != nil {
		node_a11y_mut(ui, &ui.nodes[list_idx]).states += {.Multiselectable}
	}

	if state.count > 0 {
		for k := len(ui.focus_order) - 1; k >= 0; k -= 1 {
			if ui.focus_order[k].id == id {
				ui.focus_order[k].tab = false
				break
			}
		}
	}

	rows_cap := 0
	if options.virtual {
		rows_cap = 64
	}

	list := List_Ctx {
		id        = id,
		selected  = selected,
		multi     = multi,
		state     = state,
		ids       = make([dynamic]Id, 0, 16, ui.temp),
		keys      = make([dynamic]u64, 0, 16, ui.temp),
		labels    = make([dynamic]string, 0, 16, ui.temp),
		disabled  = make([dynamic]bool, 0, 16, ui.temp),
		commit    = -1,
		follow    = true,
		none      = options.none,
		deletable = options.deletable,
		renamable = options.renamable,
		finder    = options.finder,
		virtual   = options.virtual,
		rows      = make([dynamic]i32, 0, rows_cap, ui.temp),
		node      = list_idx,
		style     = &style.option,
		box_style = style,
		hovered   = -1,
		pressed   = -1,
		right     = -1,
		toggle    = -1,
	}

	if multi != nil {
		multi.changed = false
		multi.open = false
		multi.delete = false
		multi.renamed = false
		list.before = make([]u64, len(multi.keys), ui.temp)
		copy(list.before, multi.keys[:])
	}

	append(&ui.lists, list)
	roving_begin(ui, id)
}

@(private)
list_close :: proc(ui: ^UI) {
	list := &ui.lists[len(ui.lists) - 1]
	state := list.state
	multi := list.multi
	cursor := list_cursor(ui, list)

	if multi == nil {
		list_track_single(ui, list)
	} else {
		list_prune(list)
		list_after_delete(ui, list)
	}

	if cursor >= 0 {
		if multi != nil {
			list_rename_keys(ui, list, cursor)
			if list.finder && len(multi.keys) > 0 && key_pressed(ui, .Down, {primary_mod(ui)}) {
				list.opened = true
			}
		}
		list_keys(ui, list, cursor)
	}

	if list.stop_cull {
		for &entry in ui.focus_order {
			if entry.id == list.id {
				entry.tab = true
			} else if entry.group == list.id {
				entry.tab = false
			}
		}
	}

	nav: Id
	if cursor >= 0 && list.culled {
		nav = list_nav(ui, list, cursor)
	}

	moved := roving_end(ui, list.id, {vertical = true, typeahead = true, home_end = true})
	if nav != 0 do moved = nav

	if moved != 0 && list.follow {
		for option_id, option_idx in list.ids {
			if option_id != moved do continue

			if multi != nil {
				list_select_only(list, option_idx)
			} else if list.selected^ != option_idx && !list.none && !list.disabled[option_idx] {
				list.selected^ = option_idx
				list.changed = true
			}
			ui.dirty = true
		}
	}

	if multi != nil {
		if list.toggle >= 0 {
			list_toggle(list, list.toggle)
		}
		list_pointer(ui, list, list_index_of(list, state.cursor_key))
		list.drags = list.drags || state.drags
		if list.opened && len(multi.keys) > 0 {
			multi.open = true
		}
		if !same_keys(list.before, multi.keys[:]) {
			multi.changed = true
			ui.dirty = true
		}
	} else if ui.pointer.pressed[.Right] &&
	   list.right >= 0 &&
	   !list.none &&
	   !list.disabled[list.right] {
		if list.selected^ != list.right {
			list.selected^ = list.right
			list.changed = true
			ui.dirty = true
		}
	}

	if state.rename_wait {
		pressed_again := ui.pointer.pressed[.Left] && ui.pointer.clicks >= 2
		if pressed_again || list_cursor(ui, list) < 0 || multi == nil || len(multi.keys) != 1 {
			state.rename_wait = false
		} else if ui.time >= state.rename_wait_at {
			state.rename_wait = false
			rename_idx := list_index_of(list, state.rename_wait_key)
			if rename_idx >= 0 && multi.keys[0] == state.rename_wait_key {
				list_rename_begin(ui, list, rename_idx)
			}
		} else {
			wake(ui, state.rename_wait_at)
		}
	}

	if state.rename {
		// A disabled one shows no field, which would be waited for forever.
		renamed_idx := list_index_of(list, state.rename_key)
		if renamed_idx < 0 || list.disabled[renamed_idx] do state.rename = false
	}

	focus_now := list_cursor(ui, list)
	if focus_now >= 0 {
		state.cursor = list.ids[focus_now]
		state.cursor_key = list.keys[focus_now]
	}
	state.had_focus =
		focus_now >= 0 || ui.focus == list.id || (state.rename && ui.focus == state.rename_field)
	state.count = len(list.ids)
	state.drags = list.drags

	for row_idx in list.rows {
		node_a11y_mut(ui, &ui.nodes[row_idx]).place.set_size = i32(len(list.ids))
	}

	pop(&ui.lists)
	scroll_finish(ui)
}

@(private)
listbox_end :: proc(ui: ^UI, selected: ^int, options: Listbox, loc: runtime.Source_Code_Location) {
	list_close(ui)
}

@(require_results, deferred_in = listbox_end)
listbox :: proc(ui: ^UI, selected: ^int, options: Listbox = {}, loc := #caller_location) -> bool {
	list_open(ui, selected, nil, options, loc)
	return true
}

@(private)
listbox_multi_end :: proc(
	ui: ^UI,
	selection: ^Selection,
	options: Listbox,
	loc: runtime.Source_Code_Location,
) {
	list_close(ui)
}

// A listbox where rows are chosen by key into `selection`: Cmd+click toggles, Shift+click and
// Shift+arrows select ranges, a drag over rows selects them, Cmd+A selects all, Escape clears.
@(require_results, deferred_in = listbox_multi_end)
listbox_multi :: proc(
	ui: ^UI,
	selection: ^Selection,
	options: Listbox = {},
	loc := #caller_location,
) -> bool {
	list_open(ui, nil, selection, options, loc)
	return true
}

Option :: struct {
	disabled: bool,
	key:      u64,
	icon:     Icon,
	hint:     string,
	// Marks the option as the current page, step or location, as in a sidebar.
	current:  Current,
}

@(private)
option_enter :: proc(
	ui: ^UI,
	label: string,
	options: Option,
) -> (
	result: Result,
	renaming, built: bool,
) {
	list := &ui.lists[len(ui.lists) - 1]
	style := list.style
	state := list.state
	multi := list.multi

	option_idx := list.count
	list.count += 1
	item_key := u64(option_idx)
	if options.key != 0 {
		item_key = options.key
	}

	id := sub_id(list.id, u64(option_idx) * 7919 + 1)
	if options.key != 0 && state != nil {
		id = sub_id(sub_id(list.id, OPTION_KEY_TAG), options.key)
	} else if options.key != 0 {
		id = sub_id(list.id, u64(option_idx) * 7919 + options.key + 1)
	}

	invariant(len(list.ids) == option_idx, "dui: list ids is out of step with the option count")
	invariant(len(list.keys) == option_idx, "dui: list keys is out of step with the option count")
	invariant(len(list.labels) == option_idx, "dui: list labels is out of step with the option count")
	invariant(len(list.disabled) == option_idx, "dui: list disabled is out of step with the option count")
	append(&list.ids, id)
	append(&list.keys, item_key)
	append(&list.labels, tclone(ui, label))
	append(&list.disabled, options.disabled)

	is_mac := ui.host.platform == .Mac
	was_selected := list.selected != nil && list.selected^ == option_idx
	if multi != nil {
		was_selected = selection_has(multi, item_key)
	}

	if state != nil && ui.focus == id && !options.disabled {
		if key_pressed(ui, .Space) {
			if !is_mac && multi != nil {
				list.toggle = option_idx
			} else if multi == nil && !list.none && list.selected^ != option_idx {
				list.selected^ = option_idx
				list.changed = true
				ui.dirty = true
			}
		}
		lone := multi != nil && len(multi.keys) == 1 && was_selected
		if is_mac && list.renamable && lone && key_pressed(ui, .Enter) {
			list_rename_begin(ui, list, option_idx)
		}
	}

	result = interact(ui, id)
	if result.hovered do list.hovered = option_idx

	if ui.pointer.pressed[.Right] && ui.right_click == id && !options.disabled {
		list.right = option_idx
	}

	plain := ui.mods & {.Shift, .Cmd, .Ctrl} == {}
	if state == nil {
		if result.clicked && !options.disabled {
			if list.selected^ != option_idx {
				list.selected^ = option_idx
				list.changed = true
				result.changed = true
			}
			list.commit = option_idx
			ui.dirty = true
		}
	} else if result.by_key {
		result.clicked = result.clicked && was_selected && !options.disabled
		if result.clicked && multi != nil {
			list.opened = true
		}
	} else if multi != nil {
		if ui.active == id && ui.pointer.pressed[.Left] && !options.disabled {
			list.pressed = option_idx
			if ui.pointer.clicks >= 2 && was_selected {
				list.opened = true
			}
		}

		press := &state.press
		if press.mode != .None && press.key == item_key && ui.pointer.down[.Left] && !press.moved {
			if vlen(pointer_pos(ui) - ui.pointer.press_pos) > LIST_DRAG_THRESHOLD {
				press.moved = true
				view, has_view := prev_get(ui, list.id)
				inside := has_view && rect_contains(view.rect, pointer_pos(ui))
				if press.mode == .Collapse {
					press.mode = .Marquee
					if state.drags {
						press.mode = .Drag
					}
				} else if press.mode == .Marquee && state.drags && !inside {
					press.mode = .Drag
					if !press.selected {
						list_select_only(list, option_idx)
					}
				}
				ui.dirty = true
			}
		}

		if press.key == item_key && press.mode == .Marquee {
			list.block = id
		}

		if result.clicked && !options.disabled && plain && was_selected && list.renamable {
			if press.focused &&
			   press.selected &&
			   len(multi.keys) == 1 &&
			   ui.pointer.clicks == 1 &&
			   !press.moved {
				state.rename_wait = true
				state.rename_wait_at = ui.time + DOUBLE_CLICK_TIME
				state.rename_wait_key = item_key
			}
		}
		result.clicked = result.clicked && plain && !options.disabled
	} else {
		if result.clicked && !options.disabled && !list.none {
			if list.selected^ != option_idx {
				list.selected^ = option_idx
				list.changed = true
				result.changed = true
			}
			ui.dirty = true
		}
		result.clicked = result.clicked && plain && !options.disabled
	}

	selected := was_selected
	if multi == nil && list.selected != nil {
		selected = !list.none && list.selected^ == option_idx
	}

	highlighted := result.focused && (ui.focus_visible || result.hovered || !list.follow)

	fill: Color
	if selected {
		fill = style.selected
	} else if highlighted {
		fill = style.highlight
	}

	hover := Look {
		fill = style.hover,
	}
	if selected {
		hover = {}
	}

	stop := selected
	if multi != nil && state.cursor != 0 {
		stop = state.cursor == id
	}

	revealing := false
	if state != nil {
		reveal, ok := state.reveal_key.?
		revealing = ok && reveal == item_key
	}

	if list.virtual && state != nil && !revealing && try_cull(ui, id, {width = grow()}) {
		list.culled = true
		list.stop_cull = list.stop_cull || stop
		state.cursor_culled = state.cursor_culled || state.cursor == id
		result.selected = selected
		return result, false, false
	}

	row_idx := enter_node(
		ui,
		id,
		{
			dir = .Row,
			align = .Center,
			gap = style.gap,
			width = grow(),
			padding = style.padding,
			radius = style.radius,
			clickable = true,
			focusable = true,
			disabled = options.disabled,
			role = .Option,
			label = label,
			fill = fill,
			hover = hover,
			cursor = .Pointer,
			focus = {border = {1, 1, 1, 0}},
		},
		{.Roving_Item},
	)

	if selected {
		node_a11y_mut(ui, &ui.nodes[row_idx]).states += {.Selected}
	}
	if list.virtual {
		node_a11y_mut(ui, &ui.nodes[row_idx]).place.pos = i32(option_idx + 1)
		append(&list.rows, row_idx)
	}
	if stop do mark_stop(ui, id)

	if options.current != .None {
		node_a11y_mut(ui, &ui.nodes[row_idx]).current = options.current
	}

	if state != nil {
		reveal, ok := state.reveal_key.?
		if ok && reveal == item_key {
			ui.reveal = id
			state.reveal_key = nil
		}
	}

	if options.icon != .None {
		icon_child(ui, id, 1, options.icon, style.icon_size)
	}

	result.selected = selected
	return result, state != nil && state.rename && state.rename_key == item_key, true
}

@(private)
option_leave :: proc(ui: ^UI, result: Result) {
	list := &ui.lists[len(ui.lists) - 1]
	if result.selected && !list.follow {
		icon_child(ui, result.id, 4, .Check, list.style.check_size)
	}

	leave(ui)

	if result.focused && ui.focus_by_key {
		ui.reveal = result.id
	}
}

@(private)
option_rename :: proc(ui: ^UI, list: ^List_Ctx, label: string) {
	state := list.state
	tab :=
		state.rename_field != 0 &&
		ui.focus == state.rename_field &&
		(key_pressed(ui, .Tab) || key_pressed(ui, .Tab, {.Shift}))

	field_result := field(
		ui,
		&state.rename_buf,
		{label = label, width = grow(), revert_on_escape = true, key = state.rename_key},
	)
	state.rename_field = field_result.id

	if !state.rename_focused {
		if field_result.focused {
			state.rename_focused = true
		} else {
			set_focus(ui, field_result.id, true)
		}
		return
	}

	text := strings.trim_space(strings.to_string(state.rename_buf))
	edit := peek_state(ui, sub_id(field_result.id, EDIT_STATE_TAG), Edit_State)
	menu_open := edit != nil && edit.menu_open

	switch {
	case field_result.cancelled:
		list_rename_end(ui, list, false, true)
	case field_result.submitted || tab:
		if text != "" {
			list_rename_end(ui, list, true, true)
		}
	case !field_result.focused && !menu_open:
		list_rename_end(ui, list, text != "", false)
	}
}

option :: proc(ui: ^UI, label: string, options: Option = {}, loc := #caller_location) -> Result {
	result, renaming, built := option_enter(ui, label, options)
	if !built do return result

	list := &ui.lists[len(ui.lists) - 1]
	style := list.style

	if renaming {
		option_rename(ui, list, label)
	} else {
		label_idx := add_node(ui, sub_id(result.id, 2), .Text, {width = grow()})
		set_text(ui, label_idx, label)
		ui.nodes[label_idx].bits -= {.Wrap}
	}

	if len(options.hint) > 0 {
		hint_idx := add_node(ui, sub_id(result.id, 3), .Text, {text = style.hint})
		set_text(ui, hint_idx, options.hint)
		ui.nodes[hint_idx].bits -= {.Wrap}
	}

	option_leave(ui, result)
	return result
}

@(private)
option_row_end :: proc(
	ui: ^UI,
	label: string,
	options: Option,
	loc: runtime.Source_Code_Location,
	result: Result,
	ok: bool,
) {
	if ok do option_leave(ui, result)
}

// An option whose content the caller builds; `label` names the row for type-select and assistive tech.
@(deferred_in_out = option_row_end)
option_row :: proc(
	ui: ^UI,
	label: string,
	options: Option = {},
	loc := #caller_location,
) -> (
	Result,
	bool,
) {
	result, _, built := option_enter(ui, label, options)
	return result, built
}

// A section header inside a listbox that stays pinned at the top while its rows scroll under it.
list_section :: proc(ui: ^UI, label: string, loc := #caller_location) {
	style := &ui.styles.listbox
	row: u64
	if len(ui.lists) > 0 {
		list := &ui.lists[len(ui.lists) - 1]
		if list.box_style != nil {
			style = list.box_style
		}
		row = u64(list.count)
	}

	id := make_id(ui, loc, row + 1)
	padding := style.option.padding
	enter_node(
		ui,
		id,
		{width = grow(), padding = padding, fill = style.section_fill, position = .Sticky},
	)
	text(ui, label, style_options(style.section))
	leave(ui)
}

Select :: struct {
	placeholder:    string,
	width:          Size,
	disabled:       bool,
	read_only:      bool,
	disabled_items: []int,
	label:          string,
	key:            u64,
	style:          ^Select_Style,
}

Select_State :: struct {
	open:       bool,
	by_pointer: bool,
	press_time: f64,
	from_end:   bool,
}

SELECT_HOLD :: 0.3
SELECT_PAGE :: 8

@(private)
item_disabled :: proc(disabled_items: []int, item_idx: int) -> bool {
	for disabled_idx in disabled_items {
		if disabled_idx == item_idx do return true
	}

	return false
}

select :: proc(
	ui: ^UI,
	value: ^int,
	options: []string,
	select_options: Select = {},
	loc := #caller_location,
) -> Result {
	style := select_options.style
	if style == nil {
		style = &ui.styles.select
	}

	id := make_id(ui, loc, select_options.key)
	select_state, _ := get_state(ui, sub_id(id, 0x5e1ec7), Select_State)
	result := interact(ui, id)
	layer_id := sub_id(id, LIST_LAYER_TAG)
	locked := select_options.disabled || select_options.read_only

	if !locked {
		if ui.active == id && ui.pointer.pressed[.Left] {
			select_state.open = !select_state.open
			select_state.by_pointer = select_state.open
			select_state.press_time = ui.time
			select_state.from_end = false
			ui.dirty = true
		} else if result.clicked && !(ui.active == id && ui.pointer.released[.Left]) {
			select_state.open = !select_state.open
			select_state.from_end = false
			ui.dirty = true
		}

		if result.focused && !select_state.open {
			ui.ime.text = true
			down := key_pressed(ui, .Down) || key_pressed(ui, .Down, {.Alt})
			up := !down && (key_pressed(ui, .Up) || key_pressed(ui, .Up, {.Alt}))
			if down || up {
				select_state.open = true
				select_state.from_end = up
				ui.dirty = true
			}

			for &event in ui.events {
				if event.kind != .Text || event.handled {
					continue
				}

				event.handled = true

				query := strings.to_lower(event.text, ui.temp)
				option_count := len(options)
				for step in 1 ..= option_count {
					option_idx := (max(value^, 0) + step) % option_count
					option_label := strings.to_lower(options[option_idx], ui.temp)
					if strings.has_prefix(option_label, query) &&
					   !item_disabled(select_options.disabled_items, option_idx) {
						if value^ != option_idx {
							value^ = option_idx
							result.changed = true
							ui.dirty = true
						}
						break
					}
				}
			}
		}
	}

	if select_state.open && (locked || layer_dismissed(ui, layer_id)) {
		select_state.open = false
	}

	width := select_options.width
	if width == {} {
		width = fixed(style.width)
	}

	trigger_box := variant_box(style.trigger)
	trigger_box.dir = .Row
	trigger_box.align = .Center
	trigger_box.gap = style.gap
	trigger_box.width = width
	trigger_box.height = fixed(style.height * ui.system.text_scale)
	trigger_box.padding = style.padding
	trigger_box.radius = style.radius
	trigger_box.clickable = true
	trigger_box.focusable = true
	trigger_box.disabled = select_options.disabled
	trigger_box.role = .Combobox
	trigger_box.label = select_options.label
	trigger_box.cursor = .Default
	if !locked {
		trigger_box.cursor = .Pointer
	}

	trigger_idx := enter_node(ui, id, trigger_box)
	trigger_a11y := node_a11y_mut(ui, &ui.nodes[trigger_idx])
	trigger_a11y.states += {.Has_Popup}
	if select_state.open {
		trigger_a11y.states += {.Expanded}
	}
	if select_options.read_only {
		trigger_a11y.states += {.Read_Only}
	}

	current_label := select_options.placeholder
	has_value := value^ >= 0 && value^ < len(options)
	if has_value {
		current_label = options[value^]
	}
	trigger_a11y.value = tclone(ui, current_label)

	label_color := style.placeholder
	if has_value {
		label_color = {}
	}
	label_idx := add_node(ui, sub_id(id, 1), .Text, {width = grow(), text = {color = label_color}})
	set_text(ui, label_idx, current_label)
	ui.nodes[label_idx].bits -= {.Wrap}
	ui.nodes[label_idx].flags += {.Hidden_A11y}

	icon_child(ui, id, 2, .Chevron_Down, style.chevron_size, style.chevron)
	leave(ui)

	if select_state.open {
		popover := surface_layer_box(style.popup, fit(), .Listbox, select_options.label)

		layer_options := Layer_Options {
			anchor = {
				to = id,
				side = .Bottom,
				align = .Start,
				offset = style.offset,
				match_width = true,
			},
			dismissable = true,
			autofocus = true,
			box = popover,
			enter = true,
		}
		layer_begin(ui, layer_id, layer_options)

		selected := value^
		scroll_id := sub_id(layer_id, LIST_SCROLL_TAG)
		scroll_begin(
			ui,
			scroll_id,
			{width = grow(), height = {kind = .Fit, max = style.max_height}},
			false,
		)

		list := List_Ctx {
			id       = layer_id,
			selected = (^int)(rawptr(&selected)),
			ids      = make([dynamic]Id, 0, len(options), ui.temp),
			keys     = make([dynamic]u64, 0, len(options), ui.temp),
			labels   = make([dynamic]string, 0, len(options), ui.temp),
			disabled = make([dynamic]bool, 0, len(options), ui.temp),
			commit   = -1,
			follow   = false,
			style    = &style.option,
			hovered  = -1,
			pressed  = -1,
			right    = -1,
			toggle   = -1,
		}
		append(&ui.lists, list)
		roving_begin(ui, layer_id)

		released := select_state.by_pointer && let_go(ui, .Left)
		release_pick := -1
		autofocus := value^
		if !has_value && select_state.from_end {
			autofocus = len(options) - 1
		}

		for option_label, option_idx in options {
			disabled := item_disabled(select_options.disabled_items, option_idx)
			option_result := option(ui, option_label, {key = 0, disabled = disabled})
			option_node := find_node_back(ui, option_result.id)
			if option_idx == autofocus {
				ui.nodes[option_node].flags += {.Autofocus}
			}
			if pointer_over(ui, option_result.id) && !disabled {
				if pointer_moved(ui) && ui.focus != option_result.id {
					set_focus(ui, option_result.id, false)
				}
				if released {
					release_pick = option_idx
				}
			}
		}

		open_list := &ui.lists[len(ui.lists) - 1]
		focused_idx := -1
		for option_id, option_idx in open_list.ids {
			if option_id == ui.focus do focused_idx = option_idx
		}

		roving_end(ui, layer_id, {vertical = true, typeahead = true, home_end = true})

		commit := open_list.commit
		if release_pick >= 0 do commit = release_pick

		if focused_idx >= 0 {
			page := 0
			if key_pressed(ui, .Page_Down) {
				page = SELECT_PAGE
			} else if key_pressed(ui, .Page_Up) {
				page = -SELECT_PAGE
			}

			if page != 0 {
				target := clamp(focused_idx + page, 0, len(open_list.ids) - 1)
				direction := -1
				if page > 0 do direction = 1

				for target != focused_idx && item_disabled(select_options.disabled_items, target) {
					target -= direction
				}
				set_focus(ui, open_list.ids[target], true)
			}

			win_tab := ui.host.platform == .Windows && key_peek(ui, .Tab)
			if key_pressed(ui, .Up, {.Alt}) || win_tab {
				commit = focused_idx
			}
		}

		pop(&ui.lists)
		scroll_finish(ui)

		if key_pressed(ui, .Escape) || key_pressed(ui, .Tab) || key_pressed(ui, .Tab, {.Shift}) {
			select_state.open = false
			ui.dirty = true
		}

		layer_end(ui)

		if released && release_pick < 0 {
			if pointer_over(ui, id) && ui.time - select_state.press_time > SELECT_HOLD {
				select_state.open = false
			}
			select_state.by_pointer = false
			ui.dirty = true
		}

		if commit >= 0 {
			invariant(commit < len(options), "dui: select committed an option outside its options")
			if value^ != commit {
				value^ = commit
				result.changed = true
			}
			select_state.open = false
			select_state.by_pointer = false
			ui.dirty = true
		}
	}

	ui.last_id = id
	ui.last_node = trigger_idx
	result.open = select_state.open
	return result
}

Combobox :: struct {
	placeholder:    string,
	width:          Size,
	label:          string,
	key:            u64,
	empty:          string,
	disabled_items: []int,
	autocomplete:   bool,
	strict:         bool,
	clearable:      bool,
	style:          ^Combobox_Style,
}

Combobox_State :: struct {
	open:      bool,
	active:    int,
	field_id:  Id,
	completed: bool,
	focused:   bool,
}

@(private)
contains_fold :: proc(ui: ^UI, text, query: string) -> bool {
	if len(query) == 0 do return true

	return strings.contains(strings.to_lower(text, ui.temp), strings.to_lower(query, ui.temp))
}

@(private)
prefix_fold :: proc(ui: ^UI, text, query: string) -> bool {
	return strings.has_prefix(strings.to_lower(text, ui.temp), strings.to_lower(query, ui.temp))
}

// The next enabled entry of filtered from at, stepping by step and wrapping.
@(private)
combobox_step :: proc(filtered: []int, disabled_items: []int, at, step: int) -> int {
	count := len(filtered)
	for k in 1 ..= count {
		next_idx := ((at + step * k) % count + count) % count
		if !item_disabled(disabled_items, filtered[next_idx]) do return next_idx
	}

	return at
}

combobox :: proc(
	ui: ^UI,
	query: ^strings.Builder,
	value: ^int,
	items: []string,
	options: Combobox = {},
	loc := #caller_location,
) -> Result {
	style := options.style
	if style == nil {
		style = &ui.styles.combobox
	}

	id := make_id(ui, loc, options.key)
	combobox_state, _ := get_state(ui, sub_id(id, 0xc0b0), Combobox_State)
	layer_id := sub_id(id, LIST_LAYER_TAG)
	query_text := strings.to_string(query^)

	typed := query_text
	if combobox_state.completed && combobox_state.field_id != 0 {
		sel_start, sel_end := field_selection(ui, combobox_state.field_id)
		if sel_start < sel_end && sel_end == len(query_text) {
			typed = query_text[:sel_start]
		} else {
			combobox_state.completed = false
		}
	}

	show_all := value^ >= 0 && value^ < len(items) && items[value^] == query_text
	filtered := make([dynamic]int, 0, len(items), ui.temp)
	for item, item_idx in items {
		if show_all || prefix_fold(ui, item, typed) {
			append(&filtered, item_idx)
		}
	}
	if !show_all {
		for item, item_idx in items {
			if !prefix_fold(ui, item, typed) && contains_fold(ui, item, typed) {
				append(&filtered, item_idx)
			}
		}
	}

	if combobox_state.active >= len(filtered) {
		combobox_state.active = len(filtered) - 1
	}
	if combobox_state.active < 0 {
		combobox_state.active = 0
	}
	invariant(
		len(filtered) == 0 || (combobox_state.active >= 0 && combobox_state.active < len(filtered)),
		"dui: combobox active item is outside the filtered options",
	)

	first_enabled := 0
	if len(filtered) > 0 && item_disabled(options.disabled_items, filtered[0]) {
		first_enabled = combobox_step(filtered[:], options.disabled_items, 0, 1)
	}

	committed := -1
	focused := combobox_state.field_id != 0 && ui.focus == combobox_state.field_id
	if focused {
		if key_pressed(ui, .Down, {.Alt}) {
			if !combobox_state.open {
				combobox_state.open = true
				combobox_state.active = first_enabled
			}
			ui.dirty = true
		} else if key_pressed(ui, .Up, {.Alt}) {
			combobox_state.open = false
			ui.dirty = true
		} else if key_peek(ui, .Down) || key_peek(ui, .Up) {
			down := key_pressed(ui, .Down)
			if !down do _ = key_pressed(ui, .Up)

			if !combobox_state.open {
				combobox_state.open = true
				combobox_state.active = first_enabled
				if !down && len(filtered) > 0 {
					combobox_state.active = combobox_step(
						filtered[:],
						options.disabled_items,
						0,
						-1,
					)
				}
				if show_all {
					for item_idx, filtered_idx in filtered {
						if item_idx == value^ {
							combobox_state.active = filtered_idx
						}
					}
				}
			} else if len(filtered) > 0 {
				step := -1
				if down do step = 1

				combobox_state.active = combobox_step(
					filtered[:],
					options.disabled_items,
					combobox_state.active,
					step,
				)
			}
			ui.dirty = true
		}

		if combobox_state.open && key_peek(ui, .Enter) {
			_ = key_pressed(ui, .Enter)
			if len(filtered) > 0 &&
			   !item_disabled(options.disabled_items, filtered[combobox_state.active]) {
				committed = filtered[combobox_state.active]
			}
		}

		if key_peek(ui, .Escape) {
			if combobox_state.open {
				_ = key_pressed(ui, .Escape)
				combobox_state.open = false
				ui.dirty = true
			} else if options.clearable && len(query_text) > 0 {
				_ = key_pressed(ui, .Escape)
				strings.builder_reset(query)
				query_text = ""
				combobox_state.completed = false
				if value^ >= 0 do value^ = -1

				ui.dirty = true
			}
		}

		if key_peek(ui, .Tab) || key_peek(ui, .Tab, {.Shift}) {
			for item, item_idx in items {
				if strings.equal_fold(item, query_text) &&
				   !item_disabled(options.disabled_items, item_idx) {
					committed = item_idx
					break
				}
			}

			combobox_state.open = false
		}
	}

	if combobox_state.open && layer_dismissed(ui, layer_id) {
		combobox_state.open = false
	}

	width := options.width
	if width == {} {
		width = fixed(style.width)
	}

	enter_node(ui, id, {width = width})

	field_result := field_begin(
		ui,
		query,
		{placeholder = options.placeholder, label = options.label, width = grow()},
	)
	field_text(ui)

	toggle := Button {
		variant   = .Ghost,
		size      = .Small,
		focusable = false,
		key       = 0xc4e7,
		width     = fixed(24),
		icon      = .Chevron_Down,
		label     = fmt.tprintf("Show %s options", options.label),
	}
	toggled := button(ui, "", toggle, loc).clicked
	field_end(ui)
	combobox_state.field_id = field_result.id

	field_idx := find_node_back(ui, field_result.id)
	field_a11y := node_a11y_mut(ui, &ui.nodes[field_idx])
	field_a11y.role = .Combobox
	field_a11y.states += {.Has_Popup}
	field_a11y.autocomplete = .List
	if combobox_state.open {
		field_a11y.controls = layer_id
	}

	if toggled {
		combobox_state.open = !combobox_state.open
		combobox_state.active = first_enabled
		set_focus(ui, field_result.id, false)
		ui.dirty = true
	}

	text_now := strings.to_string(query^)
	if field_result.changed {
		typed_now := false
		for event in ui.events {
			typed_now ||= event.kind == .Text
		}

		combobox_state.completed = false
		sel_start, sel_end := field_selection(ui, field_result.id)
		if options.autocomplete && typed_now && sel_start == sel_end && sel_end == len(text_now) {
			for item, item_idx in items {
				if len(item) > len(text_now) &&
				   prefix_fold(ui, item, text_now) &&
				   !item_disabled(options.disabled_items, item_idx) {
					strings.write_string(query, item[len(text_now):])
					set_field_selection(ui, field_result.id, len(text_now), len(item))
					combobox_state.completed = true
					break
				}
			}
		}

		combobox_state.open = true
		combobox_state.active = 0
		ui.dirty = true
	}

	if field_result.clicked && !combobox_state.open {
		combobox_state.open = true
		ui.dirty = true
	}
	if !field_result.focused && !toggled && combobox_state.open && !pointer_over(ui, layer_id) {
		combobox_state.open = false
	}
	if combobox_state.focused && !field_result.focused && committed < 0 && options.strict {
		valid := ""
		if value^ >= 0 && value^ < len(items) {
			valid = items[value^]
		}

		if strings.to_string(query^) != valid {
			strings.builder_reset(query)
			strings.write_string(query, valid)
			ui.dirty = true
		}
		combobox_state.completed = false
	}
	combobox_state.focused = field_result.focused

	if combobox_state.open {
		node_a11y_mut(ui, &ui.nodes[field_idx]).states += {.Expanded}

		popover := surface_layer_box(style.popup, fit(), .Listbox, options.label)

		layer_options := Layer_Options {
			anchor = {
				to = id,
				side = .Bottom,
				align = .Start,
				offset = style.offset,
				match_width = true,
			},
			dismissable = true,
			box = popover,
			extra = {.No_Blur},
			enter = true,
		}
		layer_begin(ui, layer_id, layer_options)

		scroll_begin(
			ui,
			sub_id(layer_id, LIST_SCROLL_TAG),
			{width = grow(), height = {kind = .Fit, max = style.max_height}},
			false,
		)

		if len(filtered) == 0 {
			enter_node(
				ui,
				sub_id(layer_id, 0xe),
				{padding = style.empty_padding, text = {color = style.empty}},
			)
			empty_idx := add_node(ui, sub_id(layer_id, 0xf), .Text, {})

			empty_text := "No results"
			if len(options.empty) > 0 {
				empty_text = options.empty
			}
			set_text(ui, empty_idx, empty_text)
			leave(ui)
		}

		for item_idx, filtered_idx in filtered {
			option_id := sub_id(layer_id, u64(item_idx) + 1)
			disabled := item_disabled(options.disabled_items, item_idx)
			result := interact(ui, option_id)
			// Options above this one are built already: build again so one shows highlighted.
			if result.hovered && pointer_moved(ui) && !disabled && combobox_state.active != filtered_idx {
				combobox_state.active = filtered_idx
				ui.dirty = true
			}
			if result.clicked && !disabled {
				committed = item_idx
			}

			active := filtered_idx == combobox_state.active && !disabled
			selected := item_idx == value^

			fill: Color
			if active do fill = style.option.highlight

			option_idx := enter_node(
				ui,
				option_id,
				{
					dir = .Row,
					align = .Center,
					gap = style.option.gap,
					width = grow(),
					padding = style.option.padding,
					radius = style.option.radius,
					clickable = true,
					disabled = disabled,
					disabled_look = {opacity = 0.5},
					role = .Option,
					label = items[item_idx],
					fill = fill,
				},
			)

			if active {
				node_a11y_mut(ui, &ui.nodes[option_idx]).states += {.Selected}
				node_a11y_mut(ui, &ui.nodes[field_idx]).active = option_id
				if focused && ui.keyboard_mode {
					ui.reveal = option_id
				}
			}

			label_idx := add_node(ui, sub_id(option_id, 2), .Text, {width = grow()})
			set_text(ui, label_idx, items[item_idx])
			ui.nodes[label_idx].bits -= {.Wrap}

			if selected {
				icon_child(ui, option_id, 3, .Check, style.option.check_size)
			}

			leave(ui)
		}

		scroll_finish(ui)
		layer_end(ui)
	}

	leave(ui)

	combobox_result := field_result
	combobox_result.id = id
	if committed >= 0 {
		if value^ != committed {
			value^ = committed
			combobox_result.changed = true
		}

		committed_label := items[committed]
		strings.builder_reset(query)
		strings.write_string(query, committed_label)
		set_field_selection(ui, field_result.id, len(committed_label), len(committed_label))

		combobox_state.open = false
		combobox_state.completed = false
		ui.dirty = true
		combobox_result.submitted = true
	} else {
		combobox_result.changed = false
	}

	combobox_result.open = combobox_state.open
	ui.last_id = id

	return combobox_result
}

Tabs :: struct {
	key:      u64,
	label:    string,
	width:    Size,
	style:    ^Tabs_Style,
	// Set to show close buttons; gets the index of a tab the user closed.
	closed:   ^int,
	// One per label; a disabled tab is dimmed, skipped by keys and can't be picked.
	disabled: []bool,
	// Display position to tab index. With it set, dragging a tab reorders it.
	order:    []int,
}

TAB_CLOSE_SIZE :: 24

@(private)
tab_close_draw :: proc(ui: ^UI, node: ^Node) {
	draw_icon(
		ui,
		.Close,
		rect_inset(node_rect(node), 7),
		(^Color)(ui.node_extras[node.extra_idx].draw_data)^,
	)
}

@(private)
Tabs_State :: struct {
	dragging:  int,
	grab:      f32,
	// How far the dragged tab was moved from its place in the last build, which its rect holds.
	shift:     f32,
	started:   bool,
	cancelled: bool,
	saved:     [64]int,
	saved_len: int,
}

@(private)
tab_enabled :: proc(options: Tabs, tab_idx: int) -> bool {
	return tab_idx >= len(options.disabled) || !options.disabled[tab_idx]
}

// Ctrl+Tab, Ctrl+Page Up/Down and Cmd+Shift+[ ] step through the tabs, Cmd+1 to Cmd+9 pick one.
@(private)
tabs_keys :: proc(ui: ^UI, id: Id, selected: ^int, shown: []int, options: Tabs) -> bool {
	count := len(shown)
	if count == 0 do return false

	pos := 0
	for tab_idx, shown_idx in shown {
		if tab_idx == selected^ do pos = shown_idx
	}

	inside := ui.focus != 0 && is_inside(ui, ui.focus, id)
	step := 0
	mac := ui.host.platform == .Mac
	if key_pressed(ui, .Tab, {.Ctrl}) || (inside && key_pressed(ui, .Page_Down, {.Ctrl})) {
		step = 1
	} else if key_pressed(ui, .Tab, {.Ctrl, .Shift}) ||
	   (inside && key_pressed(ui, .Page_Up, {.Ctrl})) {
		step = -1
	} else if mac && key_pressed(ui, .Right_Bracket, {.Cmd, .Shift}) {
		step = 1
	} else if mac && key_pressed(ui, .Left_Bracket, {.Cmd, .Shift}) {
		step = -1
	}

	target := -1
	if step != 0 {
		for k in 1 ..< count + 1 {
			shown_idx := ((pos + step * k) % count + count) % count
			if tab_enabled(options, shown[shown_idx]) {
				target = shown[shown_idx]
				break
			}
		}
	}

	jump := Mods{.Alt}
	if mac do jump = Mods{.Cmd}

	for n in 1 ..= 9 {
		if !key_pressed(ui, Key(int(Key.N0) + n), jump) do continue

		if n == 9 {
			for shown_idx := count - 1; shown_idx >= 0; shown_idx -= 1 {
				if tab_enabled(options, shown[shown_idx]) {
					target = shown[shown_idx]
					break
				}
			}
		} else if n <= count && tab_enabled(options, shown[n - 1]) {
			target = shown[n - 1]
		}
	}

	if target < 0 || target == selected^ do return false

	selected^ = target
	ui.dirty = true
	return true
}

// The enabled tab after a closing one in display order, else the one before; -1 if none.
@(private)
tabs_neighbour :: proc(options: Tabs, shown: []int, closing: int) -> int {
	pos := 0
	for tab_idx, shown_idx in shown {
		if tab_idx == closing do pos = shown_idx
	}

	for tab_idx in shown[pos + 1:] {
		if tab_enabled(options, tab_idx) do return tab_idx
	}

	for shown_idx := pos - 1; shown_idx >= 0; shown_idx -= 1 {
		if tab_enabled(options, shown[shown_idx]) {
			return shown[shown_idx]
		}
	}

	return -1
}

@(private)
tabs_end :: proc(
	ui: ^UI,
	selected: ^int,
	labels: []string,
	options: Tabs,
	loc: runtime.Source_Code_Location,
) {
	leave(ui)
	leave(ui)
}

// Dragging a tab past a neighbour's middle swaps them; Escape puts the order back.
@(private)
tabs_drag :: proc(ui: ^UI, tabs_state: ^Tabs_State, options: Tabs, tab_ids: []Id) {
	order := options.order
	dragged := tabs_state.dragging
	if dragged >= len(tab_ids) {
		tabs_state.dragging = -1
		tabs_state.started = false
		return
	}
	if dragged < 0 || !table_order_valid(ui, order, len(tab_ids)) {
		return
	}

	if ui.active != tab_ids[dragged] || !ui.pointer.down[.Left] {
		tabs_state.dragging = -1
		tabs_state.started = false
		ui.dirty = true
		return
	}

	if tabs_state.cancelled do return

	if tabs_state.started && key_pressed(ui, .Escape) {
		// Tabs the app added or took out since make the old order wrong: keep the new one.
		if tabs_state.saved_len == len(order) do copy(order, tabs_state.saved[:len(order)])
		tabs_state.cancelled = true
		tabs_state.started = false
		ui.dirty = true
		return
	}

	pos := -1
	for tab_idx, order_idx in order {
		if tab_idx == dragged do pos = order_idx
	}

	rect := prev_get(ui, tab_ids[dragged]).rect
	// The dragged tab is placed from where it was laid out, which a swap moves: build again then.
	append(&ui.rect_reads, Rect_Read{tab_ids[dragged], rect})
	centre := pointer_pos(ui).x - tabs_state.grab
	if !tabs_state.started {
		if abs(centre - rect_center(rect).x) < 4 || len(order) > len(tabs_state.saved) {
			return
		}

		tabs_state.started = true
		copy(tabs_state.saved[:], order)
		tabs_state.saved_len = len(order)
	}

	// The neighbours are passed by where they were laid out, which the app may change by
	// moving tabs itself: build again then.
	for neighbour in ([2]int{pos - 1, pos + 1}) {
		if pos < 0 || neighbour < 0 || neighbour >= len(order) do continue

		neighbour_id := tab_ids[order[neighbour]]
		if built, built_ok := prev_get(ui, neighbour_id); built_ok {
			append(&ui.rect_reads, Rect_Read{neighbour_id, built.rect})
		}
	}

	if pos > 0 && centre <= rect_center(prev_get(ui, tab_ids[order[pos - 1]]).rect).x {
		order[pos - 1], order[pos] = order[pos], order[pos - 1]
		ui.dirty = true
	} else if pos >= 0 &&
	   pos + 1 < len(order) &&
	   centre >= rect_center(prev_get(ui, tab_ids[order[pos + 1]]).rect).x {
		order[pos + 1], order[pos] = order[pos], order[pos + 1]
		ui.dirty = true
	}
}

@(require_results, deferred_in = tabs_end)
tabs :: proc(
	ui: ^UI,
	selected: ^int,
	labels: []string,
	options: Tabs = {},
	loc := #caller_location,
) -> bool {
	style := options.style
	if style == nil {
		style = &ui.styles.tabs
	}

	id := make_id(ui, loc, options.key)

	width := options.width
	if width == {} {
		width = grow()
	}

	enter_node(ui, id, {width = width, gap = style.panel_gap})

	shown := options.order
	if !table_order_valid(ui, shown, len(labels)) {
		shown = make([]int, len(labels), ui.temp)
		for &tab_idx, shown_idx in shown {
			tab_idx = shown_idx
		}
	}

	tabs_state, fresh := get_state(ui, sub_id(id, 3), Tabs_State)
	if fresh do tabs_state.dragging = -1

	keyed := tabs_keys(ui, id, selected, shown, options)

	list_id := sub_id(id, 1)
	list_box := surface_layer_box(style.list, {}, .Tab_List, options.label)
	list_box.dir = .Row
	list_box.gap = style.list_gap
	list_box.align = .Center
	enter_node(ui, list_id, list_box)
	roving_begin(ui, list_id)

	tab_ids := make([]Id, len(labels), ui.temp)
	close := -1
	refocus := false
	focus_tab := false
	for tab_idx in shown {
		tab_ids[tab_idx] = sub_id(id, u64(tab_idx) + 100)
		focus_tab = focus_tab || ui.focus == tab_ids[tab_idx]
	}

	if keyed && focus_tab {
		set_focus(ui, tab_ids[selected^], ui.focus_visible)
	}
	tabs_drag(ui, tabs_state, options, tab_ids)

	for tab_idx in shown {
		tab_label := labels[tab_idx]
		tab_id := tab_ids[tab_idx]
		enabled := tab_enabled(options, tab_idx)

		result := interact(ui, tab_id)
		pointer_down := result.pressed && ui.pointer.pressed[.Left]
		if (result.clicked || pointer_down || spring_load(ui, tab_id)) &&
		   enabled &&
		   selected^ != tab_idx {
			selected^ = tab_idx
			ui.dirty = true
		}

		if pointer_down && len(options.order) == len(labels) {
			tabs_state.dragging = tab_idx
			tabs_state.started = false
			tabs_state.cancelled = false
			tabs_state.grab = pointer_pos(ui).x - rect_center(result.rect).x
		}

		is_selected := selected^ == tab_idx

		tab_text := style.text
		hover := Look {
			text = style.hover_text,
		}
		if is_selected {
			tab_text.color = style.selected_text
			hover = {}
		}

		tab_box := Box {
			padding   = style.tab_padding,
			radius    = style.tab_radius,
			clickable = true,
			focusable = true,
			disabled  = !enabled,
			role      = .Tab,
			cursor    = .Pointer,
			text      = tab_text,
			hover     = hover,
		}
		if is_selected {
			tab_box.fill = style.selected_fill
			tab_box.border = style.selected_border
			tab_box.border_width = 1
			tab_box.shadow = style.selected_shadow
		}
		if tabs_state.started && tabs_state.dragging == tab_idx {
			// Whole pixels, as the rect is snapped to: a fraction would move it back and forth.
			laid_out := rect_center(result.rect).x - tabs_state.shift
			tabs_state.shift = math.round(pointer_pos(ui).x - tabs_state.grab - laid_out)
			tab_box.translate.x = tabs_state.shift
		} else if tabs_state.dragging == tab_idx || tabs_state.dragging < 0 {
			tabs_state.shift = 0
		}

		if options.closed != nil {
			tab_box.dir = .Row
			tab_box.align = .Center
			tab_box.gap = 6
		}

		tab_node_idx := enter_node(ui, tab_id, tab_box, {.Roving_Item})
		if is_selected {
			tab_a11y := node_a11y_mut(ui, &ui.nodes[tab_node_idx])
			tab_a11y.states += {.Selected}
			tab_a11y.controls = sub_id(id, 2)
			mark_stop(ui, tab_id)
		}

		label_idx := add_label_text(ui, sub_id(tab_id, 1), tab_label)

		if options.closed != nil && enabled {
			node_a11y_mut(ui, &ui.nodes[tab_node_idx]).label =
				node_text(ui, &ui.nodes[label_idx]).text
			close_id := sub_id(tab_id, 2)
			if interact(ui, close_id).clicked {
				close = tab_idx
			}
			if let_go(ui, .Middle) && result.hovered {
				close = tab_idx
			}
			if result.focused do ui.closes_tab = true

			if result.focused &&
			   (key_pressed(ui, .Delete) ||
					   key_pressed(ui, .Backspace) ||
					   key_pressed(ui, .W, {primary_mod(ui)})) {
				close = tab_idx
				refocus = true
			}

			close_shown := result.hovered || result.focus_visible
			close_opacity: f32 = MIN_OPACITY
			if close_shown do close_opacity = 1

			close_box := Box {
				width = fixed(TAB_CLOSE_SIZE),
				height = fixed(TAB_CLOSE_SIZE),
				radius = TAB_CLOSE_SIZE / 2,
				clickable = true,
				role = .Button,
				label = fmt.tprintf("Close %s", tab_label),
				cursor = .Pointer,
				hover = {fill = with_alpha(style.hover_text, 30)},
				opacity = close_opacity,
			}
			close_idx := add_node(ui, close_id, .Box, close_box)
			node_set_draw(ui, close_idx, tab_close_draw, new_clone(tab_text.color, ui.temp))
		}

		leave(ui)
	}

	moved := roving_end(ui, list_id, {horizontal = true, loop = true, home_end = true})
	for tab_idx in shown {
		tab_id := tab_ids[tab_idx]
		if tab_id == moved && selected^ != tab_idx {
			selected^ = tab_idx
			ui.dirty = true
		}
	}

	leave(ui)

	if close >= 0 {
		options.closed^ = close
		// The tabs after the closed one take the ids of the ones before, so a press on a tab or
		// its close button would pass to its neighbour.
		if ui.active != 0 && is_inside(ui, ui.active, list_id) do ui.active = 0
		tabs_state.dragging = -1
		tabs_state.started = false
		tabs_state.shift = 0
		closed_selected := close == selected^
		if closed_selected {
			selected^ = tabs_neighbour(options, shown, close)
		}
		if selected^ > close do selected^ -= 1
		if closed_selected {
			invariant(selected^ >= -1 && selected^ < len(labels) - 1, "dui: tab picked after a close is outside the tabs left")
		}

		if refocus && selected^ >= 0 {
			set_focus(ui, sub_id(id, u64(selected^) + 100), true)
		}
		ui.dirty = true
	}

	panel_label := ""
	if selected^ >= 0 && selected^ < len(labels) {
		panel_label = labels[selected^]
	}

	enter_node(
		ui,
		sub_id(id, 2),
		{width = grow(), gap = style.panel_gap, role = .Tab_Panel, label = panel_label},
	)
	return true
}
