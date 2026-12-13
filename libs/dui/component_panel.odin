package dui

import "base:runtime"

Floating_Panel :: struct {
	title: string,
	// Where the panel first opens, in window points; zero puts it in the bottom right corner.
	at:    Vec2,
	width: Size,
	key:   u64,
}

@(private)
Floating_Panel_State :: struct {
	pos:      Vec2,
	grab:     Vec2,
	dragging: bool,
}

@(private = "file")
PANEL_TITLE_H :: 32

@(private = "file")
PANEL_WIDTH :: 240

@(private)
floating_panel_end :: proc(
	ui: ^UI,
	options: Floating_Panel,
	loc: runtime.Source_Code_Location,
	ok: bool,
) {
	if !ok do return

	leave(ui)
	layer_end(ui)
}

// A non-modal panel over the window, dragged by its title bar. The title bar never leaves the window.
@(require_results, deferred_in_out = floating_panel_end)
floating_panel :: proc(ui: ^UI, options: Floating_Panel, loc := #caller_location) -> bool {
	id := make_id(ui, loc, options.key)
	panel_state, fresh := get_state(ui, sub_id(id, 0xf1), Floating_Panel_State)
	if fresh {
		panel_state.pos = options.at
		if options.at == {} {
			panel_state.pos = {ui.size.x - 260, ui.size.y - 140}
		}
	}

	title_id := sub_id(id, 1)
	title := interact(ui, title_id)
	if ui.active == title_id && ui.pointer.down[.Left] {
		if !panel_state.dragging {
			panel_state.dragging = true
			panel_state.grab = pointer_pos(ui) - panel_state.pos
		}
		panel_state.pos = pointer_pos(ui) - panel_state.grab
	} else {
		panel_state.dragging = false
	}
	_ = title

	panel_width := rect_of(ui, id).w
	if panel_width <= 0 do panel_width = PANEL_WIDTH

	margin: f32 = LAYER_MARGIN
	panel_state.pos.x = clamp(
		panel_state.pos.x,
		margin,
		max(margin, ui.size.x - margin - panel_width),
	)
	panel_state.pos.y = clamp(
		panel_state.pos.y,
		margin,
		max(margin, ui.size.y - margin - PANEL_TITLE_H),
	)

	width := options.width
	if width == {} do width = fixed(PANEL_WIDTH)

	style := &ui.styles.dialog
	panel := surface_layer_box(style.panel, width, .Dialog, options.title)
	panel.padding = {}
	panel.clip = true
	layer_begin(
		ui,
		id,
		{
			anchor = {
				mode = .Point,
				rect = {panel_state.pos.x, panel_state.pos.y, 0, 0},
				side = .Bottom,
				align = .Start,
				placement = .Shift,
			},
			keep_focus = true,
			box = panel,
		},
	)

	cursor: Cursor = .Grab
	if panel_state.dragging do cursor = .Grabbing

	enter_node(
		ui,
		title_id,
		{
			dir = .Row,
			align = .Center,
			width = grow(),
			height = fixed(PANEL_TITLE_H),
			padding = {12, 0, 12, 0},
			fill = ui.styles.listbox.option.hover,
			clickable = true,
			cursor = cursor,
		},
	)

	heading_id := sub_id(id, 2)
	heading_idx := add_node(ui, heading_id, .Text, {text = {weight = .Bold}, role = .Heading})
	set_text(ui, heading_idx, options.title)
	node_a11y_mut(ui, &ui.nodes[heading_idx]).place.level = 2
	ui.nodes[heading_idx].bits -= {.Wrap}
	leave(ui)

	enter_node(ui, sub_id(id, 3), {width = grow(), padding = all(12), gap = 8})

	return true
}
