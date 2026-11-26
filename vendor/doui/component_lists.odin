package doui

import "base:runtime"
import "core:strings"

LIST_LAYER_TAG :: 0x1a
LIST_SCROLL_TAG :: 0x5c

List_Ctx :: struct {
	id:       Id,
	selected: ^int,
	count:    int,
	ids:      [dynamic]Id,
	changed:  bool,
	commit:   int,
	follow:   bool,
	node:     i32,
	style:    ^Option_Style,
}

Listbox :: struct {
	width:  Size,
	height: Size,
	label:  string,
	key:    u64,
	style:  ^Listbox_Style,
}

@(private)
listbox_end :: proc(ui: ^Context, selected: ^int, options: Listbox, loc: runtime.Source_Code_Location) {
	list := &ui.lists[len(ui.lists) - 1]
	moved := roving_end(ui, list.id, {vertical = true, typeahead = true, home_end = true})

	if moved != 0 && list.follow {
		for option_id, option_idx in list.ids {
			if option_id == moved && list.selected^ != option_idx {
				list.selected^ = option_idx
				list.changed = true
				ui.dirty = true
			}
		}
	}

	pop(&ui.lists)
	scroll_finish(ui)
}

@(require_results, deferred_in = listbox_end)
listbox :: proc(ui: ^Context, selected: ^int, options: Listbox = {}, loc := #caller_location) -> bool {
	style := options.style
	if style == nil {
		style = &ui.styles.listbox
	}
	id := make_id(ui, loc, options.key)

	list_box := surface_layer_box(style.surface, options.width, .Listbox, options.label)
	list_box.height = options.height
	if list_box.width == {} {
		list_box.width = grow()
	}
	list_idx := scroll_begin(ui, id, list_box, false)

	list := List_Ctx {
		id       = id,
		selected = selected,
		ids      = make([dynamic]Id, 0, 16, ui.temp),
		commit   = -1,
		follow   = true,
		node     = list_idx,
		style    = &style.option,
	}
	append(&ui.lists, list)
	roving_begin(ui, id)
	return true
}

Option :: struct {
	disabled: bool,
	key:      u64,
	icon:     Icon,
	hint:     string,
}

option :: proc(ui: ^Context, label: string, options: Option = {}, loc := #caller_location) -> Result {
	list := &ui.lists[len(ui.lists) - 1]
	style := list.style

	option_idx := list.count
	list.count += 1
	id := sub_id(list.id, u64(option_idx) * 7919 + options.key + 1)
	append(&list.ids, id)

	result := interact(ui, id)
	if result.clicked && !options.disabled {
		if list.selected^ != option_idx {
			list.selected^ = option_idx
			list.changed = true
			result.changed = true
		}
		list.commit = option_idx
		ui.dirty = true
	}

	selected := list.selected^ == option_idx
	highlighted := result.focused && (ui.focus_visible || result.hovered)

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
		ui.nodes[row_idx].a11y.states += {.Selected}
		mark_stop(ui, id)
	}

	if options.icon != .None {
		icon_child(ui, id, 1, options.icon, style.icon_size)
	}

	label_idx := add_node(ui, sub_id(id, 2), .Text, {width = grow()})
	set_text(ui, label_idx, label)
	ui.nodes[label_idx].wrap = false

	if len(options.hint) > 0 {
		hint_idx := add_node(ui, sub_id(id, 3), .Text, {text = style.hint})
		set_text(ui, hint_idx, options.hint)
		ui.nodes[hint_idx].wrap = false
	}

	if selected && !list.follow {
		icon_child(ui, id, 4, .Check, style.check_size)
	}

	leave(ui)

	if result.focused && ui.focus_by_key {
		ui.reveal = id
	}
	result.selected = selected
	return result
}

Select :: struct {
	placeholder: string,
	width:       Size,
	disabled:    bool,
	label:       string,
	key:         u64,
	style:       ^Select_Style,
}

Select_State :: struct {
	open: bool,
}

select :: proc(
	ui: ^Context,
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

	if !select_options.disabled {
		if result.clicked {
			select_state.open = !select_state.open
			ui.dirty = true
		}

		if result.focused && !select_state.open {
			if key_pressed(ui, .Down) || key_pressed(ui, .Up) {
				select_state.open = true
				ui.dirty = true
			}

			for &event in ui.events {
				if event.kind != .Text || event.handled do continue

				event.handled = true

				query := strings.to_lower(event.text, ui.temp)
				option_count := len(options)
				for step in 1 ..= option_count {
					option_idx := (max(value^, 0) + step) % option_count
					option_label := strings.to_lower(options[option_idx], ui.temp)
					if strings.has_prefix(option_label, query) {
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

	if select_state.open && layer_dismissed(ui, layer_id) {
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
	trigger_box.height = fixed(style.height)
	trigger_box.padding = style.padding
	trigger_box.radius = style.radius
	trigger_box.clickable = true
	trigger_box.focusable = true
	trigger_box.disabled = select_options.disabled
	trigger_box.role = .Combobox
	trigger_box.label = select_options.label
	trigger_box.cursor = .Pointer

	trigger_idx := enter_node(ui, id, trigger_box)
	trigger := &ui.nodes[trigger_idx]
	trigger.a11y.states += {.Has_Popup}
	if select_state.open {
		trigger.a11y.states += {.Expanded}
	}

	current_label := select_options.placeholder
	has_value := value^ >= 0 && value^ < len(options)
	if has_value {
		current_label = options[value^]
	}
	trigger.a11y.value = tclone(ui, current_label)

	label_color := style.placeholder
	if has_value {
		label_color = {}
	}
	label_idx := add_node(ui, sub_id(id, 1), .Text, {width = grow(), text = {color = label_color}})
	set_text(ui, label_idx, current_label)
	ui.nodes[label_idx].wrap = false
	ui.nodes[label_idx].flags += {.Hidden_A11y}

	icon_child(ui, id, 2, .Chevron_Down, style.chevron_size, style.chevron)
	leave(ui)

	if select_state.open {
		popover := surface_layer_box(style.popup, fit(), .Listbox, select_options.label)

		layer_options := Layer_Options {
			anchor = {to = id, side = .Bottom, align = .Start, offset = style.offset, match_width = true},
			dismissable = true,
			autofocus = true,
			box = popover,
			enter = true,
		}
		layer_begin(ui, layer_id, layer_options)

		selected := value^
		scroll_id := sub_id(layer_id, LIST_SCROLL_TAG)
		scroll_begin(ui, scroll_id, {width = grow(), height = {kind = .Fit, max = style.max_height}}, false)

		list := List_Ctx {
			id       = layer_id,
			selected = (^int)(rawptr(&selected)),
			ids      = make([dynamic]Id, 0, len(options), ui.temp),
			commit   = -1,
			follow   = false,
			style    = &style.option,
		}
		append(&ui.lists, list)
		roving_begin(ui, layer_id)

		for option_label, option_idx in options {
			option_result := option(ui, option_label, {key = 0})
			if option_idx == value^ {
				ui.nodes[find_node_back(ui, option_result.id)].flags += {.Autofocus}
			}
		}

		open_list := &ui.lists[len(ui.lists) - 1]
		roving_end(ui, layer_id, {vertical = true, typeahead = true, home_end = true})
		commit := open_list.commit
		pop(&ui.lists)
		scroll_finish(ui)

		if key_pressed(ui, .Escape) || key_pressed(ui, .Tab) || key_pressed(ui, .Tab, {.Shift}) {
			select_state.open = false
			ui.dirty = true
		}
		layer_end(ui)

		if commit >= 0 {
			if value^ != commit {
				value^ = commit
				result.changed = true
			}
			select_state.open = false
			ui.dirty = true
		}
	}

	ui.last_id = id
	ui.last_node = trigger_idx
	result.open = select_state.open
	return result
}

Combobox :: struct {
	placeholder: string,
	width:       Size,
	label:       string,
	key:         u64,
	empty:       string,
	style:       ^Combobox_Style,
}

Combobox_State :: struct {
	open:     bool,
	active:   int,
	field_id: Id,
}

@(private)
contains_fold :: proc(ui: ^Context, text, query: string) -> bool {
	if len(query) == 0 {
		return true
	}
	return strings.contains(strings.to_lower(text, ui.temp), strings.to_lower(query, ui.temp))
}

combobox :: proc(
	ui: ^Context,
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

	show_all := value^ >= 0 && value^ < len(items) && items[value^] == query_text
	filtered := make([dynamic]int, 0, len(items), ui.temp)
	for item, item_idx in items {
		if show_all || contains_fold(ui, item, query_text) {
			append(&filtered, item_idx)
		}
	}

	if combobox_state.active >= len(filtered) {
		combobox_state.active = len(filtered) - 1
	}
	if combobox_state.active < 0 {
		combobox_state.active = 0
	}

	committed := -1
	focused := combobox_state.field_id != 0 && ui.focus == combobox_state.field_id
	if focused {
		if key_peek(ui, .Down) || key_peek(ui, .Up) {
			down := key_pressed(ui, .Down)
			if !down {
				_ = key_pressed(ui, .Up)
			}

			if !combobox_state.open {
				combobox_state.open = true
				combobox_state.active = 0
				if show_all {
					for item_idx, filtered_idx in filtered {
						if item_idx == value^ {
							combobox_state.active = filtered_idx
						}
					}
				}
			} else if len(filtered) > 0 {
				step := -1
				if down {
					step = 1
				}
				combobox_state.active = (combobox_state.active + step + len(filtered)) % len(filtered)
			}
			ui.dirty = true
		}

		if combobox_state.open && key_peek(ui, .Enter) {
			_ = key_pressed(ui, .Enter)
			if len(filtered) > 0 {
				committed = filtered[combobox_state.active]
			}
		}

		if combobox_state.open && key_pressed(ui, .Escape) {
			combobox_state.open = false
			ui.dirty = true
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

	field_result := field(ui, query, {placeholder = options.placeholder, label = options.label, width = grow()})
	combobox_state.field_id = field_result.id

	field_idx := find_node_back(ui, field_result.id)
	ui.nodes[field_idx].a11y.role = .Combobox
	ui.nodes[field_idx].a11y.states += {.Has_Popup}

	if field_result.changed {
		combobox_state.open = true
		combobox_state.active = 0
		ui.dirty = true
	}
	if field_result.clicked && !combobox_state.open {
		combobox_state.open = true
		ui.dirty = true
	}
	if !field_result.focused && combobox_state.open && !is_hovered(ui, layer_id) {
		combobox_state.open = false
	}

	if combobox_state.open {
		ui.nodes[field_idx].a11y.states += {.Expanded}

		popover := surface_layer_box(style.popup, fit(), .Listbox, options.label)

		layer_options := Layer_Options {
			anchor = {to = id, side = .Bottom, align = .Start, offset = style.offset, match_width = true},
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
			enter_node(ui, sub_id(layer_id, 0xe), {padding = style.empty_padding, text = {color = style.empty}})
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
			result := interact(ui, option_id)
			if result.hovered && ui.pointer.moved {
				combobox_state.active = filtered_idx
			}
			if result.clicked {
				committed = item_idx
			}

			active := filtered_idx == combobox_state.active
			selected := item_idx == value^

			fill: Color
			if active {
				fill = style.option.highlight
			}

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
					role = .Option,
					label = items[item_idx],
					fill = fill,
				},
			)

			if active {
				ui.nodes[option_idx].a11y.states += {.Selected}
				ui.nodes[field_idx].a11y.active = option_id
				if focused && ui.keyboard_mode {
					ui.reveal = option_id
				}
			}

			label_idx := add_node(ui, sub_id(option_id, 2), .Text, {width = grow()})
			set_text(ui, label_idx, items[item_idx])
			ui.nodes[label_idx].wrap = false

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
	key:   u64,
	label: string,
	width: Size,
	style: ^Tabs_Style,
}

@(private)
tabs_end :: proc(ui: ^Context, selected: ^int, labels: []string, options: Tabs, loc: runtime.Source_Code_Location) {
	leave(ui)
	leave(ui)
}

@(require_results, deferred_in = tabs_end)
tabs :: proc(ui: ^Context, selected: ^int, labels: []string, options: Tabs = {}, loc := #caller_location) -> bool {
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

	list_id := sub_id(id, 1)
	list_box := surface_layer_box(style.list, {}, .Tab_List, options.label)
	list_box.dir = .Row
	list_box.gap = style.list_gap
	enter_node(ui, list_id, list_box)
	roving_begin(ui, list_id)

	tab_ids := make([]Id, len(labels), ui.temp)
	for tab_label, tab_idx in labels {
		tab_id := sub_id(id, u64(tab_idx) + 100)
		tab_ids[tab_idx] = tab_id

		result := interact(ui, tab_id)
		if result.clicked && selected^ != tab_idx {
			selected^ = tab_idx
			ui.dirty = true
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
			role      = .Tab,
			cursor    = .Pointer,
			text      = tab_text,
			hover     = hover,
		}
		if is_selected {
			tab_box.fill = style.selected_fill
			tab_box.shadow = style.selected_shadow
		}

		tab_node_idx := enter_node(ui, tab_id, tab_box, {.Roving_Item})
		if is_selected {
			ui.nodes[tab_node_idx].a11y.states += {.Selected}
			mark_stop(ui, tab_id)
		}

		label_idx := add_node(ui, sub_id(tab_id, 1), .Text, {})
		set_text(ui, label_idx, tab_label)
		ui.nodes[label_idx].wrap = false
		leave(ui)
	}

	moved := roving_end(ui, list_id, {horizontal = true, loop = true, home_end = true})
	for tab_id, tab_idx in tab_ids {
		if tab_id == moved && selected^ != tab_idx {
			selected^ = tab_idx
			ui.dirty = true
		}
	}
	leave(ui)

	panel_label := ""
	if selected^ >= 0 && selected^ < len(labels) {
		panel_label = labels[selected^]
	}
	enter_node(ui, sub_id(id, 2), {width = grow(), gap = style.panel_gap, role = .Tab_Panel, label = panel_label})
	return true
}
