package dui

import "base:runtime"
import "core:strings"

Menu_State :: struct {
	open:          bool,
	by_key:        bool,
	sub:           Id,
	pending:       Id,
	triangle_from: Vec2,
	triangle_time: f64,
	pending_at:    f64,
	layer:         Id,
	node:          i32,
	point:         Vec2,
	style:         ^Menu_Style,
	placement:     Placement,
	at_point:      bool,
	to:            Id,
	rect:          Rect,
	from_end:      bool,
	press:         bool,
	opened_at:     f64,
	press_pos:     Vec2,
	hover_id:      Id,
	hover_time:    f64,
	separator:     Id,
	has_items:     bool,
	mnemonics:     [dynamic]Menu_Mnemonic,
	mnemonic_pick: Id,
}

@(private)
Menu_Mnemonic :: struct {
	id:  Id,
	key: Key,
}

Menu :: struct {
	side:      Side,
	align:     Align,
	width:     f32,
	key:       u64,
	id:        Id,
	anchor:    Id,
	disabled:  bool,
	placement: Placement,
	style:     ^Menu_Style,
}

MENU_TAG :: 0x3e9
MENU_LAYER_TAG :: 0x1a
SUBMENU_LAYER_TAG :: 0x5b
MENU_SCROLL_TAG :: 0x5c
SAFE_TRIANGLE_TIME :: 0.35
SUBMENU_DELAY :: 0.2
MENU_RELEASE_GRACE :: 0.15
SUBMENU_INTENT_TIME :: 0.12

Native_Item_Kind :: enum u8 {
	Item,
	Separator,
	Label,
	Submenu,
	Submenu_End,
}

Native_Item :: struct {
	kind:     Native_Item_Kind,
	id:       Id,
	label:    string,
	shortcut: string,
	disabled: bool,
	checked:  bool,
	danger:   bool,
}

Native_Menu :: struct {
	menu:  Id,
	point: Vec2,
	items: []Native_Item,
}

@(private)
Native_Build :: struct {
	menu:    Id,
	pick:    Id,
	request: bool,
	// A closed menu bar menu builds its items unseen when a shortcut was pressed, so an item's
	// shortcut picks it as a key equivalent does.
	keys:    bool,
}

@(private)
native_add :: proc(ui: ^UI, item: Native_Item) {
	if !ui.native.request do return

	allocator := arena_allocator(&ui.native_arena)
	stored := item
	stored.label = strings.clone(item.label, allocator)
	stored.shortcut = strings.clone(item.shortcut, allocator)
	append(&ui.native_items, stored)
}

@(private)
native_menu_begin :: proc(ui: ^UI, id, target: Id, by_key: bool) -> bool {
	if ui.native_pick[0] == id {
		ui.native = {
			menu = id,
			pick = ui.native_pick[1],
		}
		return true
	}

	if target == 0 do return false

	point: Vec2
	if ui.right_target == target {
		point = pointer_pos(ui)
	} else if by_key {
		point = rect_center(rect_of(ui, target))
	} else {
		return false
	}

	arena_free_all(&ui.native_arena)
	clear(&ui.native_items)
	ui.native = {
		menu    = id,
		request = true,
	}
	ui.native_request = {
		menu  = id,
		point = point,
	}

	return true
}

@(private)
menu_state :: proc(ui: ^UI, id: Id) -> ^Menu_State {
	menu_state, _ := get_state(ui, sub_id(id, MENU_TAG), Menu_State)
	return menu_state
}

@(private)
top_menu :: proc(ui: ^UI) -> ^Menu_State {
	if len(ui.menus) == 0 do return nil

	return ui.menus[len(ui.menus) - 1]
}

@(private)
menu_layer_begin :: proc(
	ui: ^UI,
	menu_state: ^Menu_State,
	layer_id: Id,
	anchor: Anchor,
	root: bool,
	width: f32,
	style: ^Menu_Style,
	placement: Placement = .Default,
) {
	style := style
	if style == nil {
		style = &ui.styles.menu
	}

	menu_state.style = style
	menu_state.placement = placement
	if placement == .Default {
		menu_state.placement = style.placement
	}

	anchor := anchor
	anchor.placement = menu_state.placement

	menu_width := style.min_width
	if width > 0 do menu_width = width

	menu_box := Box {
		width = fit(menu_width),
		role  = .Menu,
	}
	surface_box(&menu_box, style.panel)
	if ui.styles.pointer_on_buttons do menu_box.cursor = .Pointer
	menu_box.focusable = true
	menu_box.focus = {
		border = style.panel.border,
	}

	// A submenu the pointer opens leaves the focus on its item, as the pointer still is.
	takes_focus := root || menu_state.by_key
	extra: Node_Flags = {.No_Tab}
	if !menu_state.by_key && root {
		extra += {.Autofocus}
	}

	layer_options := Layer_Options {
		anchor      = anchor,
		dismissable = true,
		menu        = root,
		autofocus   = takes_focus,
		box         = menu_box,
		extra       = extra,
		enter       = true,
	}
	menu_state.node = layer_begin(ui, layer_id, layer_options)

	if _, was_shown := prev_get(ui, layer_id); !was_shown {
		// Where the pointer was when it last showed.
		menu_state.hover_id = 0
		menu_state.pending = 0
		if root do invariant(menu_state.sub == 0, "dui: newly shown menu has a submenu open")
	}
	menu_state.layer = layer_id
	menu_state.separator = 0
	menu_state.has_items = false
	menu_state.mnemonics = make([dynamic]Menu_Mnemonic, 0, 4, ui.temp)

	panel := style.panel
	room :=
		ui.size.y -
		2 * LAYER_MARGIN -
		panel.padding.top -
		panel.padding.bottom -
		2 * panel.border_width
	scroll_begin(
		ui,
		sub_id(layer_id, MENU_SCROLL_TAG),
		{width = grow(), height = {kind = .Fit, max = max(room, 0)}},
		false,
	)

	typing := len(ui.typeahead) > 0 && ui.typeahead_owner == layer_id
	if typing && ui.time - ui.typeahead_time <= TYPEAHEAD_RESET {
		for &event in ui.events {
			if event.kind == .Key && !event.handled && event.key == .Space && event.mods == {} {
				event.handled = true
			}
		}
	}

	roving_begin(ui, layer_id)
	append(&ui.menus, menu_state)
}

@(private)
Menu_Exit :: enum u8 {
	None,
	Close,
	Left,
	Right,
	Tab,
}

@(private)
menu_layer_end :: proc(ui: ^UI, menu_state: ^Menu_State) -> Menu_Exit {
	invariant(top_menu(ui) == menu_state, "dui: menu layer ended is not the top menu")
	layer_id := menu_state.layer

	if ui.focus == layer_id {
		first, last: Id
		for entry in ui.focus_order {
			if entry.group != layer_id do continue

			if first == 0 do first = entry.id
			last = entry.id
		}

		if key_pressed(ui, .Down) && first != 0 {
			set_focus(ui, first, true)
		} else if key_pressed(ui, .Up) && last != 0 {
			set_focus(ui, last, true)
		} else {
			menu_typeahead(ui, layer_id)
		}
	}

	menu_mnemonic_keys(ui, menu_state)

	if menu_state.from_end {
		menu_state.from_end = false

		last_node_idx := -1
		for entry in ui.focus_order {
			if entry.group == layer_id do last_node_idx = int(entry.node)
		}

		if last_node_idx >= 0 {
			ui.nodes[last_node_idx].flags += {.Autofocus}
		}
	}

	roving_end(ui, layer_id, {vertical = true, loop = true, typeahead = true, home_end = true})
	inside := ui.focus != 0 && node_in_subtree_open(ui, ui.focus, menu_state.node)

	if menu_state.sub != 0 && menu_state.hover_id != 0 && menu_state.hover_id != menu_state.sub {
		over_sub := pointer_over(ui, sub_id(menu_state.sub, SUBMENU_LAYER_TAG))
		if !over_sub && ui.time >= menu_state.hover_time + SUBMENU_DELAY {
			menu_state.sub = 0
			ui.dirty = true
		} else if !over_sub {
			wake(ui, menu_state.hover_time + SUBMENU_DELAY)
		}
	}

	exit := Menu_Exit.None
	if key_pressed(ui, .Escape) || (ui.host.platform == .Mac && key_pressed(ui, .Period, {.Cmd})) {
		exit = .Close
	}

	if inside {
		if key_pressed(ui, .Tab) {
			exit = .Tab
			ui.menu_tab = 1
		} else if key_pressed(ui, .Tab, {.Shift}) {
			exit = .Tab
			ui.menu_tab = -1
		}
		if key_pressed(ui, key_mirrored(ui, .Left)) {
			exit = .Left
		} else if key_pressed(ui, key_mirrored(ui, .Right)) {
			exit = .Right
		}
	}

	pop(&ui.menus)
	scroll_finish(ui)
	layer_end(ui)

	return exit
}

// Windows and Linux: the letter after & in an item label picks it, or cycles when several share it.
@(private)
menu_mnemonic_keys :: proc(ui: ^UI, menu_state: ^Menu_State) {
	if ui.host.platform == .Mac || len(menu_state.mnemonics) == 0 {
		return
	}

	for &event in ui.events {
		if event.handled || event.kind != .Key || event.mods != {} {
			continue
		}

		matches := 0
		first, after: Id
		passed := false
		for mnemonic in menu_state.mnemonics {
			if mnemonic.key != event.key do continue

			matches += 1
			if first == 0 do first = mnemonic.id
			if passed && after == 0 do after = mnemonic.id
			if mnemonic.id == ui.focus do passed = true
		}

		if matches == 0 do continue

		event.handled = true
		if matches == 1 {
			menu_state.mnemonic_pick = first
		} else {
			focus_id := first
			if after != 0 do focus_id = after

			set_focus(ui, focus_id, true)
		}

		ui.dirty = true
		for &text in ui.events {
			if !text.handled && text.kind == .Text {
				text.handled = true
			}
		}

		return
	}
}

@(private)
menu_mnemonic :: proc(ui: ^UI, label: string) -> (string, Key) {
	if strings.index_byte(label, '&') < 0 do return label, .None

	builder := strings.builder_make(ui.temp)
	key := Key.None
	for i := 0; i < len(label); i += 1 {
		label_char := label[i]
		if label_char != '&' || i + 1 >= len(label) {
			strings.write_byte(&builder, label_char)
			continue
		}

		i += 1
		next_char := label[i]
		strings.write_byte(&builder, next_char)
		if next_char == '&' || key != .None do continue

		switch next_char {
		case 'a' ..= 'z':
			key = Key(int(Key.A) + int(next_char - 'a'))
		case 'A' ..= 'Z':
			key = Key(int(Key.A) + int(next_char - 'A'))
		case '0' ..= '9':
			key = Key(int(Key.N0) + int(next_char - '0'))
		}
	}

	return strings.to_string(builder), key
}

@(private)
menu_typeahead :: proc(ui: ^UI, layer_id: Id) {
	members := make([dynamic]Focus_Entry, 0, 16, ui.temp)
	for entry in ui.focus_order {
		if entry.group == layer_id do append(&members, entry)
	}

	if len(members) == 0 do return

	ui.ime.text = true
	for &event in ui.events {
		if event.handled || event.kind != .Text {
			continue
		}

		event.handled = true
		match_idx := typeahead_match(ui, members[:], len(members) - 1, event.text)
		if match_idx >= 0 {
			set_focus(ui, members[match_idx].id, true)
			return
		}
	}
}

@(private)
in_triangle :: proc(p, a, b, c: Vec2) -> bool {
	side :: proc(p1, p2, p3: Vec2) -> f32 {
		return (p1.x - p3.x) * (p2.y - p3.y) - (p2.x - p3.x) * (p1.y - p3.y)
	}

	d1 := side(p, a, b)
	d2 := side(p, b, c)
	d3 := side(p, c, a)
	has_negative := d1 < 0 || d2 < 0 || d3 < 0
	has_positive := d1 > 0 || d2 > 0 || d3 > 0
	return !(has_negative && has_positive)
}

@(private)
in_safe_triangle :: proc(ui: ^UI, menu_state: ^Menu_State) -> bool {
	if menu_state.sub == 0 || ui.time - menu_state.triangle_time > SAFE_TRIANGLE_TIME {
		return false
	}

	submenu_rect := rect_of(ui, sub_id(menu_state.sub, SUBMENU_LAYER_TAG))
	if submenu_rect.w == 0 do return false

	edge_x := submenu_rect.x + submenu_rect.w
	if submenu_rect.x >= menu_state.triangle_from.x {
		edge_x = submenu_rect.x
	}

	top := Vec2{edge_x, submenu_rect.y - 8}
	bottom := Vec2{edge_x, submenu_rect.y + submenu_rect.h + 8}

	return in_triangle(pointer_pos(ui), menu_state.triangle_from, top, bottom)
}

@(private)
menu_hover :: proc(ui: ^UI, menu_state: ^Menu_State, id: Id, result: Result) -> bool {
	if !result.hovered {
		if menu_state.pending == id do menu_state.pending = 0
		return false
	}

	if !pointer_moved(ui) && menu_state.pending != id {
		return false
	}

	other_sub_open := menu_state.sub != 0 && menu_state.sub != id
	if other_sub_open && in_safe_triangle(ui, menu_state) {
		menu_state.pending = id
		wake(ui, menu_state.triangle_time + 0.36)
		return false
	}

	if other_sub_open {
		if menu_state.pending != id {
			menu_state.pending = id
			menu_state.pending_at = ui.time
		}
		if ui.time < menu_state.pending_at + SUBMENU_INTENT_TIME {
			wake(ui, menu_state.pending_at + SUBMENU_INTENT_TIME)
			return false
		}
	}

	if menu_state.hover_id != id {
		menu_state.hover_id = id
		menu_state.hover_time = ui.time
		if menu_state.pending == id {
			menu_state.hover_time = -SUBMENU_DELAY
		}
	}

	menu_state.pending = 0
	if ui.focus != id do set_focus(ui, id, false)

	return true
}

Menu_Item :: struct {
	shortcut:    string,
	icon:        Icon,
	icon_svg:    string,
	icon_image:  string,
	disabled:    bool,
	unavailable: bool,
	danger:      bool,
	key:         u64,
	checked:     Maybe(bool),
	radio:       bool,
	keep_open:   bool,
	tip:         string,
}

@(private)
Menu_Item_Open :: struct {
	id:      Id,
	node:    i32,
	label:   string,
	options: Menu_Item,
	sub:     bool,
	placed:  bool,
	native:  bool,
	outer:   ^Menu_Item_Open,
}

@(private)
menu_item_open :: proc(
	ui: ^UI,
	id: Id,
	label: string,
	options: Menu_Item,
	result: Result,
	sub: bool,
	open: bool,
) -> i32 {
	menu_state := top_menu(ui)
	style := menu_state.style
	menu_flush_separator(ui, menu_state)

	highlighted := (result.focused && (ui.focus_visible || result.hovered)) || open
	fill: Color
	if highlighted do fill = style.highlight

	item_role: Role = .Menu_Item
	if options.radio do item_role = .Menu_Item_Radio

	item_box := Box {
		dir = .Row,
		align = .Center,
		gap = style.item_gap,
		width = grow(),
		height = fixed(style.item_height),
		padding = style.item_padding,
		radius = style.item_radius,
		text = style.item_text,
		clickable = true,
		focusable = true,
		disabled = options.disabled || options.unavailable,
		role = item_role,
		label = label,
		cursor = ui.styles.pointer_on_buttons ? .Pointer : .Default,
		focus = {border = {1, 1, 1, 0}},
		fill = fill,
		key = options.key,
	}
	if options.danger {
		item_box.text.color = style.danger
	}
	if item_box.disabled && style.disabled.a > 0 {
		item_box.text.color = style.disabled
	}

	item_flags: Node_Flags = {.Roving_Item}
	if options.unavailable do item_flags += {.Focus_Disabled}

	item_idx := enter_node(ui, id, item_box, item_flags)
	if sub {
		a11y := node_a11y_mut(ui, &ui.nodes[item_idx])
		a11y.states += {.Has_Popup}
		if open do a11y.states += {.Expanded}
	}

	checked, has_check := options.checked.?
	if has_check && checked {
		node_a11y_mut(ui, &ui.nodes[item_idx]).states += {.Checked}
	}

	if has_check && !style.check_trailing {
		if checked {
			menu_tick(ui, id, 1, style, {})
		} else {
			icon_child(ui, id, 1, .None, style.icon_size)
		}
	} else {
		icon_color := style.icon
		if highlighted && style.icon_hover.a > 0 {
			icon_color = style.icon_hover
		}
		if options.danger || (item_box.disabled && style.disabled.a > 0) {
			icon_color = {}
		}
		icon_source(
			ui,
			id,
			1,
			options.icon,
			options.icon_svg,
			options.icon_image,
			style.icon_size,
			icon_color,
		)
	}

	return item_idx
}

@(private)
Menu_Tick_Draw :: struct {
	svg:   string,
	inset: f32,
	color: Color,
}

@(private)
menu_tick_draw :: proc(ui: ^UI, node: ^Node) {
	tick := (^Menu_Tick_Draw)(ui.node_extras[node.extra_idx].draw_data)
	color := tick.color
	if color.a == 0 {
		color = node_style(ui, node).color
	}

	draw_svg(ui, rect_inset(node_rect(node), tick.inset), tick.svg, color)
}

@(private)
menu_tick :: proc(ui: ^UI, parent: Id, tag: u64, style: ^Menu_Style, color: Color) {
	if style.tick_svg == "" {
		icon_child(ui, parent, tag, .Check, style.icon_size, color)
		return
	}

	tick_idx := add_node(
		ui,
		sub_id(parent, tag),
		.Box,
		{width = fixed(style.icon_size), height = fixed(style.icon_size)},
	)

	tick := new(Menu_Tick_Draw, ui.temp)
	tick^ = {style.tick_svg, style.tick_inset, color}

	node_set_draw(ui, tick_idx, menu_tick_draw, tick)
}

@(private)
menu_item_label :: proc(ui: ^UI, item: ^Menu_Item_Open) {
	if item.placed do return

	item.placed = true
	label_idx := add_node(ui, sub_id(item.id, 2), .Text, {width = grow()})
	set_text(ui, label_idx, item.label)
	ui.nodes[label_idx].bits -= {.Wrap}
}

@(private)
menu_item_close :: proc(ui: ^UI, item: ^Menu_Item_Open) {
	style := top_menu(ui).style
	menu_item_label(ui, item)

	options := item.options
	if len(options.shortcut) > 0 {
		shortcut_box := Box {
			text = style.shortcut,
		}
		shortcut_idx := add_node(ui, sub_id(item.id, 3), .Text, shortcut_box)
		set_text(ui, shortcut_idx, shortcut_glyphs(ui, options.shortcut))
		ui.nodes[shortcut_idx].bits -= {.Wrap}
		node_a11y_mut(ui, &ui.nodes[item.node]).shortcut =
			node_text(ui, &ui.nodes[shortcut_idx]).text
	}

	checked, has_check := options.checked.?
	if has_check && checked && style.check_trailing {
		menu_tick(ui, item.id, 5, style, style.check)
	}

	if item.sub {
		icon_child(ui, item.id, 4, .Chevron_Right, style.chevron_size, style.chevron)
	}

	invariant(ui.stack[len(ui.stack) - 1] == item.node, "dui: menu item ends a node it didn't open")
	leave(ui)
}

@(private)
menu_item_node :: proc(
	ui: ^UI,
	id: Id,
	label: string,
	options: Menu_Item,
	result: Result,
	sub: bool,
	open: bool,
) -> i32 {
	item := Menu_Item_Open {
		id      = id,
		label   = label,
		options = options,
		sub     = sub,
	}
	item.node = menu_item_open(ui, id, label, options, result, sub, open)
	menu_item_close(ui, &item)

	return item.node
}

@(private)
menu_item_native :: proc(ui: ^UI, id: Id, label: string, options: Menu_Item) -> bool {
	checked, has_checked := options.checked.?
	native_item := Native_Item {
		kind     = .Item,
		id       = id,
		label    = label,
		shortcut = options.shortcut,
		disabled = options.disabled,
		checked  = has_checked && checked,
		danger   = options.danger,
	}
	native_add(ui, native_item)

	if ui.native.keys {
		return !options.disabled && menu_shortcut_pressed(ui, options.shortcut)
	}

	return !options.disabled && ui.native.pick == id
}

@(private)
menu_item_pick :: proc(
	ui: ^UI,
	id: Id,
	options: Menu_Item,
	mnemonic := Key.None,
) -> (
	Result,
	bool,
) {
	menu_state := top_menu(ui)
	assert(menu_state != nil, "dui: menu_item outside a menu")
	if mnemonic != .None && !options.disabled && !options.unavailable {
		append(&menu_state.mnemonics, Menu_Mnemonic{id, mnemonic})
	}

	result := interact(ui, id)
	if !options.disabled {
		menu_hover(ui, menu_state, id, result)
	}
	if options.disabled || options.unavailable {
		return result, false
	}

	root := ui.menus[0]
	if root.press && let_go(ui, .Left) && pointer_over(ui, id) && ui.active != id {
		quick :=
			ui.time - root.opened_at < MENU_RELEASE_GRACE &&
			vlen(pointer_pos(ui) - root.press_pos) < 4
		result.clicked = !quick
	}

	if menu_state.mnemonic_pick == id {
		menu_state.mnemonic_pick = 0
		result.clicked = true
		result.by_key = true
	}
	if !result.clicked && menu_shortcut_pressed(ui, options.shortcut) {
		result.clicked = true
		result.by_key = true
	}
	if result.clicked {
		if !options.keep_open do ui.close_menus = true
		ui.dirty = true
		return result, true
	}

	return result, false
}

menu_item :: proc(
	ui: ^UI,
	label: string,
	options: Menu_Item = {},
	loc := #caller_location,
) -> bool {
	id := make_id(ui, loc, options.key)
	shown, mnemonic := menu_mnemonic(ui, label)
	if ui.native.menu != 0 {
		return menu_item_native(ui, id, shown, options)
	}

	result, clicked := menu_item_pick(ui, id, options, mnemonic)
	menu_item_node(ui, id, shown, options, result, false, false)
	menu_item_tip(ui, id, options)

	return clicked
}

@(private)
menu_item_tip :: proc(ui: ^UI, id: Id, options: Menu_Item) {
	if len(options.tip) > 0 {
		tooltip(ui, options.tip, {key = u64(id)})
	}
}

menu_item_begin :: proc(
	ui: ^UI,
	label: string,
	options: Menu_Item = {},
	loc := #caller_location,
) -> bool {
	id := make_id(ui, loc, options.key)
	shown, mnemonic := menu_mnemonic(ui, label)
	item := new(Menu_Item_Open, ui.temp)
	item^ = {
		id      = id,
		label   = shown,
		options = options,
		outer   = ui.menu_item,
	}
	ui.menu_item = item

	if ui.native.menu != 0 {
		item.native = true
		item.placed = true
		enter_node(
			ui,
			id,
			{position = .Absolute, width = fixed(0), height = fixed(0), clip = true},
			{.Hidden_A11y},
		)
		ui.inert += 1
		return menu_item_native(ui, id, shown, options)
	}

	result, clicked := menu_item_pick(ui, id, options, mnemonic)
	item.node = menu_item_open(ui, id, shown, options, result, false, false)

	return clicked
}

menu_item_text :: proc(ui: ^UI) {
	item := ui.menu_item
	assert(item != nil, "dui: menu_item_text outside menu_item_begin")
	menu_item_label(ui, item)
}

menu_item_end :: proc(ui: ^UI) {
	item := ui.menu_item
	assert(item != nil, "dui: menu_item_end without menu_item_begin")
	ui.menu_item = item.outer

	if item.native {
		invariant(ui.inert > 0, "dui: native menu item ends with nothing inert")
		ui.inert -= 1
		leave(ui)
		return
	}

	menu_item_close(ui, item)
	menu_item_tip(ui, item.id, item.options)
}

menu_check :: proc(
	ui: ^UI,
	label: string,
	value: ^bool,
	options: Menu_Item = {},
	loc := #caller_location,
) -> bool {
	check_options := options
	check_options.checked = value^
	if menu_item(ui, label, check_options, loc) {
		value^ = !value^
		return true
	}

	return false
}

// Separators wait for the next item, so leading, trailing and repeated ones drop out.
menu_separator :: proc(ui: ^UI, loc := #caller_location) {
	id := make_id(ui, loc)
	if ui.native.menu != 0 {
		native_add(ui, {kind = .Separator})
		return
	}

	menu_state := top_menu(ui)
	if menu_state.has_items do menu_state.separator = id
}

@(private)
menu_flush_separator :: proc(ui: ^UI, menu_state: ^Menu_State) {
	menu_state.has_items = true
	id := menu_state.separator
	if id == 0 do return

	menu_state.separator = 0
	style := menu_state.style
	if style.separator_before > 0 {
		enter_node(ui, sub_id(id, 2), {height = fixed(style.separator_before)})
		leave(ui)
	}

	thickness := style.separator_width
	if style.separator_px > 0 {
		thickness = pixels(ui, style.separator_px)
	}
	separator_box := Box {
		width  = grow(),
		height = fixed(thickness),
		fill   = style.separator,
		role   = .Separator,
	}
	add_node(ui, id, .Box, separator_box)

	separator := &ui.nodes[len(ui.nodes) - 1]
	separator.pad = {}

	enter_node(ui, sub_id(id, 1), {height = fixed(style.separator_after)})
	leave(ui)
}

menu_label :: proc(ui: ^UI, label: string, loc := #caller_location) {
	id := make_id(ui, loc)
	if ui.native.menu != 0 {
		native_add(ui, {kind = .Label, label = label})
		return
	}

	menu_state := top_menu(ui)
	style := menu_state.style
	menu_flush_separator(ui, menu_state)

	label_box := Box {
		padding = style.label_padding,
		text    = style.label,
	}
	enter_node(ui, id, label_box)
	text_idx := add_node(ui, sub_id(id, 1), .Text, {})
	set_text(ui, text_idx, label)
	leave(ui)
}

@(private)
submenu_end :: proc(
	ui: ^UI,
	label: string,
	options: Menu_Item,
	loc: runtime.Source_Code_Location,
	ok: bool,
) {
	if !ok do return

	if ui.native.menu != 0 {
		native_add(ui, {kind = .Submenu_End})
		return
	}

	invariant(len(ui.menus) >= 2, "dui: submenu ended without a parent menu")
	sub_menu := top_menu(ui)
	parent_menu := ui.menus[len(ui.menus) - 2]
	invariant(sub_menu.layer == sub_id(parent_menu.sub, SUBMENU_LAYER_TAG), "dui: ended submenu is not the one its parent has open")
	exit := menu_layer_end(ui, sub_menu)
	invariant(top_menu(ui) != nil && top_menu(ui).layer == parent_menu.layer, "dui: submenu end left the wrong menu on top")
	trigger_id := parent_menu.sub

	switch exit {
	case .None:
	case .Tab:
		ui.close_menus = true
		ui.dirty = true
	case .Close, .Left:
		parent_menu.sub = 0
		// A pointer resting on its item opens it again only once it moves.
		parent_menu.hover_id = 0
		layer_forget_restore(ui, sub_menu.layer)
		set_focus(ui, trigger_id, true)
		ui.dirty = true
	case .Right:
		ui.menu_right = true
	}
}

@(require_results, deferred_in_out = submenu_end)
submenu :: proc(ui: ^UI, label: string, options: Menu_Item = {}, loc := #caller_location) -> bool {
	shown, _ := menu_mnemonic(ui, label)
	if ui.native.menu != 0 {
		id := make_id(ui, loc, options.key)
		native_add(ui, {kind = .Submenu, id = id, label = shown, disabled = options.disabled})
		return true
	}

	parent_menu := top_menu(ui)
	assert(parent_menu != nil, "dui: submenu outside a menu")

	id := make_id(ui, loc, options.key)
	result := interact(ui, id)
	sub_menu := menu_state(ui, id)
	enter := false

	if !options.disabled {
		if result.hovered {
			parent_menu.triangle_from = pointer_pos(ui)
			parent_menu.triangle_time = ui.time
		}

		menu_hover(ui, parent_menu, id, result)
		if result.hovered && parent_menu.hover_id == id && parent_menu.sub != id {
			if ui.time >= parent_menu.hover_time + SUBMENU_DELAY {
				parent_menu.sub = id
				sub_menu.by_key = false
				ui.dirty = true
			} else {
				wake(ui, parent_menu.hover_time + SUBMENU_DELAY)
			}
		}

		if result.clicked && parent_menu.sub != id {
			parent_menu.sub = id
			parent_menu.hover_id = id
			sub_menu.by_key = result.by_key
			ui.dirty = true
		} else if result.clicked && result.by_key {
			enter = true
		}

		if result.focused && key_pressed(ui, key_mirrored(ui, .Right)) {
			enter = parent_menu.sub == id
			parent_menu.sub = id
			parent_menu.hover_id = id
			sub_menu.by_key = true
			ui.dirty = true
		}
	}

	layer_id := sub_id(id, SUBMENU_LAYER_TAG)
	open := parent_menu.sub == id
	if open && layer_dismissed(ui, layer_id) {
		parent_menu.sub = 0
		parent_menu.hover_id = 0
		open = false
	}

	menu_item_node(ui, id, shown, options, result, true, open)
	menu_item_tip(ui, id, options)
	if !open do return false

	panel := parent_menu.style.panel
	anchor := Anchor {
		to     = id,
		side   = .Right,
		align  = .Start,
		offset = parent_menu.style.submenu_offset,
		cross  = -(panel.padding.top + panel.border_width),
	}
	menu_layer_begin(
		ui,
		sub_menu,
		layer_id,
		anchor,
		false,
		0,
		parent_menu.style,
		parent_menu.placement,
	)
	if enter do ui.layers[len(ui.layers) - 1].autofocus = true

	menu_node := &ui.nodes[sub_menu.node]
	cloned := tclone(ui, shown)
	node_extra_mut(ui, menu_node).label = cloned
	menu_node.bits += {.Has_Label}
	node_a11y_mut(ui, menu_node).label = cloned

	return true
}

// Menus close when the window resizes or loses focus, or the content under them scrolls.
@(private)
dismiss_menus :: proc(ui: ^UI) {
	resized := ui.dismiss_size != {} && ui.dismiss_size != ui.size
	blurred := ui.dismiss_focused && !ui.window_focused
	ui.dismiss_size = ui.size
	ui.dismiss_focused = ui.window_focused

	scrolled := ui.pointer.wheel != {} && !inside_open_menu(ui)
	if !resized && !blurred && !scrolled do return

	for layer in ui.open_layers {
		if layer.menu do append(&ui.dismissed, layer.id)
	}
}

@(private)
menu_style :: proc(ui: ^UI, options: Menu) -> ^Menu_Style {
	if options.style != nil do return options.style

	return &ui.styles.menu
}

@(private)
find_node_back :: proc(ui: ^UI, id: Id) -> i32 {
	for node_idx := len(ui.nodes) - 1; node_idx >= 0; node_idx -= 1 {
		if ui.nodes[node_idx].id == id do return i32(node_idx)
	}

	return -1
}

@(private)
root_menu_end :: proc(ui: ^UI, menu_state: ^Menu_State) {
	exit := menu_layer_end(ui, menu_state)
	if exit == .Close || exit == .Tab || ui.close_menus {
		menu_state.open = false
		menu_state.sub = 0
		ui.dirty = true
	}

	if !ui.pointer.down[.Left] do menu_state.press = false
	menu_tab_out(ui, menu_state)

	ui.close_menus = false
	ui.menu_right = false
}

// Tab out of a menu moves on from the control that opened it, once the whole frame is known.
@(private)
menu_tab_out :: proc(ui: ^UI, menu_state: ^Menu_State) {
	if ui.menu_tab == 0 do return

	ui.menu_tab_from = ui.focus
	layer_state := peek_state(ui, sub_id(menu_state.layer, LAYER_TAG), Layer_State)
	if layer_state != nil {
		ui.menu_tab_from = layer_state.restore
	}

	ui.menu_tab_node = menu_state.node
	layer_forget_restore(ui, menu_state.layer)
}

@(private)
menu_tab_frame_end :: proc(ui: ^UI) {
	step := ui.menu_tab
	ui.menu_tab = 0
	if step == 0 do return

	from := ui.menu_tab_from
	kept := make([dynamic]Focus_Entry, 0, 16, ui.temp)
	for entry in tab_candidates(ui) {
		if !node_inside(ui, entry.node, ui.menu_tab_node) {
			append(&kept, entry)
		}
	}

	if len(kept) == 0 do return

	from_node_idx := -1
	for entry in ui.focus_order {
		if entry.id == from do from_node_idx = int(entry.node)
	}

	next_idx := len(kept) - 1
	if step > 0 do next_idx = 0

	for entry, entry_idx in kept {
		if step > 0 && int(entry.node) > from_node_idx {
			next_idx = entry_idx
			break
		}
		if step < 0 && int(entry.node) < from_node_idx {
			next_idx = entry_idx
		}
	}

	set_focus(ui, kept[next_idx].id, true)
}

@(private)
menu_end :: proc(
	ui: ^UI,
	trigger: Result,
	options: Menu,
	loc: runtime.Source_Code_Location,
	ok: bool,
) {
	if !ok do return

	root_menu_end(ui, top_menu(ui))
}

@(require_results, deferred_in_out = menu_end)
menu :: proc(ui: ^UI, trigger: Result, options: Menu = {}, loc := #caller_location) -> bool {
	id := options.id
	if id == 0 do id = make_id(ui, loc, options.key)

	menu_state := menu_state(ui, id)
	layer_id := sub_id(id, MENU_LAYER_TAG)

	pointer_press := trigger.pressed && ui.pointer.pressed[.Left] && ui.active == trigger.id
	pointer_release := trigger.clicked && ui.pointer.released[.Left]
	if pointer_press || (trigger.clicked && !pointer_release) {
		menu_state.open = !menu_state.open
		menu_state.by_key = trigger.by_key
		menu_state.sub = 0
		menu_state.at_point = false
		menu_state.to = 0
		menu_state.rect = {}
		menu_state.from_end = false
		menu_state.press = pointer_press && menu_state.open
		menu_state.opened_at = ui.time
		menu_state.press_pos = pointer_pos(ui)
		ui.dirty = true
	}

	if trigger.focused && !menu_state.open {
		down := key_pressed(ui, .Down)
		up := !down && key_pressed(ui, .Up)
		if down || up {
			menu_state.open = true
			menu_state.by_key = true
			menu_state.from_end = up
			menu_state.press = false
			ui.dirty = true
		}
	}

	if menu_state.open && layer_dismissed(ui, layer_id) {
		menu_state.open = false
		menu_state.sub = 0
	}

	anchor := Anchor {
		to     = trigger.id,
		side   = options.side,
		align  = options.align,
		offset = menu_style(ui, options).offset,
	}
	if options.anchor != 0 do anchor.to = options.anchor

	switch {
	case menu_state.at_point:
		anchor = {
			mode   = .Point,
			rect   = {menu_state.point.x, menu_state.point.y, 0, 0},
			side   = .Bottom,
			align  = .Start,
			offset = menu_style(ui, options).context_offset,
		}
	case menu_state.to != 0:
		anchor.to = menu_state.to
	case menu_state.rect != {}:
		anchor.to = 0
		anchor.rect = menu_state.rect
	}

	// Placed by another box, the menu is still its trigger's.
	opener := anchor.to
	if opener != 0 && opener == options.anchor && trigger.id != 0 {
		opener = trigger.id
	}

	if opener != 0 {
		trigger_idx := find_node_back(ui, opener)
		if trigger_idx >= 0 {
			a11y := node_a11y_mut(ui, &ui.nodes[trigger_idx])
			a11y.states += {.Has_Popup}
			if menu_state.open {
				a11y.states += {.Expanded}
			}
		}
	}

	if !menu_state.open do return false

	menu_layer_begin(
		ui,
		menu_state,
		layer_id,
		anchor,
		true,
		options.width,
		options.style,
		options.placement,
	)
	return true
}

@(private)
menu_show :: proc(ui: ^UI, id: Id) -> ^Menu_State {
	menu_state := menu_state(ui, id)
	if !menu_state.open {
		menu_state.by_key = false
		menu_state.sub = 0
	}

	menu_state.open = true
	menu_state.at_point = false
	menu_state.to = 0
	menu_state.rect = {}
	ui.dirty = true

	return menu_state
}

open_menu :: proc(ui: ^UI, id: Id, anchor: Id = 0) {
	menu_show(ui, id).to = anchor
}

open_menu_at :: proc(ui: ^UI, id: Id, point: Vec2) {
	menu_state := menu_show(ui, id)
	menu_state.at_point = true
	menu_state.point = point
}

open_menu_rect :: proc(ui: ^UI, id: Id, rect: Rect) {
	menu_show(ui, id).rect = rect
}

close_menu :: proc(ui: ^UI, id: Id) {
	menu_state := peek_state(ui, sub_id(id, MENU_TAG), Menu_State)
	if menu_state != nil && menu_state.open {
		menu_state.open = false
		menu_state.sub = 0
		ui.dirty = true
	}
}

toggle_menu :: proc(ui: ^UI, id: Id, anchor: Id = 0) {
	if menu_open(ui, id) {
		close_menu(ui, id)
	} else {
		open_menu(ui, id, anchor)
	}
}

menu_open :: proc(ui: ^UI, id: Id = 0) -> bool {
	if id != 0 {
		menu_state := peek_state(ui, sub_id(id, MENU_TAG), Menu_State)
		if menu_state != nil && menu_state.open {
			return true
		}
	}

	for layer in ui.open_layers {
		if layer.menu && (id == 0 || layer.anchor == id) {
			return true
		}
	}

	return false
}

menu_button :: proc(
	ui: ^UI,
	label: string,
	options: Button = {},
	loc := #caller_location,
) -> Result {
	button_options := options
	if button_options.icon_right == .None && button_options.size != .Icon {
		button_options.icon_right = .Chevron_Down
	}

	return button(ui, label, button_options, loc)
}

@(private)
context_menu_end :: proc(ui: ^UI, options: Menu, loc: runtime.Source_Code_Location, ok: bool) {
	if !ok do return

	if ui.native.menu != 0 {
		if ui.native.request {
			ui.native_request.items = ui.native_items[:]
		}

		ui.native = {}
		return
	}

	root_menu_end(ui, top_menu(ui))
}

@(require_results, deferred_in_out = context_menu_end)
context_menu :: proc(ui: ^UI, options: Menu = {}, loc := #caller_location) -> bool {
	target := ui.last_id
	id := options.id
	if id == 0 do id = make_id(ui, loc, options.key)

	menu_state := menu_state(ui, id)
	layer_id := sub_id(id, MENU_LAYER_TAG)

	last_node_valid := ui.last_node >= 0 && int(ui.last_node) < len(ui.nodes)
	if last_node_valid && ui.nodes[ui.last_node].id == target {
		ui.nodes[ui.last_node].flags += {.Context_Target, .Hit}
		if !options.disabled {
			node_a11y_mut(ui, &ui.nodes[ui.last_node]).states += {.Has_Menu}
		}
	}

	if options.disabled {
		menu_state.open = false
		menu_state.sub = 0
		return false
	}

	by_key := false
	if target != 0 && ui.focus == target {
		mac_key := ui.host.platform == .Mac && key_pressed(ui, .Enter, {.Ctrl})
		by_key = mac_key || key_pressed(ui, .F10, {.Shift}) || key_pressed(ui, .Menu)
	}
	by_a11y := target != 0 && ui.a11y_menu == target
	by_key = by_key || by_a11y

	if ui.host.native_menus {
		return native_menu_begin(ui, id, target, by_key)
	}

	if menu_state.open && layer_dismissed(ui, layer_id) {
		menu_state.open = false
		menu_state.sub = 0
	}

	if target != 0 && ui.right_target == target {
		menu_state.open = true
		menu_state.by_key = false
		menu_state.point = pointer_pos(ui)
		menu_state.sub = 0
		ui.dirty = true
	}

	if by_key {
		menu_state.open = true
		menu_state.by_key = true
		menu_state.point = rect_center(rect_of(ui, target))
		ui.dirty = true
	}

	if !menu_state.open do return false

	anchor := Anchor {
		mode   = .Point,
		rect   = {menu_state.point.x, menu_state.point.y, 0, 0},
		side   = .Bottom,
		align  = .Start,
		offset = menu_style(ui, options).context_offset,
	}
	menu_layer_begin(
		ui,
		menu_state,
		layer_id,
		anchor,
		true,
		options.width,
		options.style,
		options.placement,
	)
	return true
}

Menubar_State :: struct {
	open:        Id,
	by_key:      bool,
	triggers:    [dynamic]Id,
	current:     [dynamic]Id,
	move:        int,
	from:        Id,
	group:       Id,
	style:       ^Menubar_Style,
	outside:     Id,
	focus_first: bool,
	open_first:  bool,
	auto_hide:   bool,
	shown:       bool,
	hidden_now:  bool,
	// The bar this one is in, as in a menu item.
	around:      ^Menubar_State,
}

@(private)
menubar_destroy :: proc(ui: ^UI, data: rawptr) {
	menubar_state := (^Menubar_State)(data)
	delete(menubar_state.triggers)
	delete(menubar_state.current)
}

@(private)
menubar_end_proc :: proc(
	ui: ^UI,
	box: Box,
	style: ^Menubar_Style,
	auto_hide: bool,
	loc: runtime.Source_Code_Location,
) {
	bar := ui.menubar
	if bar.open == 0 &&
	   ui.focus != 0 &&
	   is_inside(ui, ui.focus, bar.group) &&
	   key_pressed(ui, .Escape) {
		set_focus(ui, bar.outside, true)
		bar.shown = false
	}

	roving_end(ui, bar.group, {horizontal = true, loop = true, home_end = true, typeahead = true})

	if bar.move != 0 && len(bar.current) > 0 {
		from_idx := 0
		for trigger, trigger_idx in bar.current {
			if trigger == bar.from do from_idx = trigger_idx
		}

		next_idx := (from_idx + bar.move + len(bar.current)) % len(bar.current)
		bar.open = bar.current[next_idx]
		bar.by_key = true
		set_focus(ui, bar.open, true)
		ui.dirty = true
	}

	if bar.focus_first && len(bar.current) > 0 {
		set_focus(ui, bar.current[0], true)
	}
	if bar.open_first && len(bar.current) > 0 && !bar.hidden_now {
		bar.open = bar.current[0]
		bar.by_key = true
		bar.open_first = false
		set_focus(ui, bar.open, true)
		ui.dirty = true
	}

	if bar.hidden_now {
		invariant(ui.inert > 0, "dui: hidden menubar ends with nothing inert")
		ui.inert -= 1
	}

	bar.focus_first = false
	bar.move = 0
	clear(&bar.triggers)
	append(&bar.triggers, ..bar.current[:])

	leave(ui)
	ui.menubar = bar.around
}

@(require_results, deferred_in = menubar_end_proc)
// auto_hide: on Windows and Linux the bar stays hidden until Alt, F10 or an Alt+letter
// mnemonic shows it with a menu open, and hides again when the menu closes.
menubar :: proc(
	ui: ^UI,
	box: Box = {},
	style: ^Menubar_Style = nil,
	auto_hide := false,
	loc := #caller_location,
) -> bool {
	style := style
	if style == nil {
		style = &ui.styles.menubar
	}

	id := make_id(ui, loc, box.key)
	bar, _ := get_state(ui, sub_id(id, 0xba2), Menubar_State, menubar_destroy)

	clear(&bar.current)
	bar.group = id
	bar.style = style
	bar.around = ui.menubar
	ui.menubar = bar

	surface := style.bar
	bar_box := box
	bar_box.dir = .Row
	if bar_box.gap == 0 {
		bar_box.gap = style.gap
	}
	if bar_box.padding == {} {
		bar_box.padding = surface.padding
	}

	if bar_box.fill.a == 0 do bar_box.fill = surface.fill
	if bar_box.border.a == 0 do bar_box.border = surface.border
	if bar_box.border_width == 0 do bar_box.border_width = surface.border_width
	if bar_box.radius == 0 do bar_box.radius = surface.radius
	if bar_box.shadow == {} do bar_box.shadow = surface.shadow

	bar_box.role = .Menu_Bar
	bar_box.align = .Center

	if ui.focus != 0 && !is_inside(ui, ui.focus, id) {
		bar.outside = ui.focus
	}

	bar.auto_hide = auto_hide && ui.host.platform != .Mac
	if bar.auto_hide && bar.shown && bar.open == 0 && !is_inside(ui, ui.focus, id) {
		bar.shown = false
	}
	if bar.auto_hide && !inside_layer(ui) && (key_pressed(ui, .F10) || key_pressed(ui, .Alt)) {
		bar.shown = !bar.shown
		if bar.shown {
			bar.open_first = true
		} else {
			bar.open = 0
			set_focus(ui, bar.outside, true)
		}
		ui.dirty = true
	} else if ui.host.platform == .Windows &&
	   !inside_layer(ui) &&
	   (key_pressed(ui, .F10) || key_pressed(ui, .Alt)) {
		if is_inside(ui, ui.focus, id) {
			set_focus(ui, bar.outside, true)
		} else {
			bar.focus_first = true
		}
	}

	bar.hidden_now = bar.auto_hide && !bar.shown
	if bar.hidden_now {
		bar_box.height = fixed(0)
		bar_box.padding = {}
		bar_box.border_width = 0
		bar_box.shadow = {}
		bar_box.clip = true
		ui.inert += 1
	}

	enter_node(ui, id, bar_box)
	roving_begin(ui, id)
	return true
}

@(private)
menubar_menu_end :: proc(
	ui: ^UI,
	label: string,
	options: Menu,
	loc: runtime.Source_Code_Location,
	ok: bool,
) {
	if !ok do return

	if ui.native.keys {
		ui.native = {}
		return
	}

	bar := ui.menubar
	menu_state := top_menu(ui)
	exit := menu_layer_end(ui, menu_state)
	trigger_id := bar.open

	if exit == .Close || exit == .Tab || ui.close_menus {
		bar.open = 0
		ui.dirty = true
		if exit == .Close {
			back := trigger_id
			if (ui.host.platform == .Mac || bar.auto_hide) && bar.outside != 0 {
				back = bar.outside
			}
			if bar.auto_hide do bar.shown = false

			layer_forget_restore(ui, menu_state.layer)
			set_focus(ui, back, true)
		}

		menu_tab_out(ui, menu_state)
	} else if exit == .Left {
		bar.move = -1
		bar.from = trigger_id
		layer_forget_restore(ui, menu_state.layer)
	} else if exit == .Right || ui.menu_right {
		bar.move = 1
		bar.from = trigger_id
		layer_forget_restore(ui, menu_state.layer)
	}

	ui.close_menus = false
	ui.menu_right = false
}

@(require_results, deferred_in_out = menubar_menu_end)
menubar_menu :: proc(ui: ^UI, label: string, options: Menu = {}, loc := #caller_location) -> bool {
	bar := ui.menubar
	assert(bar != nil, "dui: menubar_menu outside a menubar")

	style := bar.style
	id := make_id(ui, loc, options.key)
	if !options.disabled do append(&bar.current, id)

	shown, mnemonic := menu_mnemonic(ui, label)
	if ui.host.platform != .Mac &&
	   mnemonic != .None &&
	   !options.disabled &&
	   key_pressed(ui, mnemonic, {.Alt}) {
		bar.open = id
		bar.by_key = true
		bar.shown = true
		set_focus(ui, id, true)
		ui.dirty = true
	}

	if options.disabled && bar.open == id {
		bar.open = 0
	}

	result := interact(ui, id)
	if result.clicked && !options.disabled {
		if bar.open == id {
			bar.open = 0
		} else {
			bar.open = id
		}
		bar.by_key = result.by_key
		ui.dirty = true
	}

	if result.hovered &&
	   pointer_moved(ui) &&
	   bar.open != 0 &&
	   bar.open != id &&
	   !options.disabled {
		bar.open = id
		bar.by_key = false
		set_focus(ui, id, false)
		ui.dirty = true
	}

	if result.focused && bar.open == 0 && !options.disabled {
		down := key_pressed(ui, .Down)
		up := !down && key_pressed(ui, .Up)
		if down || up {
			bar.open = id
			bar.by_key = true
			menu_state(ui, id).from_end = up
			ui.dirty = true
		}
	}

	layer_id := sub_id(id, MENU_LAYER_TAG)
	if bar.open == id && layer_dismissed(ui, layer_id) {
		bar.open = 0
	}

	open := bar.open == id

	fill: Color
	if open do fill = style.open

	trigger_idx := enter_node(
		ui,
		id,
		{
			padding = style.trigger_padding,
			radius = style.trigger_radius,
			clickable = true,
			focusable = true,
			disabled = options.disabled,
			role = .Menu_Item,
			label = shown,
			fill = fill,
			hover = {fill = style.hover},
			text = style.trigger_text,
		},
		{.Roving_Item},
	)

	trigger_a11y := node_a11y_mut(ui, &ui.nodes[trigger_idx])
	trigger_a11y.states += {.Has_Popup}
	if open do trigger_a11y.states += {.Expanded}

	add_label_text(ui, sub_id(id, 1), shown)
	leave(ui)

	if !open {
		if menu_shortcut_pending(ui) {
			ui.native = {
				menu = id,
				keys = true,
			}
			return true
		}

		return false
	}

	menu_state := menu_state(ui, id)
	menu_state.by_key = bar.by_key
	menu_state.press = false

	anchor := Anchor {
		to     = id,
		side   = .Bottom,
		align  = .Start,
		offset = menu_style(ui, options).offset,
	}
	menu_layer_begin(
		ui,
		menu_state,
		layer_id,
		anchor,
		true,
		options.width,
		options.style,
		options.placement,
	)
	return true
}

@(private)
SHORTCUT_KEY_GLYPHS := [?][2]string {
	{"return", "⏎"},
	{"enter", "⏎"},
	{"delete", "⌫"},
	{"backspace", "⌫"},
	{"forwarddelete", "⌦"},
	{"left", "←"},
	{"right", "→"},
	{"up", "↑"},
	{"down", "↓"},
	{"escape", "⎋"},
	{"esc", "⎋"},
	{"tab", "⇥"},
	{"home", "↖"},
	{"end", "↘"},
	{"pageup", "⇞"},
	{"pagedown", "⇟"},
	{"space", "Space"},
}

// A shortcut as macOS menus show it: modifiers in Control, Option, Shift, Command order, then
// the key, with glyphs for named keys. Elsewhere see shortcut_words.
shortcut_glyphs :: proc(ui: ^UI, shortcut: string) -> string {
	if ui.host.platform != .Mac do return shortcut_words(ui, shortcut)

	mods, rest := glyph_mods(shortcut)
	if rest == "" do return shortcut

	key := rest
	lower := strings.to_lower(rest, ui.temp)
	for pair in SHORTCUT_KEY_GLYPHS {
		if lower == pair[0] do key = pair[1]
	}

	builder := strings.builder_make(ui.temp)
	if .Ctrl in mods do strings.write_string(&builder, "⌃")
	if .Alt in mods do strings.write_string(&builder, "⌥")
	if .Shift in mods do strings.write_string(&builder, "⇧")
	if .Cmd in mods do strings.write_string(&builder, "⌘")
	strings.write_string(&builder, key)

	return strings.to_string(builder)
}

// A shortcut written with macOS glyphs as Windows and Linux menus show it: Ctrl, Alt, Shift, then
// the key's name, with ⌘ read as Ctrl as parse_shortcut matches it. Other text stays as written.
@(private)
shortcut_words :: proc(ui: ^UI, shortcut: string) -> string {
	mods, rest := glyph_mods(shortcut)
	if rest == "" do return shortcut

	key := rest
	lower := strings.to_lower(rest, ui.temp)
	for pair in SHORTCUT_KEY_WORDS {
		if lower == pair[0] do key = pair[1]
	}
	if mods == {} && key == rest do return shortcut
	if len(key) == 1 do key = strings.to_upper(key, ui.temp)

	builder := strings.builder_make(ui.temp)
	if mods & {.Ctrl, .Cmd} != {} do strings.write_string(&builder, "Ctrl+")
	if .Alt in mods do strings.write_string(&builder, "Alt+")
	if .Shift in mods do strings.write_string(&builder, "Shift+")
	strings.write_string(&builder, key)
	return strings.to_string(builder)
}

// Key glyphs and the names parse_shortcut reads (Delete is Backspace there, as on a Mac), by the
// words Windows and Linux menus show.
@(private)
SHORTCUT_KEY_WORDS := [?][2]string {
	{"⏎", "Enter"},
	{"return", "Enter"},
	{"enter", "Enter"},
	{"⌫", "Backspace"},
	{"delete", "Backspace"},
	{"backspace", "Backspace"},
	{"⌦", "Delete"},
	{"forwarddelete", "Delete"},
	{"←", "Left"},
	{"left", "Left"},
	{"→", "Right"},
	{"right", "Right"},
	{"↑", "Up"},
	{"up", "Up"},
	{"↓", "Down"},
	{"down", "Down"},
	{"⎋", "Esc"},
	{"esc", "Esc"},
	{"escape", "Esc"},
	{"⇥", "Tab"},
	{"tab", "Tab"},
	{"↖", "Home"},
	{"home", "Home"},
	{"↘", "End"},
	{"end", "End"},
	{"⇞", "Page Up"},
	{"pageup", "Page Up"},
	{"⇟", "Page Down"},
	{"pagedown", "Page Down"},
	{"space", "Space"},
}

@(private)
glyph_mods :: proc(shortcut: string) -> (mods: Mods, rest: string) {
	rest = shortcut
	for len(rest) > 0 {
		switch {
		case strings.has_prefix(rest, "⌘"):
			mods += {.Cmd}
			rest = rest[len("⌘"):]
		case strings.has_prefix(rest, "⇧"):
			mods += {.Shift}
			rest = rest[len("⇧"):]
		case strings.has_prefix(rest, "⌥"):
			mods += {.Alt}
			rest = rest[len("⌥"):]
		case strings.has_prefix(rest, "⌃"):
			mods += {.Ctrl}
			rest = rest[len("⌃"):]
		case:
			return
		}
	}
	return
}

// A key press with a modifier or a function key that no widget took yet.
@(private)
menu_shortcut_pending :: proc(ui: ^UI) -> bool {
	for event in ui.events {
		if event.kind != .Key || event.handled {
			continue
		}

		if event.mods - {.Shift} != {} || event.key == .F10 {
			return true
		}
	}

	return false
}

// Consumes a pending key press matching shortcut ("⌘N", "⇧⌘Z", "Ctrl+S", "F5"); ⌘ is Ctrl on
// Windows and Linux. While a text field has focus its editing keys stay with it, as the Edit menu sends them to it.
@(private)
menu_shortcut_pressed :: proc(ui: ^UI, shortcut: string) -> bool {
	mods, key, ok := parse_shortcut(shortcut, primary_mod(ui))
	if !ok do return false

	if mods - {.Shift} == {} && key not_in (bit_set[Key]{.F2, .F6, .F10}) {
		return false
	}

	if ui.app_menu.edit.text && mods - {.Shift} == {primary_mod(ui)} {
		#partial switch key {
		case .A, .C, .V, .X, .Z:
			return false
		}
	}

	return key_pressed(ui, key, mods)
}

@(private)
parse_shortcut :: proc(shortcut: string, primary := Mod.Cmd) -> (mods: Mods, key: Key, ok: bool) {
	rest := shortcut
	loop: for len(rest) > 0 {
		lower := strings.to_lower(rest, context.temp_allocator)
		switch {
		case strings.has_prefix(rest, "⌘"):
			mods += {primary}
			rest = rest[len("⌘"):]
		case strings.has_prefix(rest, "⇧"):
			mods += {.Shift}
			rest = rest[len("⇧"):]
		case strings.has_prefix(rest, "⌥"):
			mods += {.Alt}
			rest = rest[len("⌥"):]
		case strings.has_prefix(rest, "⌃"):
			mods += {.Ctrl}
			rest = rest[len("⌃"):]
		case strings.has_prefix(lower, "cmd+"):
			mods += {.Cmd}
			rest = rest[4:]
		case strings.has_prefix(lower, "ctrl+"):
			mods += {.Ctrl}
			rest = rest[5:]
		case strings.has_prefix(lower, "alt+"), strings.has_prefix(lower, "opt+"):
			mods += {.Alt}
			rest = rest[4:]
		case strings.has_prefix(lower, "shift+"):
			mods += {.Shift}
			rest = rest[6:]
		case:
			break loop
		}
	}

	lower := strings.to_lower(rest, context.temp_allocator)
	switch lower {
	case "":
		return mods, key, false
	case "return", "enter", "⏎":
		key = .Enter
	case "space":
		key = .Space
	case "tab", "⇥":
		key = .Tab
	case "esc", "escape", "⎋":
		key = .Escape
	case "delete", "backspace", "⌫":
		key = .Backspace
	case "forwarddelete", "⌦":
		key = .Delete
	case "left", "←":
		key = .Left
	case "right", "→":
		key = .Right
	case "up", "↑":
		key = .Up
	case "down", "↓":
		key = .Down
	case "home":
		key = .Home
	case "end":
		key = .End
	case "pageup":
		key = .Page_Up
	case "pagedown":
		key = .Page_Down
	case "f10":
		key = .F10
	case ",":
		key = .Comma
	case ".":
		key = .Period
	case "/":
		key = .Slash
	case "-":
		key = .Minus
	case "=":
		key = .Equals
	case:
		if len(lower) != 1 do return mods, key, false

		switch char := lower[0]; char {
		case 'a' ..= 'z':
			key = Key(int(Key.A) + int(char - 'a'))
		case '0' ..= '9':
			key = Key(int(Key.N0) + int(char - '0'))
		case:
			return mods, key, false
		}
	}

	return mods, key, true
}
