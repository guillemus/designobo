package dui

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
	focus_last:  bool,
}

Layer_State :: struct {
	restore: Id,
	opened:  u64,
}

LAYER_TAG :: 0x1a7e
LAYER_ENTER_SLIDE :: 4

@(private)
layer_state_destroy :: proc(ui: ^UI, data: rawptr) {
	layer_state := (^Layer_State)(data)
	if layer_state.restore == 0 do return

	// States go in no set order, so of the layers closing at once the first opened decides.
	live := false
	for entry in ui.focus_order {
		if entry.id == layer_state.restore do live = true
	}
	takes := ui.focus_restore == 0
	if live {
		earlier := ui.focus_restore_opened == 0 || layer_state.opened < ui.focus_restore_opened
		takes ||= !ui.focus_restore_live || earlier
	} else if !ui.focus_restore_live {
		takes ||= layer_state.opened < ui.focus_restore_opened
	}
	if !takes do return

	ui.focus_restore = layer_state.restore
	ui.focus_restore_opened = layer_state.opened
	ui.focus_restore_live = live
}

layer_dismissed :: proc(ui: ^UI, id: Id) -> bool {
	for dismissed_id in ui.dismissed {
		if dismissed_id == id do return true
	}

	return false
}

layer_begin :: proc(ui: ^UI, id: Id, options: Layer_Options) -> i32 {
	options := options
	fresh := false
	opened: u64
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
			layer_state.restore = ui.tab_start
			if ui.focus != 0 {
				layer_state.restore = ui.focus
			}
		}

		if fresh {
			ui.layer_serial += 1
			layer_state.opened = ui.layer_serial
			if options.modal {
				ui.active = 0
				drag_cancel(ui)
			}
		}

		opened = layer_state.opened
		invariant(opened != 0, "dui: open layer has no open order")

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

	if options.modal do append(&ui.traps, id)

	flags: Node_Flags = {.Layer} + options.extra
	if !options.passthrough do flags += {.Hit}
	if options.modal do flags += {.Modal}
	if options.keep_focus do flags += {.No_Blur}

	layer_idx := enter_node(ui, id, options.box, flags)
	if options.closing {
		ui.inert += 1
		// Held down as it closed, as by a slider, it is let go of.
		if is_inside(ui, ui.active, id) do ui.active = 0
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
		opened      = opened,
		focus_last  = options.focus_last,
	}
	append(&ui.layers, layer)

	if options.modal {
		node_a11y_mut(ui, &ui.nodes[layer_idx]).states += {.Modal}
	}

	return layer_idx
}

layer_end :: proc(ui: ^UI) {
	layer_idx := ui.stack[len(ui.stack) - 1]
	layer_flags := ui.nodes[layer_idx].flags
	invariant(.Layer in layer_flags, "dui: layer_end ends a node that isn't a layer")
	if .Modal in layer_flags {
		invariant(len(ui.traps) > 0, "dui: modal layer ended with no focus trap")
		if len(ui.traps) > 0 {
			invariant(
				ui.traps[len(ui.traps) - 1] == ui.nodes[layer_idx].id,
				"dui: modal layer ended is not the top focus trap",
			)
			pop(&ui.traps)
		}
	}
	if .Inert in layer_flags {
		invariant(ui.inert > 0, "dui: inert count went below zero")
		ui.inert -= 1
	}

	leave(ui)
}

@(private)
layer_close :: proc(
	ui: ^UI,
	options: Layer_Options,
	key: u64,
	loc: runtime.Source_Code_Location,
	ok: bool,
) {
	if ok do layer_end(ui)
}

@(require_results, deferred_in_out = layer_close)
layer :: proc(ui: ^UI, options: Layer_Options, key: u64 = 0, loc := #caller_location) -> bool {
	layer_begin(ui, make_id(ui, loc, key), options)
	return true
}

layer_forget_restore :: proc(ui: ^UI, id: Id) {
	layer_state := peek_state(ui, sub_id(id, LAYER_TAG), Layer_State)
	if layer_state != nil do layer_state.restore = 0
}

layer_takes_keys :: proc(ui: ^UI) -> bool {
	if ui.focus != 0 do return true

	for layer in ui.open_layers {
		if !layer.keep_focus do return true
	}

	return false
}

layer_takes_pointer :: proc(ui: ^UI) -> bool {
	ui.watch.over_any = true
	if len(ui.chain) > 0 do return true

	for layer in ui.open_layers {
		if !layer.keep_focus do return true
	}

	return false
}

@(private)
layer_escape :: proc(ui: ^UI, id: Id) -> bool {
	if a11y_cancelled(ui) do return true
	if top_layer(ui) != id do return false
	if key_pressed(ui, .Escape) do return true

	return ui.host.platform == .Mac && key_pressed(ui, .Period, {.Cmd})
}

// The open layer that gets Escape: the last opened dialog, popover or menu.
top_layer :: proc(ui: ^UI) -> Id {
	top: Id
	top_opened: u64
	for layer in ui.open_layers {
		if !layer.modal && !layer.dismissable do continue

		if top == 0 || layer.opened >= top_opened {
			top = layer.id
			top_opened = layer.opened
		}
	}

	return top
}

// Whether an AT asked to cancel this layer, the innermost one around the cancelled node.
@(private)
a11y_cancelled :: proc(ui: ^UI) -> bool {
	if ui.a11y_cancel == 0 do return false

	layer_idx := ui.stack[len(ui.stack) - 1]
	for node_idx in layer_idx ..< i32(len(ui.nodes)) {
		if ui.nodes[node_idx].id != ui.a11y_cancel do continue

		for ancestor_idx := node_idx;
		    ancestor_idx >= 0;
		    ancestor_idx = ui.nodes[ancestor_idx].parent {
			if .Layer in ui.nodes[ancestor_idx].flags {
				return ancestor_idx == layer_idx
			}
		}
	}

	return false
}

dismiss_outside :: proc(ui: ^UI) {
	for layer in ui.open_layers {
		if !layer.dismissable do continue
		if pointer_over(ui, layer.id) do continue
		if layer.anchor != 0 && pointer_over(ui, layer.anchor) do continue

		append(&ui.dismissed, layer.id)
		if layer.menu do ui.menu_mode = true
	}
}

// Closes popovers and menus when the window deactivates, and keeps them exclusive: any open
// one that isn't an ancestor of the newest closes. A dialog closes the menus it opens over.
@(private)
light_dismiss :: proc(ui: ^UI) {
	if ui.deactivated {
		ui.deactivated = false
		tip_suppress(ui, ui.tooltip.target)
		for layer in ui.open_layers {
			if layer.dismissable && !layer.modal {
				append(&ui.dismissed, layer.id)
			}
		}

		ui.dirty = true
		return
	}

	// Assistive technology pressing something else closes a menu, as a pointer does.
	if ui.a11y_press != 0 {
		in_menu := false
		for layer in ui.open_layers {
			if layer.menu && is_inside(ui, ui.a11y_press, layer.id) do in_menu = true
		}
		for layer in ui.open_layers {
			if in_menu || !layer.menu || !layer.dismissable || layer.modal do continue
			if is_inside(ui, ui.a11y_press, layer.anchor) do continue

			append(&ui.dismissed, layer.id)
			ui.dirty = true
		}
	}

	newest := newest_layer(ui)
	for layer in ui.open_layers {
		if !layer_yields(ui, layer, newest) do continue

		append(&ui.dismissed, layer.id)
		ui.dirty = true
	}
}

@(private)
newest_layer :: proc(ui: ^UI) -> Layer_Prev {
	newest: Layer_Prev
	for layer in ui.open_layers {
		if (layer.modal || layer.dismissable) && layer.opened > newest.opened do newest = layer
	}
	return newest
}

// Whether the layer closes because the newest one opened.
@(private)
layer_yields :: proc(ui: ^UI, layer, newest: Layer_Prev) -> bool {
	if newest.id == 0 || layer.id == newest.id do return false
	if !layer.dismissable || layer.modal do return false
	// A popover may hold the state of the dialog it opened, so it stays.
	if newest.modal && !layer.menu do return false
	return !is_inside(ui, newest.id, layer.id)
}

Popover :: struct {
	side:        Side,
	align:       Align,
	width:       Size,
	anchor:      Id,
	// Anchors to this rect, in window coordinates, instead of an id.
	anchor_rect: Rect,
	label:       string,
	modal:       bool,
	keep_focus:  bool,
	placement:   Placement,
	style:       ^Popover_Style,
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
popover_end :: proc(
	ui: ^UI,
	open: ^bool,
	options: Popover,
	loc: runtime.Source_Code_Location,
	ok: bool,
) {
	if !ok do return

	popover_idx := ui.stack[len(ui.stack) - 1]
	id := ui.nodes[popover_idx].id
	if !options.keep_focus && layer_escape(ui, id) {
		open^ = false
		ui.dirty = true
	}

	layer_end(ui)
}

@(require_results, deferred_in_out = popover_end)
popover :: proc(ui: ^UI, open: ^bool, options: Popover = {}, loc := #caller_location) -> bool {
	id := make_id(ui, loc)

	anchor := ui.last_id
	if options.anchor != 0 do anchor = options.anchor
	if options.anchor_rect != {} do anchor = 0

	if open^ && layer_dismissed(ui, id) {
		open^ = false
		ui.dirty = true
	}
	if open^ && anchor_gone(ui, anchor) {
		open^ = false
		ui.dirty = true
	}

	shown := presence_value(ui, id, open^)
	if !open^ && shown <= 0 do return false

	width := options.width
	if width == {} do width = fit()

	style := options.style
	if style == nil {
		style = &ui.styles.popover
	}

	popover := surface_layer_box(style.surface, width, .Popover, options.label)
	popover.gap = style.gap
	popover.opacity = max(shown, 0.01)

	placement := options.placement
	if placement == .Default do placement = style.placement

	layer_options := Layer_Options {
		anchor = {
			to = anchor,
			rect = options.anchor_rect,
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

@(private)
anchor_gone :: proc(ui: ^UI, anchor: Id) -> bool {
	if anchor == 0 do return false
	if find_node_back(ui, anchor) >= 0 do return false

	previous, ok := prev_get(ui, anchor)
	return !ok || previous.rect.w <= 0 || previous.rect.h <= 0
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
dialog_end :: proc(
	ui: ^UI,
	open: ^bool,
	options: Dialog,
	loc: runtime.Source_Code_Location,
	ok: bool,
) {
	if !ok do return

	scroll_finish(ui)

	dialog_idx := ui.stack[len(ui.stack) - 1]
	id := ui.nodes[dialog_idx].id
	if layer_escape(ui, id) {
		open^ = false
		ui.dirty = true
	}

	layer_end(ui)
}

@(require_results, deferred_in_out = dialog_end)
dialog :: proc(ui: ^UI, open: ^bool, options: Dialog = {}, loc := #caller_location) -> bool {
	style := options.style
	if style == nil {
		style = &ui.styles.dialog
	}

	id := make_id(ui, loc)
	// On the web a click on the backdrop closes a dialog; on macOS a dialog is a sheet, which
	// keeps the window blocked until it is answered.
	when ODIN_OS == .JS {
		if open^ && !options.alert && ui.pointer.pressed[.Left] && hot_node(ui) == id {
			open^ = false
			ui.dirty = true
		}
	}

	shown := presence_value(ui, id, open^)
	if !open^ && shown <= 0 do return false

	padding := all(style.scrim_padding)
	padding.top += style.slide * (1 - shown)

	layer_options := Layer_Options {
		anchor = {mode = .Fill},
		modal = true,
		autofocus = true,
		focus_last = options.alert,
		box = {
			fill = style.scrim,
			align = .Center,
			justify = .Center,
			padding = padding,
			opacity = max(shown, 0.01),
		},
		closing = !open^,
	}
	layer_begin(ui, id, layer_options)

	width := style.width
	if options.width > 0 do width = options.width

	panel := surface_layer_box(
		style.panel,
		{kind = .Grow, value = 1, max = width},
		.Dialog,
		options.title,
	)
	panel.gap = style.gap
	panel.clip = options.clip
	panel.height = fit(max = max(ui.size.y - 2 * style.scrim_padding, 0))

	panel_idx := scroll_begin(ui, sub_id(id, 0xd1a), panel, false, .None)
	if ui.inert == 0 {
		ui.nodes[panel_idx].flags += {.Focusable, .No_Tab}
		register_focus(ui, panel_idx)
	}
	node_a11y_mut(ui, &ui.nodes[panel_idx]).states += {.Modal}

	has_title := len(options.title) > 0
	has_description := len(options.description) > 0
	if has_title || !options.no_close {
		enter_node(
			ui,
			sub_id(id, 0x7171e),
			{dir = .Row, width = grow(), align = .Start, gap = style.header_gap},
		)

		if has_title || has_description {
			enter_node(ui, sub_id(id, 0x7172), {width = grow(), gap = style.title_gap})
			if has_title {
				title_idx := add_node(
					ui,
					sub_id(id, 0x7173),
					.Text,
					{text = style.title, role = .Heading},
				)
				set_text(ui, title_idx, options.title)
				node_a11y_mut(ui, &ui.nodes[title_idx]).place.level = 2
			}
			if has_description {
				description_idx := add_node(
					ui,
					sub_id(id, 0x7174),
					.Text,
					{text = style.description},
				)
				set_text(ui, description_idx, options.description)
			}
			leave(ui)
		}

		if !options.no_close {
			close_id := sub_id(id, 0xc105e)
			result := interact(ui, close_id)
			close_idx := add_node(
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

			node_set_draw(
				ui,
				close_idx,
				close_draw,
				new_clone(Close_Draw{style.close_inset, style.close_icon}, ui.temp),
			)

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
close_draw :: proc(ui: ^UI, node: ^Node) {
	close := (^Close_Draw)(ui.node_extras[node.extra_idx].draw_data)
	icon_rect := rect_inset(node_rect(node), close.inset)
	draw_icon(ui, .Close, icon_rect, close.color)
}

@(private)
set_text :: proc(ui: ^UI, node_idx: i32, content: string) {
	node := &ui.nodes[node_idx]
	nt := node_text_mut(ui, node)
	nt.text = tclone(ui, content)
	node.bits += {.Wrap}
	if node.a11y_idx >= 0 do ui.node_a11ys[node.a11y_idx].label = nt.text
}

Tooltip_State :: struct {
	target:      Id,
	since:       f64,
	claimed:     bool,
	first_shown: f64,
	last_shown:  f64,
	// Targets whose tip stays hidden until pointer and focus leave; a press in one can also
	// open a menu whose item tips hide, so it holds a few.
	suppressed:  [4]Id,
	suppress_at: int,
	layer:       Id,
	by_pointer:  bool,
	kept_until:  f64,
	escaped:     u64,
}

@(private)
tip_suppress :: proc(ui: ^UI, target: Id) {
	tooltip_state := &ui.tooltip
	if tip_suppressed(ui, target) || target == 0 do return

	invariant(tooltip_state.suppress_at >= 0 && tooltip_state.suppress_at < len(tooltip_state.suppressed), "dui: tooltip suppress index is out of range")
	tooltip_state.suppressed[tooltip_state.suppress_at] = target
	tooltip_state.suppress_at = (tooltip_state.suppress_at + 1) % len(tooltip_state.suppressed)
}

@(private)
tip_suppressed :: proc(ui: ^UI, target: Id) -> bool {
	for id in ui.tooltip.suppressed {
		if id == target do return true
	}

	return false
}

@(private)
tip_unsuppress :: proc(ui: ^UI, target: Id) {
	for &id in ui.tooltip.suppressed {
		if id == target do id = 0
	}
}

// A tooltip the pointer brought up stays while the pointer moves onto it, across the gap.
@(private)
over_tooltip :: proc(ui: ^UI, target: Id) -> bool {
	tooltip_state := &ui.tooltip
	if tooltip_state.target != target ||
	   tooltip_state.layer == 0 ||
	   !tooltip_state.by_pointer ||
	   !ui.pointer.inside {
		return false
	}

	// One from an earlier build of this frame, whose target has moved away since, was never seen.
	if tooltip_state.first_shown == ui.time do return false

	tip_rect := prev_get(ui, tooltip_state.layer).rect
	target_rect := prev_get(ui, target).rect
	if tip_rect.w <= 0 do return false
	if pointer_in(ui, tip_rect) do return true

	tip_bottom := tip_rect.y + tip_rect.h
	gap := Rect{target_rect.x, tip_bottom, target_rect.w, target_rect.y - tip_bottom}
	if tip_rect.y > target_rect.y {
		target_bottom := target_rect.y + target_rect.h
		gap = {target_rect.x, target_bottom, target_rect.w, tip_rect.y - target_bottom}
	}

	return gap.h > 0 && pointer_in(ui, gap)
}

Tooltip :: struct {
	below: bool,
	delay: f64,
	key:   u64,
	style: ^Tooltip_Style,
}

// How long an interactive tip stays after the pointer leaves it or its target.
TOOLTIP_KEEP :: 0.3

tooltip :: proc(ui: ^UI, content: string, options: Tooltip = {}, loc := #caller_location) {
	if tooltip_begin(ui, content, options, false, loc) {
		layer_end(ui)
	}
}

@(private)
interactive_tooltip_end :: proc(
	ui: ^UI,
	content: string,
	options: Tooltip,
	loc: runtime.Source_Code_Location,
	ok: bool,
) {
	if ok do layer_end(ui)
}

// A tip the pointer can move onto, for content such as links; the block adds below the text.
@(require_results, deferred_in_out = interactive_tooltip_end)
interactive_tooltip :: proc(
	ui: ^UI,
	content: string,
	options: Tooltip = {},
	loc := #caller_location,
) -> bool {
	return tooltip_begin(ui, content, options, true, loc)
}

@(private)
tooltip_begin :: proc(
	ui: ^UI,
	content: string,
	options: Tooltip,
	interactive: bool,
	loc: runtime.Source_Code_Location,
) -> bool {
	target := ui.last_id
	if target == 0 do return false

	target_flags := prev_get(ui, target).flags
	if ui.last_node >= 0 &&
	   int(ui.last_node) < len(ui.nodes) &&
	   ui.nodes[ui.last_node].id == target {
		target_flags = ui.nodes[ui.last_node].flags
		info := node_a11y_mut(ui, &ui.nodes[ui.last_node])
		if len(info.description) == 0 {
			info.description = tclone(ui, content)
		}
	}

	tooltip_state := &ui.tooltip
	style := options.style
	if style == nil {
		style = &ui.styles.tooltip
	}

	delay := style.delay
	if options.delay > 0 {
		delay = options.delay
	} else if options.delay < 0 {
		delay = 0
	}

	id := make_id(ui, loc, options.key)

	// Disabled elements keep their tip, as AppKit shows it, to explain why they don't act.
	disabled := .Disabled in target_flags
	on_tip := interactive && pointer_over(ui, id)
	explained := disabled && pointer_over(ui, target)
	hovered :=
		!ui.drag.active &&
		(is_hovered(ui, target) || on_tip || over_tooltip(ui, target) || explained)
	keyboard := ui.focus == target && ui.focus_visible
	if hovered && !disabled && !on_tip && ui.pointer.pressed[.Left] {
		tip_suppress(ui, target)
	}
	if hovered || keyboard {
		for event in ui.events {
			if event.kind == .Key && event.key != .None && event.key != .Escape {
				tip_suppress(ui, target)
			}
		}
	}
	target_rect := prev_get(ui, target).rect
	inside := pointer_in(ui, target_rect)
	// Only the one in use: only a few can be held back at once, and a list may have many.
	in_use := inside || hovered || keyboard || tooltip_state.target == target
	// Whether the pointer is on the target or its tip goes by where they were laid out last.
	if in_use {
		if previous, ok := prev_get(ui, target); ok {
			append(&ui.rect_reads, Rect_Read{target, previous.rect})
		}
		if tip, ok := prev_get(ui, id); ok && tooltip_state.layer == id {
			append(&ui.rect_reads, Rect_Read{id, tip.rect})
		}
	}
	if in_use && ui.wheel_target != 0 && is_inside(ui, target, ui.wheel_target) {
		tip_suppress(ui, target)
	}

	// A menu, popover or dialog the target opens hides its tip until pointer and focus leave.
	if tooltip_covered(ui, target) &&
	   (inside || ui.focus == target || tooltip_state.target == target) {
		tip_suppress(ui, target)
	}

	if tip_suppressed(ui, target) {
		if !inside && !hovered && !keyboard {
			tip_unsuppress(ui, target)
		}
		return false
	}

	// The pointer crossing from the target to an interactive tip keeps it for a moment.
	kept := interactive && tooltip_state.target == target && tooltip_state.layer == id
	kept &&= tooltip_state.kept_until == 0 || ui.time < tooltip_state.kept_until
	if kept {
		tip_rect := prev_get(ui, id).rect
		left := min(target_rect.x, tip_rect.x)
		top := min(target_rect.y, tip_rect.y)
		right := max(target_rect.x + target_rect.w, tip_rect.x + tip_rect.w)
		bottom := max(target_rect.y + target_rect.h, tip_rect.y + tip_rect.h)
		kept = pointer_in(ui, {left, top, right - left, bottom - top})
	}

	if !hovered && !keyboard && !kept do return false
	if !ui.window_focused do return false
	if hovered && !keyboard && ui.pointer.down != {} && !explained && !on_tip {
		return false
	}
	if tooltip_state.claimed && tooltip_state.target != target {
		return false
	}

	tooltip_state.claimed = true

	showing := tooltip_state.layer != 0
	if tooltip_state.target != target {
		tooltip_state.target = target
		tooltip_state.since = ui.time
		// No tip shown yet leaves last_shown at 0, which near the clock's start is no grace.
		since_shown := ui.time - tooltip_state.last_shown
		recently_shown := tooltip_state.last_shown > 0 && since_shown < style.grace
		in_grace := options.delay <= 0 && (showing || recently_shown)
		if keyboard || in_grace {
			tooltip_state.since = -delay
		}
	}

	if ui.time < tooltip_state.since + delay {
		wake(ui, tooltip_state.since + delay)
		return false
	}

	if hover_escape(ui) {
		tip_suppress(ui, target)
		ui.dirty = true
		return false
	}

	if tooltip_state.layer != id do tooltip_state.first_shown = ui.time
	tooltip_state.last_shown = ui.time
	tooltip_state.layer = id
	tooltip_state.by_pointer = hovered
	// kept_until counts from when the pointer left, and is 0 while it is on the target or the tip.
	if interactive {
		if hovered || keyboard {
			tooltip_state.kept_until = 0
		} else if tooltip_state.kept_until == 0 {
			tooltip_state.kept_until = ui.time + TOOLTIP_KEEP
		}
		if tooltip_state.kept_until != 0 do wake(ui, tooltip_state.kept_until)
	}

	side: Side = .Top
	if options.below do side = .Bottom

	tooltip_box := surface_layer_box(
		style.surface,
		{kind = .Fit, max = style.max_width},
		.Tooltip,
		"",
	)
	tooltip_box.text = style.text
	if interactive {
		tooltip_box.role = .None
		tooltip_box.gap = 4
	}

	layer_options := Layer_Options {
		anchor = {to = target, side = side, align = .Center, offset = style.offset},
		passthrough = !interactive,
		keep_focus = !interactive,
		enter = true,
		box = tooltip_box,
	}
	layer_begin(ui, id, layer_options)

	label_role := Role.None
	if interactive do label_role = .Tooltip

	label_idx := add_node(ui, sub_id(id, 1), .Text, {role = label_role})
	set_text(ui, label_idx, content)

	return true
}

@(private)
tooltip_covered :: proc(ui: ^UI, target: Id) -> bool {
	own: Id
	current := target
	for depth := 0; current != 0 && depth < MAX_CHAIN_DEPTH; depth += 1 {
		previous := prev_get(ui, current) or_break
		if .Layer in previous.flags {
			own = current
			break
		}

		current = previous.parent
	}

	above := own == 0
	for layer in ui.open_layers {
		if !above {
			above = layer.id == own
			continue
		}
		if layer.id == ui.tooltip.layer do continue

		if (layer.anchor == target && layer.dismissable) ||
		   layer.menu ||
		   .Modal in prev_get(ui, layer.id).flags {
			return true
		}
	}

	return false
}

Hover_Card :: struct {
	anchor:      Id,
	label:       string,
	side:        Side,
	align:       Align,
	width:       Size,
	open_delay:  f64,
	close_delay: f64,
	style:       ^Popover_Style,
}

@(private)
Hover_Card_State :: struct {
	since:   f64,
	left:    f64,
	engaged: bool,
	open:    bool,
	escaped: bool,
}

HOVER_CARD_OPEN :: 0.6
HOVER_CARD_CLOSE :: 0.3

@(private)
hover_card_end :: proc(ui: ^UI, options: Hover_Card, loc: runtime.Source_Code_Location, ok: bool) {
	if ok do layer_end(ui)
}

// A card that opens while the pointer rests on its anchor (the last element by default) and stays
// while the pointer is on the anchor or the card. Escape closes it until the pointer leaves.
@(require_results, deferred_in_out = hover_card_end)
hover_card :: proc(ui: ^UI, options: Hover_Card = {}, loc := #caller_location) -> bool {
	anchor := options.anchor
	if anchor == 0 do anchor = ui.last_id
	if anchor == 0 do return false

	id := make_id(ui, loc)
	card, _ := get_state(ui, id, Hover_Card_State)

	open_delay: f64 = HOVER_CARD_OPEN
	if options.open_delay > 0 do open_delay = options.open_delay

	close_delay: f64 = HOVER_CARD_CLOSE
	if options.close_delay > 0 do close_delay = options.close_delay

	over := !ui.drag.active && (is_hovered(ui, anchor) || (card.open && pointer_over(ui, id)))
	// left is when the pointer left, not when it was last seen over: no frame runs while it
	// moves inside.
	if over {
		if !card.engaged {
			card.engaged = true
			card.since = ui.time
		}
		card.left = 0
	} else if card.engaged {
		if card.left == 0 do card.left = ui.time
		if !card.open || ui.time >= card.left + close_delay {
			card^ = {}
			ui.dirty = true
		}
	}

	if card.engaged && !card.open && !card.escaped {
		if ui.time >= card.since + open_delay {
			card.open = true
			ui.dirty = true
		} else {
			wake(ui, card.since + open_delay)
		}
	}
	if card.open && hover_escape(ui) {
		card.open = false
		card.escaped = true
		ui.dirty = true
	}
	invariant(!card.open || card.engaged, "dui: hover card is open while not engaged")
	if !card.open do return false

	if !over do wake(ui, card.left + close_delay)

	style := options.style
	if style == nil {
		style = &ui.styles.popover
	}

	width := options.width
	if width == {} do width = fit()

	box := surface_layer_box(style.surface, width, .Popover, options.label)
	box.gap = style.gap
	layer_options := Layer_Options {
		anchor = {to = anchor, side = options.side, align = options.align, offset = style.offset},
		keep_focus = true,
		enter = true,
		box = box,
	}
	layer_begin(ui, id, layer_options)

	return true
}

// Escape closes every tip and hover card showing, not just the first to look.
@(private)
hover_escape :: proc(ui: ^UI) -> bool {
	if ui.tooltip.escaped == ui.frame + 1 do return true
	if !key_pressed(ui, .Escape) do return false

	ui.tooltip.escaped = ui.frame + 1
	return true
}

@(private)
tooltip_frame_end :: proc(ui: ^UI) {
	tooltip_state := &ui.tooltip
	if !tooltip_state.claimed {
		if tooltip_state.layer != 0 do tooltip_state.last_shown = ui.time
		tooltip_state.target = 0
		tooltip_state.layer = 0
		tooltip_state.kept_until = 0
	}

	invariant(tooltip_state.layer == 0 || tooltip_state.target != 0, "dui: shown tooltip has no target")
	tooltip_state.claimed = false
}
