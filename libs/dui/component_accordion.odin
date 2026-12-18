package dui

import "base:runtime"

// Which of the first 64 items are open; dui keeps the rest.
Accordion_Set :: bit_set[0 ..< 64;u64]

Accordion :: struct {
	label:    string,
	multiple: bool,
	width:    Size,
	key:      u64,
	style:    ^Disclosure_Style,
}

Accordion_Item :: struct {
	disabled: bool,
	key:      u64,
}

// The open items past the set's reach.
@(private)
Accordion_State :: struct {
	open: [dynamic]int,
}

@(private)
Accordion_Open :: struct {
	id:      Id,
	open:    ^Accordion_Set,
	state:   ^Accordion_State,
	options: Accordion,
	style:   ^Disclosure_Style,
	parent:  ^Accordion_Open,
	count:   int,
	inert:   bool,
	headers: [dynamic]Id,
}

@(private)
accordion_end :: proc(
	ui: ^UI,
	open: ^Accordion_Set,
	options: Accordion,
	loc: runtime.Source_Code_Location,
) {
	open_accordion := ui.accordion
	focused_idx := -1
	for header, i in open_accordion.headers {
		if header == ui.focus do focused_idx = i
	}

	if focused_idx >= 0 {
		target_idx := focused_idx
		if key_pressed(ui, .Down) {
			target_idx = min(focused_idx + 1, len(open_accordion.headers) - 1)
		}
		if key_pressed(ui, .Up) {
			target_idx = max(focused_idx - 1, 0)
		}
		if key_pressed(ui, .Home) do target_idx = 0
		if key_pressed(ui, .End) {
			target_idx = len(open_accordion.headers) - 1
		}
		if target_idx != focused_idx {
			set_focus(ui, open_accordion.headers[target_idx], true)
		}
	}

	ui.accordion = open_accordion.parent
	leave(ui)
}

// Headers are Tab stops; Up, Down, Home and End move between the enabled ones.
@(require_results, deferred_in = accordion_end)
accordion :: proc(
	ui: ^UI,
	open: ^Accordion_Set,
	options: Accordion = {},
	loc := #caller_location,
) -> bool {
	id := make_id(ui, loc, options.key)
	width := options.width
	if width == {} do width = grow()

	style := options.style
	if style == nil do style = &ui.styles.disclosure

	enter_node(ui, id, {width = width, role = .Group, label = options.label})

	state, fresh := get_state(ui, sub_id(id, 0xacc), Accordion_State, accordion_destroy)
	if fresh do state.open = make([dynamic]int, ui.allocator)

	open_accordion := new(Accordion_Open, ui.temp)
	open_accordion^ = {
		id      = id,
		open    = open,
		state   = state,
		options = options,
		style   = style,
		parent  = ui.accordion,
		headers = make([dynamic]Id, 0, 8, ui.temp),
	}
	ui.accordion = open_accordion

	return true
}

@(private)
accordion_destroy :: proc(ui: ^UI, data: rawptr) {
	accordion_state := (^Accordion_State)(data)
	delete(accordion_state.open)
}

@(private)
accordion_is_open :: proc(open_accordion: ^Accordion_Open, index: int) -> bool {
	if index < 64 do return index in open_accordion.open^

	for open_index in open_accordion.state.open {
		if open_index == index do return true
	}
	return false
}

@(private)
accordion_set_open :: proc(open_accordion: ^Accordion_Open, index: int, is_open: bool) {
	if is_open && !open_accordion.options.multiple {
		open_accordion.open^ = {}
		clear(&open_accordion.state.open)
	}

	if index < 64 {
		if is_open {
			open_accordion.open^ += {index}
		} else {
			open_accordion.open^ -= {index}
		}
		return
	}

	for open_index, i in open_accordion.state.open {
		if open_index != index do continue

		unordered_remove(&open_accordion.state.open, i)
		break
	}
	if is_open do append(&open_accordion.state.open, index)
}

@(private)
accordion_item_end :: proc(
	ui: ^UI,
	title: string,
	options: Accordion_Item,
	loc: runtime.Source_Code_Location,
	ok: bool,
) {
	open_accordion := ui.accordion
	if ok {
		if open_accordion.inert {
			invariant(ui.inert > 0, "dui: accordion item ends with nothing inert")
			ui.inert -= 1
		}
		leave(ui)
	}
	leave(ui)
}

@(require_results, deferred_in_out = accordion_item_end)
accordion_item :: proc(
	ui: ^UI,
	title: string,
	options: Accordion_Item = {},
	loc := #caller_location,
) -> bool {
	open_accordion := ui.accordion
	assert(open_accordion != nil, "accordion_item must be inside accordion")
	style := open_accordion.style
	index := open_accordion.count
	open_accordion.count += 1

	id := sub_id(open_accordion.id, u64(index) + 100)
	if options.key != 0 {
		id = sub_id(open_accordion.id, options.key)
	}

	enter_node(ui, sub_id(id, 0xacc), {width = grow()})
	if index > 0 {
		add_node(
			ui,
			sub_id(id, 4),
			.Box,
			{width = grow(), height = fixed(1), fill = ui.styles.divider.color},
		)
	}

	header_id := sub_id(id, 1)
	result := interact(ui, header_id)
	is_open := accordion_is_open(open_accordion, index)
	if result.clicked && !options.disabled {
		is_open = !is_open
		accordion_set_open(open_accordion, index, is_open)
		invariant(
			accordion_is_open(open_accordion, index) == is_open,
			"dui: accordion item didn't take the open state it was toggled to",
		)
		ui.dirty = true
	}

	if !options.disabled do append(&open_accordion.headers, header_id)

	header_idx := enter_node(
		ui,
		header_id,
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
			disabled_look = ui.styles.button.disabled,
			role = .Button,
			hover = {fill = style.hover},
			cursor = .Pointer,
		},
	)

	chevron := Icon.Chevron_Right
	if is_open {
		node_a11y_mut(ui, &ui.nodes[header_idx]).states += {.Expanded}
		chevron = .Chevron_Down
	} else {
		node_a11y_mut(ui, &ui.nodes[header_idx]).states += {.Collapsed}
	}
	icon_child(ui, header_id, 2, chevron, style.chevron_size, style.chevron)

	title_idx := add_node(ui, sub_id(header_id, 3), .Text, {text = style.title})
	set_text(ui, title_idx, title)
	leave(ui)

	amount := presence_value(ui, sub_id(id, 0xd16), is_open)
	if !is_open && amount <= 0 do return false

	body := Box {
		width = grow(),
		padding = style.body_padding,
		gap = style.body_gap,
		clip = true,
		transition = {properties = {.Size}},
	}
	if amount < 1 {
		body.opacity = max(amount, MIN_OPACITY)
	}

	open_accordion.inert = !is_open
	if !is_open {
		body.height = fixed(0)
		ui.inert += 1
	}

	enter_node(ui, sub_id(id, 2), body)

	return true
}
