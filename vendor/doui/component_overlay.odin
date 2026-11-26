package doui

import "base:runtime"

Layer_Options :: struct {
	anchor:      Anchor,
	modal:       bool,
	dismissable: bool,
	menu:        bool,
	autofocus:   bool,
	passthrough: bool,
	keep_focus:  bool,
	box:         Box,
	extra:       Node_Flags,
	closing:     bool,
	enter:       bool,
}

Layer_State :: struct {
	restore: Id,
}

LAYER_TAG :: 0x1a7e
LAYER_ENTER_SLIDE :: 4

@(private)
layer_state_destroy :: proc(ui: ^Context, data: rawptr) {
	layer_state := (^Layer_State)(data)
	if layer_state.restore == 0 do return

	for entry in ui.focus_order {
		if entry.id == layer_state.restore {
			ui.focus_restore = layer_state.restore
			return
		}
	}
}

layer_dismissed :: proc(ui: ^Context, id: Id) -> bool {
	for dismissed_id in ui.dismissed {
		if dismissed_id == id {
			return true
		}
	}
	return false
}

layer_begin :: proc(ui: ^Context, id: Id, options: Layer_Options) -> i32 {
	options := options
	fresh := false
	if options.closing {
		options.modal = false
		options.dismissable = false
		options.autofocus = false
		options.passthrough = true
		options.extra += {.Inert, .Hidden_A11y}
	} else {
		layer_state: ^Layer_State
		layer_state, fresh = get_state(ui, sub_id(id, LAYER_TAG), Layer_State, layer_state_destroy)
		if fresh && !options.keep_focus {
			layer_state.restore = ui.focus
		}

		if options.enter {
			amount := presence_value(ui, sub_id(id, 0xe7e2), true)
			kept := transition_properties(options.box.transition) - {.Opacity}
			options.box.transition.properties = kept
			options.box.transition.off = kept == {}
			if amount < 1 {
				options.box.opacity = max(amount, MIN_OPACITY)
				options.anchor.offset -= LAYER_ENTER_SLIDE * (1 - amount)
			}
		}
	}

	if options.modal {
		append(&ui.traps, id)
	}

	flags: Node_Flags = {.Layer} + options.extra
	if !options.passthrough {
		flags += {.Hit}
	}
	if options.modal {
		flags += {.Modal}
	}
	if options.keep_focus {
		flags += {.No_Blur}
	}

	layer_idx := enter_node(ui, id, options.box, flags)
	if options.closing {
		ui.inert += 1
	}

	ui.layer_order += 1
	layer := Layer {
		node        = layer_idx,
		id          = id,
		anchor      = options.anchor,
		modal       = options.modal,
		dismissable = options.dismissable,
		menu        = options.menu,
		autofocus   = fresh && options.autofocus,
		keep_focus  = options.keep_focus,
		order       = ui.layer_order,
	}
	append(&ui.layers, layer)

	if options.modal {
		ui.nodes[layer_idx].a11y.states += {.Modal}
	}
	return layer_idx
}

layer_end :: proc(ui: ^Context) {
	layer_idx := ui.stack[len(ui.stack) - 1]
	if .Modal in ui.nodes[layer_idx].flags && len(ui.traps) > 0 {
		pop(&ui.traps)
	}
	if .Inert in ui.nodes[layer_idx].flags {
		ui.inert -= 1
	}
	leave(ui)
}

@(private)
layer_close :: proc(ui: ^Context, options: Layer_Options, key: u64, loc: runtime.Source_Code_Location, ok: bool) {
	if ok {
		layer_end(ui)
	}
}

@(require_results, deferred_in_out = layer_close)
layer :: proc(ui: ^Context, options: Layer_Options, key: u64 = 0, loc := #caller_location) -> bool {
	layer_begin(ui, make_id(ui, loc, key), options)
	return true
}

layer_forget_restore :: proc(ui: ^Context, id: Id) {
	layer_state := peek_state(ui, sub_id(id, LAYER_TAG), Layer_State)
	if layer_state != nil {
		layer_state.restore = 0
	}
}

layer_takes_keys :: proc(ui: ^Context) -> bool {
	if ui.focus != 0 {
		return true
	}
	for layer in ui.open_layers {
		if !layer.keep_focus {
			return true
		}
	}
	return false
}

layer_takes_pointer :: proc(ui: ^Context) -> bool {
	if len(ui.chain) > 0 {
		return true
	}
	for layer in ui.open_layers {
		if !layer.keep_focus {
			return true
		}
	}
	return false
}

@(private)
layer_escape :: proc(ui: ^Context, id: Id) -> bool {
	return key_pressed(ui, .Escape)
}

dismiss_outside :: proc(ui: ^Context) {
	for layer in ui.open_layers {
		if !layer.dismissable do continue
		if is_hovered(ui, layer.id) do continue
		if layer.anchor != 0 && is_hovered(ui, layer.anchor) do continue

		append(&ui.dismissed, layer.id)
		if layer.menu {
			ui.menu_mode = true
		}
	}
}

Popover :: struct {
	side:       Side,
	align:      Align,
	width:      Size,
	anchor:     Id,
	label:      string,
	modal:      bool,
	keep_focus: bool,
	placement:  Placement,
	style:      ^Popover_Style,
}

@(private)
surface_layer_box :: proc(surface: Surface, width: Size, role: Role, label: string) -> Box {
	box := Box {
		width = width,
		role  = role,
		label = label,
	}
	surface_box(&box, surface)
	return box
}

@(private)
popover_end :: proc(ui: ^Context, open: ^bool, options: Popover, loc: runtime.Source_Code_Location, ok: bool) {
	if !ok do return

	id := ui.nodes[ui.stack[len(ui.stack) - 1]].id
	if !options.keep_focus && layer_escape(ui, id) {
		open^ = false
		ui.dirty = true
	}
	layer_end(ui)
}

@(require_results, deferred_in_out = popover_end)
popover :: proc(ui: ^Context, open: ^bool, options: Popover = {}, loc := #caller_location) -> bool {
	id := make_id(ui, loc)

	anchor := ui.last_id
	if options.anchor != 0 {
		anchor = options.anchor
	}

	if open^ && layer_dismissed(ui, id) {
		open^ = false
		ui.dirty = true
	}

	shown := presence_value(ui, id, open^)
	if !open^ && shown <= 0 {
		return false
	}

	width := options.width
	if width == {} {
		width = fit()
	}

	style := options.style
	if style == nil {
		style = &ui.styles.popover
	}

	popover := surface_layer_box(style.surface, width, .Popover, options.label)
	popover.gap = style.gap
	popover.opacity = max(shown, 0.01)

	placement := options.placement
	if placement == .Default {
		placement = style.placement
	}

	layer_options := Layer_Options {
		anchor = {
			to = anchor,
			side = options.side,
			align = options.align,
			offset = style.offset - style.offset * (1 - shown),
			placement = placement,
		},
		dismissable = true,
		autofocus = !options.keep_focus,
		keep_focus = options.keep_focus,
		modal = options.modal,
		box = popover,
		closing = !open^,
	}
	layer_begin(ui, id, layer_options)
	return true
}

Dialog :: struct {
	title:       string,
	description: string,
	width:       f32,
	no_close:    bool,
	alert:       bool,
	clip:        bool,
	style:       ^Dialog_Style,
}

@(private)
dialog_end :: proc(ui: ^Context, open: ^bool, options: Dialog, loc: runtime.Source_Code_Location, ok: bool) {
	if !ok do return

	leave(ui)
	id := ui.nodes[ui.stack[len(ui.stack) - 1]].id
	if layer_escape(ui, id) {
		open^ = false
		ui.dirty = true
	}
	layer_end(ui)
}

@(require_results, deferred_in_out = dialog_end)
dialog :: proc(ui: ^Context, open: ^bool, options: Dialog = {}, loc := #caller_location) -> bool {
	style := options.style
	if style == nil {
		style = &ui.styles.dialog
	}
	id := make_id(ui, loc)
	if open^ && !options.alert && ui.pointer.pressed[.Left] && ui.hot == id {
		open^ = false
		ui.dirty = true
	}

	shown := presence_value(ui, id, open^)
	if !open^ && shown <= 0 {
		return false
	}

	padding := all(style.scrim_padding)
	padding.top += style.slide * (1 - shown)

	layer_options := Layer_Options {
		anchor = {mode = .Fill},
		modal = true,
		autofocus = true,
		box = {fill = style.scrim, align = .Center, justify = .Center, padding = padding, opacity = max(shown, 0.01)},
		closing = !open^,
	}
	layer_begin(ui, id, layer_options)

	width := style.width
	if options.width > 0 {
		width = options.width
	}

	panel := surface_layer_box(style.panel, {kind = .Grow, value = 1, max = width}, .Dialog, options.title)
	panel.gap = style.gap
	panel.clip = options.clip
	enter_node(ui, sub_id(id, 0xd1a), panel, {.Hit})
	ui.nodes[len(ui.nodes) - 1].a11y.states += {.Modal}

	has_title := len(options.title) > 0
	has_description := len(options.description) > 0
	if has_title || !options.no_close {
		enter_node(ui, sub_id(id, 0x7171e), {dir = .Row, width = grow(), align = .Start, gap = style.header_gap})

		if has_title || has_description {
			enter_node(ui, sub_id(id, 0x7172), {width = grow(), gap = style.title_gap})
			if has_title {
				title_idx := add_node(ui, sub_id(id, 0x7173), .Text, {text = style.title, role = .Heading})
				set_text(ui, title_idx, options.title)
			}
			if has_description {
				description_idx := add_node(ui, sub_id(id, 0x7174), .Text, {text = style.description})
				set_text(ui, description_idx, options.description)
			}
			leave(ui)
		}

		if !options.no_close {
			close_id := sub_id(id, 0xc105e)
			result := interact(ui, close_id)
			add_node(
				ui,
				close_id,
				.Box,
				{
					width = fixed(style.close_size),
					height = fixed(style.close_size),
					radius = style.close_radius,
					clickable = true,
					focusable = true,
					hover = {fill = style.close_hover},
					cursor = .Pointer,
					role = .Button,
					label = "Close",
				},
				{.No_Tab},
			)
			ui.nodes[len(ui.nodes) - 1].draw = close_draw
			ui.nodes[len(ui.nodes) - 1].draw_data = new_clone(Close_Draw{style.close_inset, style.close_icon}, ui.temp)
			if result.clicked {
				open^ = false
				ui.dirty = true
			}
		}
		leave(ui)
	}
	return true
}

@(private)
Close_Draw :: struct {
	inset: f32,
	color: Color,
}

@(private)
close_draw :: proc(ui: ^Context, node: ^Node) {
	close := (^Close_Draw)(node.draw_data)
	draw_icon(ui, .Close, rect_inset(node_rect(node), close.inset), close.color)
}

@(private)
set_text :: proc(ui: ^Context, node_idx: i32, content: string) {
	node := &ui.nodes[node_idx]
	node.text = tclone(ui, content)
	node.wrap = true
	node.a11y.label = node.text
}

Tooltip_State :: struct {
	target:     Id,
	since:      f64,
	claimed:    bool,
	last_shown: f64,
	suppressed: Id,
}

Tooltip :: struct {
	below: bool,
	delay: f64,
	key:   u64,
	style: ^Tooltip_Style,
}

tooltip :: proc(ui: ^Context, content: string, options: Tooltip = {}, loc := #caller_location) {
	target := ui.last_id
	if target == 0 do return

	tooltip_state := &ui.tooltip
	style := options.style
	if style == nil {
		style = &ui.styles.tooltip
	}

	delay := style.delay
	if options.delay > 0 {
		delay = options.delay
	}

	hovered := is_hovered(ui, target) && !ui.drag.active
	keyboard := ui.focus == target && ui.focus_visible
	if hovered && (ui.pointer.pressed[.Left] || ui.pointer.down[.Left]) {
		tooltip_state.suppressed = target
	}

	if tooltip_state.suppressed == target {
		if !hovered && !keyboard {
			tooltip_state.suppressed = 0
		}
		return
	}

	if !hovered && !keyboard do return
	if tooltip_state.claimed && tooltip_state.target != target do return

	tooltip_state.claimed = true

	if tooltip_state.target != target {
		tooltip_state.target = target
		tooltip_state.since = ui.time
		if keyboard || ui.time - tooltip_state.last_shown < style.grace {
			tooltip_state.since = ui.time - delay
		}
	}

	if ui.time - tooltip_state.since < delay {
		wake(ui, tooltip_state.since + delay)
		return
	}

	if key_pressed(ui, .Escape) {
		tooltip_state.suppressed = target
		ui.dirty = true
		return
	}

	tooltip_state.last_shown = ui.time
	id := make_id(ui, loc, options.key)

	side: Side = .Top
	if options.below {
		side = .Bottom
	}

	tooltip_box := surface_layer_box(style.surface, {kind = .Fit, max = style.max_width}, .Tooltip, "")
	tooltip_box.text = style.text
	layer_options := Layer_Options {
		anchor = {to = target, side = side, align = .Center, offset = style.offset},
		passthrough = true,
		enter = true,
		box = tooltip_box,
	}
	layer_begin(ui, id, layer_options)

	label_idx := add_node(ui, sub_id(id, 1), .Text, {})
	set_text(ui, label_idx, content)
	layer_end(ui)
}

@(private)
tooltip_frame_end :: proc(ui: ^Context) {
	tooltip_state := &ui.tooltip
	if !tooltip_state.claimed {
		tooltip_state.target = 0
	}
	tooltip_state.claimed = false
}
