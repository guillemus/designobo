package dui

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:strconv"

SWITCH_DURATION :: 0.12

Variant :: enum u8 {
	Default,
	Primary,
	Secondary,
	Outline,
	Ghost,
	Danger,
	Link,
}

Button_Size :: enum u8 {
	Medium,
	Small,
	Large,
	Icon,
}

Button :: struct {
	variant:     Variant,
	size:        Button_Size,
	icon:        Icon,
	icon_svg:    string,
	icon_image:  string,
	icon_right:  Icon,
	disabled:    bool,
	focusable:   Maybe(bool),
	width:       Size,
	key:         u64,
	label:       string,
	role_name:   string,
	selected:    bool,
	// Set for a toggle button: it shows as selected and AT reads it as pressed.
	pressed:     Maybe(bool),
	busy:        bool,
	long_press:  bool,
	default:     bool,
	// Read by AT after the name, like a tooltip.
	description: string,
	style:       ^Button_Style,
}

@(private)
variant_box :: proc(look: Variant_Look) -> Box {
	box: Box
	box.fill = look.fill
	box.border = look.border
	box.border_width = look.border_width
	box.text.color = look.text
	box.hover = {
		fill = look.hover,
		text = look.hover_text,
	}
	box.pressed = {
		fill = look.pressed,
	}

	return box
}

@(private)
button_style :: proc(ui: ^UI, options: Button) -> ^Button_Style {
	if options.style != nil do return options.style

	return &ui.styles.button
}

@(private)
button_box :: proc(ui: ^UI, options: Button) -> Box {
	style := button_style(ui, options)
	variant := options.variant
	if options.default && variant == .Default do variant = .Primary

	look := style.variants[variant]
	box := variant_box(look)
	if options.selected || options.pressed == true {
		box.fill = style.selected
		if look.selected.a > 0 {
			box.fill = look.selected
			box.hover.fill = {}
		}
		if look.selected_text.a > 0 {
			box.text.color = look.selected_text
			box.hover.text = {}
		}
	}

	metrics := style.sizes[options.size]
	box.dir = .Row
	box.align = .Center
	box.justify = .Center
	box.gap = style.gap
	box.height = fixed(metrics.height * ui.system.text_scale)
	box.width = options.width
	if options.size == .Icon && options.width == {} {
		box.width = fixed(metrics.height * ui.system.text_scale)
	}
	box.padding = {metrics.padding, 0, metrics.padding, 0}
	box.radius = style.radius
	box.clickable = true
	box.focusable = options.focusable.? or_else true
	box.disabled = options.disabled
	box.disabled_look = style.disabled
	box.cursor = .Pointer
	if ui.host.platform == .Mac && !ui.styles.pointer_on_buttons do box.cursor = .Default
	box.role = .Button
	box.label = options.label
	box.role_name = options.role_name
	box.text = merge_style(box.text, style.text)
	box.key = options.key

	return box
}

// On a Mac without Full Keyboard Access, clicking a push button, checkbox, radio or switch
// leaves the keyboard focus where it was.
@(private)
click_focus_flags :: proc(ui: ^UI) -> Node_Flags {
	flags: Node_Flags
	if ui.host.platform == .Mac && !ui.system.full_keyboard_access {
		flags = {.No_Click_Focus}
	}

	return flags
}

@(private)
button_flags :: proc(ui: ^UI, options: Button) -> Node_Flags {
	flags := click_focus_flags(ui)
	if options.disabled && options.focusable == true do flags += {.Focus_Disabled}

	return flags
}

button :: proc(ui: ^UI, label: string, options: Button = {}, loc := #caller_location) -> Result {
	return button_id(ui, make_id(ui, loc, options.key), label, options)
}

@(private)
button_id :: proc(ui: ^UI, id: Id, label: string, options: Button) -> Result {
	result := interact(ui, id)
	if options.disabled || options.busy {
		result.clicked = false
		result.double_clicked = false
	}
	if options.long_press && !options.disabled && long_press(ui, id) {
		result.long_pressed = true
	}

	is_default_button := options.default || (options.variant == .Primary && in_modal(ui))
	if is_default_button && !options.disabled && !options.busy {
		ui.default_button = true
		if default_enter(ui) {
			result.clicked = true
			result.by_key = true
		}
	}

	flags := button_flags(ui, options)
	focusable, focusable_set := options.focusable.?
	if focusable_set && !focusable {
		flags += {.No_Tab, .No_Click_Focus}
	}
	if options.variant == .Danger do flags += {.Destructive}
	if options.default do flags += {.Default}

	has_icons :=
		options.icon != .None ||
		options.icon_svg != "" ||
		options.icon_image != "" ||
		options.icon_right != .None

	// Zero-Box fast path when resting (not hovered, pressed, focused, disabled, or animating).
	if !options.disabled &&
	   !result.hovered &&
	   !press_shown(ui, id) &&
	   ui.focus != id &&
	   (ui.box_motion_count == 0 ||
			   motion_speed(ui) <= 0 ||
			   peek_state(ui, sub_id(id, BOX_MOTION_TAG), Box_Motion) == nil) {
		assert(ui.in_frame, "dui: add nodes between begin and end")
		parent := parent_index(ui)
		style := button_style(ui, options)
		variant := options.variant
		if options.default && variant == .Default do variant = .Primary

		look := style.variants[variant]
		fill := look.fill
		text_color := look.text
		if options.selected || options.pressed == true {
			fill = style.selected
			if look.selected.a > 0 do fill = look.selected
			if look.selected_text.a > 0 do text_color = look.selected_text
		}

		metrics := style.sizes[options.size]
		btn_h := metrics.height * ui.system.text_scale
		btn_w := options.width
		if options.size == .Icon && btn_w == {} {
			btn_w = fixed(btn_h)
		}

		box_text := style.text
		if box_text.color.a == 0 do box_text.color = text_color
		text_style := resolve_text_style(ui, parent, box_text)

		btn_flags := flags + {.Clickable, .Focusable, .Hit}
		if ui.inert > 0 {
			btn_flags -= {.Hit, .Clickable, .Focusable}
			btn_flags += {.Hidden_A11y}
		}

		cursor := Cursor.Pointer
		if ui.host.platform == .Mac && !ui.styles.pointer_on_buttons do cursor = .Default

		button_idx := alloc_linked_child(ui, parent)
		node := &ui.nodes[button_idx]
		node.id = id
		node.kind = .Box
		node.flags = btn_flags
		node.dir = .Row
		node.align = .Center
		node.justify = .Center
		node.gap = style.gap
		node.width_kind = btn_w.kind
		node.width_val = size_value(btn_w.value)
		node.height_kind = .Fixed
		node.height_val = btn_h
		node.pad = {metrics.padding, 0, metrics.padding, 0}
		node.fill = fill
		node.border = look.border
		node.border_width = look.border_width
		node.radius = style.radius
		node.cursor = cursor
		node.role = .Button

		if btn_w.min != 0 || btn_w.max != 0 {
			ex := node_extra_mut(ui, node)
			ex.min_w = btn_w.min
			ex.max_w = btn_w.max
			node.bits += {.Has_Bounds}
		}

		box_label := options.label
		if len(box_label) == 0 && len(label) == 0 && options.icon != .None {
			box_label = fmt.tprint(options.icon)
		}
		if len(box_label) > 0 {
			ex := node_extra_mut(ui, node)
			ex.label = tclone(ui, box_label)
			node.bits += {.Has_Label}
		}
		if len(options.role_name) > 0 {
			node_a11y_mut(ui, node).role_name = tclone(ui, options.role_name)
		}

		finish_linked_child(ui, parent, button_idx)
		button_a11y(ui, button_idx, options)

		if !has_icons {
			if len(label) > 0 {
				label_flags: Node_Flags
				if ui.inert > 0 do label_flags = {.Hidden_A11y}
				label_idx := alloc_child(ui, button_idx)
				ln := &ui.nodes[label_idx]
				ln.id = sub_id(id, 2)
				ln.kind = .Text
				ln.flags = label_flags
				nt_idx := i32(len(ui.node_texts))
				array_push(&ui.node_texts, Node_Text{text = tclone(ui, label), style = text_style})
				ln.text_idx = nt_idx
				ui.nodes[button_idx].end = label_idx
			}
			ui.last_id = id
			ui.last_node = button_idx
			return result
		}

		array_push(&ui.stack, button_idx)
		array_push(&ui.style_stack, text_style)
		array_push(&ui.scopes, id)
		cull_push(ui, button_idx)
		icon_size := style.icon_size
		icon_source(ui, id, 1, options.icon, options.icon_svg, options.icon_image, icon_size)
		if len(label) > 0 {
			add_label_text(ui, sub_id(id, 2), label)
		}
		if options.icon_right != .None {
			icon_child(ui, id, 3, options.icon_right, icon_size)
		}
		leave(ui)
		return result
	}

	box := button_box(ui, options)
	if len(box.label) == 0 && len(label) == 0 && options.icon != .None {
		box.label = fmt.tprint(options.icon)
	}
	if focusable_set && !focusable {
		box.focusable = true
	}

	button_idx := enter_node_ptr(ui, id, box, flags)
	button_a11y(ui, button_idx, options)
	icon_size := button_style(ui, options).icon_size
	if has_icons {
		icon_source(ui, id, 1, options.icon, options.icon_svg, options.icon_image, icon_size)
	}

	if len(label) > 0 {
		add_label_text(ui, sub_id(id, 2), label)
	}

	if options.icon_right != .None {
		icon_child(ui, id, 3, options.icon_right, icon_size)
	}

	leave(ui)

	return result
}

@(private)
scope_layer :: proc(ui: ^UI) -> i32 {
	for stack_idx := len(ui.stack) - 1; stack_idx >= 0; stack_idx -= 1 {
		open_idx := ui.stack[stack_idx]
		if .Layer in ui.nodes[open_idx].flags do return open_idx
	}

	return 0
}

@(private)
in_modal :: proc(ui: ^UI) -> bool {
	return .Modal in ui.nodes[scope_layer(ui)].flags
}

// The default button takes Enter from a single-line field in its layer, or an Enter nothing
// else handled while focus is in its layer and not on another button.
@(private)
default_enter :: proc(ui: ^UI) -> bool {
	scope := scope_layer(ui)

	inside :: proc(ui: ^UI, id: Id, scope: i32) -> bool {
		node_idx := find_node_back(ui, id)
		if node_idx < 0 || !node_inside(ui, node_idx, scope) do return false

		for up := ui.nodes[node_idx].parent; up > scope; up = ui.nodes[up].parent {
			if .Layer in ui.nodes[up].flags do return false
		}

		return true
	}

	if ui.submit_from != 0 && inside(ui, ui.submit_from, scope) {
		ui.submit_from = 0
		return true
	}
	if ui.focus == 0 || !inside(ui, ui.focus, scope) {
		return false
	}

	previous, ok := prev_get(ui, ui.focus)
	if ok && .Clickable in previous.flags do return false

	return key_pressed(ui, .Enter)
}

icon_button :: proc(
	ui: ^UI,
	icon: Icon,
	label: string,
	options: Button = {},
	loc := #caller_location,
) -> Result {
	icon_options := options
	icon_options.icon = icon
	icon_options.size = .Icon
	icon_options.label = label
	if icon_options.variant == .Default do icon_options.variant = .Ghost

	return button(ui, "", icon_options, loc)
}

@(private)
button_custom_end :: proc(ui: ^UI, options: Button, loc: runtime.Source_Code_Location) {
	leave(ui)
}

@(require_results, deferred_in = button_custom_end)
button_box_begin :: proc(ui: ^UI, options: Button, loc := #caller_location) -> bool {
	id := make_id(ui, loc, options.key)
	button_idx := enter_node(ui, id, button_box(ui, options), button_flags(ui, options))
	button_a11y(ui, button_idx, options)

	return true
}

@(private)
button_a11y :: proc(ui: ^UI, node_idx: i32, options: Button) {
	if options.pressed != true && !options.busy && len(options.description) == 0 do return

	info := node_a11y_mut(ui, &ui.nodes[node_idx])
	if options.pressed == true do info.states += {.Pressed}
	if options.busy do info.states += {.Busy}
	info.description = tclone(ui, options.description)
}

Check :: struct {
	disabled:  bool,
	read_only: bool,
	indicator: bool,
	key:       u64,
	mixed:     bool,
	style:     ^Check_Style,
}

Switch :: struct {
	disabled:  bool,
	read_only: bool,
	key:       u64,
	style:     ^Switch_Style,
}

@(private)
Switch_Drag :: struct {
	moved: bool,
	t:     f32,
}

SWITCH_SLOP :: 3

@(private)
Check_Draw :: struct {
	on:    bool,
	mixed: bool,
	mark:  Color,
	tick:  Icon,
	svg:   string,
	inset: f32,
}

@(private)
check_draw :: proc(ui: ^UI, node: ^Node) {
	check := (^Check_Draw)(ui.node_extras[node.extra_idx].draw_data)
	rect := node_rect(node)
	if check.mixed {
		draw_icon(ui, .Minus, rect_inset(rect, 1), check.mark)
	} else if check.on && check.svg != "" {
		draw_svg(ui, rect_inset(rect, check.inset), check.svg, check.mark)
	} else if check.on {
		draw_icon(ui, check.tick, rect_inset(rect, check.inset), check.mark)
	}
}

checkbox :: proc(
	ui: ^UI,
	label: string,
	value: ^bool,
	options: Check = {},
	loc := #caller_location,
) -> Result {
	style := options.style
	if style == nil do style = &ui.styles.checkbox

	id := make_id(ui, loc, options.key)
	interactive := !options.indicator
	result := Result {
		id = id,
	}
	if interactive {
		result = interact_keys(ui, id, .Space)
		if result.clicked && !options.disabled && !options.read_only {
			value^ = !value^
			result.changed = true
			ui.dirty = true
		}
	}

	on := value^
	fill := style.fill
	border := style.border
	mark := style.mark
	if on || options.mixed {
		fill = style.on_fill
		border = style.on_border
	}
	if interactive && press_shown(ui, id) && !options.disabled {
		fill = blend(fill, border, 0.25)
	}

	row_cursor: Cursor = .Default
	if interactive && !options.read_only do row_cursor = .Pointer

	row := Box {
		dir = .Row,
		align = .Center,
		gap = style.gap,
		clickable = interactive,
		focusable = interactive,
		disabled = options.disabled,
		role = .Checkbox,
		cursor = row_cursor,
		focus = {border = {1, 1, 1, 0}},
	}
	if options.disabled {
		look := style.disabled
		if on || options.mixed do look = style.disabled_on

		if look != {} {
			fill = look.fill
			border = look.border
			if look.mark.a > 0 do mark = look.mark
			row.disabled_look = {
				text    = look.text,
				opacity = 1,
			}
		}
	}

	row_idx := enter_node(ui, id, row, click_focus_flags(ui))
	if on && !options.mixed {
		node_a11y_mut(ui, &ui.nodes[row_idx]).states += {.Checked}
	}
	if options.mixed {
		node_a11y_mut(ui, &ui.nodes[row_idx]).states += {.Mixed}
	}
	if options.indicator || options.read_only {
		node_a11y_mut(ui, &ui.nodes[row_idx]).states += {.Read_Only}
	}

	box_idx := add_node(
		ui,
		sub_id(id, 1),
		.Box,
		{
			width = fixed(style.size),
			height = fixed(style.size),
			radius = style.radius,
			fill = fill,
			border = border,
			border_width = style.border_width,
		},
	)

	tick := style.tick
	if tick == .None do tick = .Check

	check := new(Check_Draw, ui.temp)
	check^ = {on, options.mixed, mark, tick, style.tick_svg, style.tick_inset}
	node_set_draw(ui, box_idx, check_draw, check)

	if result.focus_visible do ring_on(ui, box_idx, style.ring)
	if len(label) > 0 do label_text(ui, id, label)

	leave(ui)

	return result
}

@(private)
ring_on :: proc(ui: ^UI, node_idx: i32, ring: Shadow) {
	if ring.color.a == 0 do return
	node := &ui.nodes[node_idx]
	ex := node_extra_mut(ui, node)
	ex.shadow = ring
	node.bits += {.Has_Shadow}
}

@(private)
label_text :: proc(ui: ^UI, id: Id, label: string) {
	add_label_text(ui, sub_id(id, 2), label)
}

@(private)
Switch_Draw :: struct {
	t:     f32,
	style: Switch_Style,
}

@(private)
switch_draw :: proc(ui: ^UI, node: ^Node) {
	switch_data := (^Switch_Draw)(ui.node_extras[node.extra_idx].draw_data)
	style := &switch_data.style
	rect := node_rect(node)
	inset := style.inset
	knob := rect.h - inset * 2
	x := rect.x + inset + switch_data.t * (rect.w - inset * 2 - knob)
	knob_rect := Rect{x, rect.y + inset, knob, knob}

	if style.knob_shadow != {} {
		draw_shadow(ui, knob_rect, style.knob_radius, style.knob_shadow)
	}

	draw_rect(ui, knob_rect, style.knob, style.knob_radius)
}

toggle_switch :: proc(
	ui: ^UI,
	label: string,
	value: ^bool,
	options: Switch = {},
	loc := #caller_location,
) -> Result {
	style := options.style
	if style == nil do style = &ui.styles.toggle

	id := make_id(ui, loc, options.key)
	result := interact_keys(ui, id, .Space)
	locked := options.disabled || options.read_only

	drag, _ := get_state(ui, sub_id(id, 0xd7a9), Switch_Drag)
	if ui.active == id && !locked {
		track := rect_of(ui, sub_id(id, 1))
		travel := max(1, track.w - track.h)
		dx := pointer_pos(ui).x - ui.pointer.press_pos.x
		if ui.pointer.down[.Left] && abs(dx) > SWITCH_SLOP {
			drag.moved = true
		}

		if drag.moved {
			start: f32 = 0
			if value^ do start = 1

			dragged_t := clamp(start + dx / travel, 0, 1)
			if dragged_t != drag.t {
				drag.t = dragged_t
				ui.dirty = true
			}
		}
		if drag.moved && let_go(ui, .Left) {
			result.clicked = false
			if (drag.t >= 0.5) != value^ {
				value^ = !value^
				result.changed = true
			}
			drag.moved = false
		}
	} else {
		drag.moved = false
	}

	if result.clicked && !locked {
		value^ = !value^
		result.changed = true
		ui.dirty = true
	}

	target: f32 = 0
	if value^ do target = 1

	values := [1]f32{target}
	thumb :=
		tween_slice(ui, sub_id(id, 0x5717), values[:], {duration = SWITCH_DURATION, ease = EASE_IN_OUT})[0]
	if drag.moved do thumb = drag.t
	invariant(thumb >= 0 && thumb <= 1, "dui: switch thumb is off its track")

	row_cursor: Cursor = .Default
	if !locked do row_cursor = .Pointer

	row_idx := enter_node(
		ui,
		id,
		{
			dir = .Row,
			align = .Center,
			gap = style.gap,
			clickable = true,
			focusable = true,
			disabled = options.disabled,
			role = .Switch,
			cursor = row_cursor,
			focus = {border = {1, 1, 1, 0}},
		},
		click_focus_flags(ui),
	)
	if value^ {
		node_a11y_mut(ui, &ui.nodes[row_idx]).states += {.Checked}
	}
	if options.read_only {
		node_a11y_mut(ui, &ui.nodes[row_idx]).states += {.Read_Only}
	}

	track := blend(style.off, style.on, thumb)
	track_idx := add_node(
		ui,
		sub_id(id, 1),
		.Box,
		{
			width = fixed(style.width),
			height = fixed(style.height),
			radius = style.radius,
			fill = track,
		},
	)

	switch_data := new(Switch_Draw, ui.temp)
	switch_data^ = {thumb, style^}
	node_set_draw(ui, track_idx, switch_draw, switch_data)

	if result.focus_visible do ring_on(ui, track_idx, style.ring)
	if len(label) > 0 do label_text(ui, id, label)

	leave(ui)

	return result
}

blend :: proc(a, b: Color, t: f32) -> Color {
	k := clamp(t, 0, 1)

	return {
		u8(f32(a.r) + (f32(b.r) - f32(a.r)) * k),
		u8(f32(a.g) + (f32(b.g) - f32(a.g)) * k),
		u8(f32(a.b) + (f32(b.b) - f32(a.b)) * k),
		u8(f32(a.a) + (f32(b.a) - f32(a.a)) * k),
	}
}

Radio_Group :: struct {
	horizontal:     bool,
	disabled:       bool,
	read_only:      bool,
	disabled_items: []int,
	label:          string,
	key:            u64,
	style:          ^Radio_Style,
}

@(private)
radio_dot_draw :: proc(ui: ^UI, node: ^Node) {
	style := (^Radio_Style)(ui.node_extras[node.extra_idx].draw_data)
	rect := node_rect(node)
	dot := rect.w * style.dot_scale
	dot_rect := Rect{rect.x + (rect.w - dot) / 2, rect.y + (rect.h - dot) / 2, dot, dot}
	draw_rect(ui, dot_rect, style.dot, style.dot_radius)
}

radio_group :: proc(
	ui: ^UI,
	value: ^int,
	options: []string,
	group: Radio_Group = {},
	loc := #caller_location,
) -> Result {
	style := group.style
	if style == nil do style = &ui.styles.radio

	id := make_id(ui, loc, group.key)

	group_result: Result
	group_result.id = id

	dir := Dir.Column
	gap := style.column_gap
	if group.horizontal {
		dir = .Row
		gap = style.row_gap
	}
	// A horizontal group wraps rather than overflow when its labels grow, as in a longer translation.
	group_idx := enter_node(
		ui,
		id,
		{
			dir = dir,
			gap = gap,
			wrap = group.horizontal,
			row_gap = style.column_gap,
			role = .Radio_Group,
			label = group.label,
		},
	)
	if group.read_only {
		node_a11y_mut(ui, &ui.nodes[group_idx]).states += {.Read_Only}
	}

	roving_begin(ui, id)

	for option, option_idx in options {
		option_id := sub_id(id, u64(option_idx) + 100)
		item_disabled := group.disabled
		for disabled_idx in group.disabled_items {
			item_disabled ||= disabled_idx == option_idx
		}

		result := interact_keys(ui, option_id, .Space)
		if result.clicked && !item_disabled && !group.read_only && value^ != option_idx {
			value^ = option_idx
			group_result.changed = true
			ui.dirty = true
		}

		selected := value^ == option_idx
		row_idx := enter_node(
			ui,
			option_id,
			{
				dir = .Row,
				align = .Center,
				gap = style.gap,
				clickable = true,
				focusable = true,
				disabled = item_disabled,
				role = .Radio,
				cursor = .Pointer,
				focus = {border = {1, 1, 1, 0}},
			},
			{.Roving_Item} + click_focus_flags(ui),
		)

		if selected {
			node_a11y_mut(ui, &ui.nodes[row_idx]).states += {.Checked}
			mark_stop(ui, option_id)
		}

		border := style.border
		if selected do border = style.on_border
		// A 1 px circle on a 1x screen is all partly covered pixels and reads lighter than its
		// colour, below 3:1 (AX-208); there it gets 1.5 device px. 2x screens keep the style's width.
		border_width := style.border_width
		if border_width > 0 && ui.density > 0 do border_width = max(border_width, 1.5 / ui.density)

		circle_idx := add_node(
			ui,
			sub_id(option_id, 1),
			.Box,
			{
				width = fixed(style.size),
				height = fixed(style.size),
				radius = style.radius,
				fill = style.fill,
				border = border,
				border_width = border_width,
			},
		)
		if selected {
			node_set_draw(ui, circle_idx, radio_dot_draw, new_clone(style^, ui.temp))
		}
		if result.focus_visible do ring_on(ui, circle_idx, style.ring)

		label_text(ui, option_id, option)
		leave(ui)
	}

	moved := roving_end(ui, id, {horizontal = true, vertical = true, loop = true, home_end = true})
	if moved != 0 && !group.disabled && !group.read_only {
		for _, option_idx in options {
			if sub_id(id, u64(option_idx) + 100) == moved && value^ != option_idx {
				value^ = option_idx
				group_result.changed = true
				ui.dirty = true
			}
		}
	}

	leave(ui)

	return group_result
}

Slider :: struct {
	min:        f32,
	max:        f32,
	step:       f32,
	width:      Size,
	disabled:   bool,
	label:      string,
	// What AT reads for the value, like "40 percent"; the number when empty.
	value_text: string,
	key:        u64,
	style:      ^Slider_Style,
	default:    Maybe(f32),
	vertical:   bool,
	value_tip:  bool,
}

@(private)
Slider_Draw :: struct {
	t:        f32,
	vertical: bool,
	style:    Slider_Style,
}

@(private)
Slider_Drag :: struct {
	start:    f32,
	grab:     f32,
	dragging: bool,
	tip:      bool,
	reset:    bool,
}

// Thumb rect along the track, at fraction t from the minimum end.
@(private)
slider_thumb :: proc(rect: Rect, t: f32, thumb: f32, vertical: bool) -> Rect {
	if vertical {
		y := rect.y + (1 - t) * (rect.h - thumb)
		return {rect.x + (rect.w - thumb) / 2, y, thumb, thumb}
	}

	x := rect.x + t * (rect.w - thumb)

	return {x, rect.y + (rect.h - thumb) / 2, thumb, thumb}
}

@(private)
slider_draw :: proc(ui: ^UI, node: ^Node) {
	slider_data := (^Slider_Draw)(ui.node_extras[node.extra_idx].draw_data)
	style := &slider_data.style
	rect := node_rect(node)
	thumb := style.thumb_size
	track_h := style.track_height
	thumb_rect := slider_thumb(rect, slider_data.t, thumb, slider_data.vertical)

	if slider_data.vertical {
		track_x := rect.x + (rect.w - track_h) / 2
		draw_rect(ui, {track_x, rect.y, track_h, rect.h}, style.track, style.track_radius)

		fill_y := thumb_rect.y + thumb / 2
		draw_rect(
			ui,
			{track_x, fill_y, track_h, rect.y + rect.h - fill_y},
			style.fill,
			style.track_radius,
		)
	} else {
		track_y := rect.y + (rect.h - track_h) / 2
		draw_rect(ui, {rect.x, track_y, rect.w, track_h}, style.track, style.track_radius)
		draw_rect(
			ui,
			{rect.x, track_y, thumb_rect.x + thumb / 2 - rect.x, track_h},
			style.fill,
			style.track_radius,
		)
	}

	if ui.focus == node.id && ui.focus_visible {
		spread := style.ring_spread
		ring_rect := Rect {
			thumb_rect.x - spread,
			thumb_rect.y - spread,
			thumb + spread * 2,
			thumb + spread * 2,
		}
		draw_rect(ui, ring_rect, style.ring, style.thumb_radius + spread)
	}

	if style.thumb_shadow != {} {
		draw_shadow(ui, thumb_rect, style.thumb_radius, style.thumb_shadow)
	}

	draw_rect(
		ui,
		thumb_rect,
		style.thumb,
		style.thumb_radius,
		style.thumb_border,
		style.thumb_border_width,
	)
}

SLIDER_GRAB_TAG :: 0x96ab

slider :: proc(
	ui: ^UI,
	value: ^f32,
	options: Slider = {min = 0, max = 100, step = 1},
	loc := #caller_location,
) -> Result {
	style := options.style
	if style == nil do style = &ui.styles.slider

	id := make_id(ui, loc, options.key)
	result := interact(ui, id)

	lo := options.min
	hi := options.max
	if hi <= lo do hi = lo + 1

	step := (hi - lo) / 100
	if options.step > 0 do step = options.step

	big_step := max(step, (hi - lo) / 10)
	snap :: proc(v, lo, step: f32) -> f32 {
		return lo + math.round((v - lo) / step) * step
	}

	old_value := value^
	new_value := clamp(value^, lo, hi)
	drag, _ := get_state(ui, sub_id(id, 0x511d), Slider_Drag)
	rect := result.rect
	thumb := style.thumb_size
	vertical := options.vertical
	along :: proc(p: Vec2, vertical: bool) -> f32 {
		if vertical do return p.y

		return p.x
	}

	track_extent := rect.w
	if vertical do track_extent = rect.h

	track_len := max(1, track_extent - thumb)
	fraction_at :: proc(pos, rect: Rect, track_len, thumb: f32, vertical: bool) -> f32 {
		if vertical {
			return 1 - (pos.y - rect.y - thumb / 2) / track_len
		}

		return (pos.x - rect.x - thumb / 2) / track_len
	}

	if !options.disabled && rect.w > 0 {
		pointer: Vec2
		if ui.active == id do pointer = pointer_local(ui, id)
		if ui.active == id && ui.pointer.pressed[.Left] {
			thumb_t := (new_value - lo) / (hi - lo)
			thumb_rect := slider_thumb(rect, thumb_t, thumb, vertical)
			on_thumb := rect_contains(thumb_rect, pointer)
			centre := rect_center(thumb_rect)
			drag.start = new_value
			drag.dragging = true
			drag.grab = 0
			if on_thumb {
				drag.grab = along(pointer, vertical) - along(centre, vertical)
			}

			drag.reset = on_thumb && ui.pointer.clicks == 2
			if !on_thumb && ui.host.platform == .Windows {
				toward := fraction_at(
					{pointer.x, pointer.y, 0, 0},
					rect,
					track_len,
					thumb,
					vertical,
				)
				if lo + toward * (hi - lo) > new_value {
					new_value += big_step
				} else {
					new_value -= big_step
				}
				drag.dragging = false
			}
		}

		if ui.active == id && drag.dragging {
			if key_pressed(ui, .Escape) {
				new_value = drag.start
				drag.dragging = false
				ui.active = 0
			} else if ui.pointer.down[.Left] {
				append(&ui.rect_reads, Rect_Read{id, rect})
				grabbed_at := Rect{pointer.x, pointer.y, 0, 0}
				if vertical {
					grabbed_at.y -= drag.grab
				} else {
					grabbed_at.x -= drag.grab
				}

				fraction := clamp(fraction_at(grabbed_at, rect, track_len, thumb, vertical), 0, 1)
				new_value = snap(lo + fraction * (hi - lo), lo, step)
				drag.tip = true
			}
		}
		if ui.active != id do drag.dragging = false

		if drag.reset && result.clicked {
			drag.reset = false
			moved := pointer_pos(ui) - ui.pointer.press_pos
			reset, has_default := options.default.?
			if has_default && abs(moved.x) + abs(moved.y) < 3 {
				new_value = reset
			}
		}

		if result.focused {
			before := new_value
			if key_pressed(ui, .Right) || key_pressed(ui, .Up) {
				new_value += step
			}
			if key_pressed(ui, .Left) || key_pressed(ui, .Down) {
				new_value -= step
			}
			if key_pressed(ui, .Right, {.Shift}) ||
			   key_pressed(ui, .Up, {.Shift}) ||
			   key_pressed(ui, .Page_Up) {
				new_value += big_step
			}
			if key_pressed(ui, .Left, {.Shift}) ||
			   key_pressed(ui, .Down, {.Shift}) ||
			   key_pressed(ui, .Page_Down) {
				new_value -= big_step
			}
			if key_pressed(ui, .Home) do new_value = lo
			if key_pressed(ui, .End) do new_value = hi
			if new_value != before do drag.tip = true
		} else if !drag.dragging {
			drag.tip = false
		}

		if ui.a11y_value_id == id {
			if wanted, ok := strconv.parse_f32(ui.a11y_value); ok {
				wanted_value := clamp(wanted, lo, hi)
				new_value = snap(wanted_value, lo, step)
			}
			ui.a11y_value_id = 0
		}
		if ui.a11y_step_id == id {
			new_value += f32(ui.a11y_step) * step
			ui.a11y_step_id = 0
		}
	}

	new_value = clamp(new_value, lo, hi)
	if new_value != old_value {
		value^ = new_value
		result.changed = true
		ui.dirty = true
	}

	length := options.width
	if length == {} do length = grow()

	width := length
	height := fixed(style.height)
	if vertical {
		width = fixed(style.height)
		height = length
	}

	slider_idx := add_node(
		ui,
		id,
		.Box,
		{
			width = width,
			height = height,
			clickable = true,
			focusable = true,
			disabled = options.disabled,
			role = .Slider,
			label = options.label,
			cursor = .Pointer,
			focus = {border = {1, 1, 1, 0}},
			key = options.key,
		},
		{.Drags},
	)

	slider_node := &ui.nodes[slider_idx]
	slider_a11y := node_a11y_mut(ui, slider_node)
	slider_a11y.num = f64(new_value)
	slider_a11y.min = f64(lo)
	slider_a11y.max = f64(hi)
	slider_a11y.value = fmt.aprint(new_value, allocator = ui.temp)
	if vertical do slider_a11y.orientation = .Vertical
	slider_a11y.step = f64(step)
	slider_a11y.value_text = tclone(ui, options.value_text)

	slider_data := new(Slider_Draw, ui.temp)
	slider_data^ = {(new_value - lo) / (hi - lo), vertical, style^}
	node_set_draw(ui, slider_idx, slider_draw, slider_data)

	if options.value_tip && drag.tip && rect.w > 0 {
		// The tip sits by the thumb as last laid out: a slider that moved builds again.
		append(&ui.rect_reads, Rect_Read{id, rect})
		slider_tip(ui, id, slider_thumb(rect, slider_data.t, thumb, vertical), slider_a11y.value)
	}

	ui.last_id = id
	ui.last_node = slider_idx

	return result
}

@(private)
slider_tip :: proc(ui: ^UI, id: Id, thumb: Rect, content: string) {
	style := &ui.styles.tooltip
	tip_box := surface_layer_box(style.surface, fit(), .Tooltip, "")
	tip_box.text = style.text
	layer_options := Layer_Options {
		anchor = {mode = .Rect, rect = thumb, side = .Top, align = .Center, offset = style.offset},
		passthrough = true,
		keep_focus = true,
		box = tip_box,
	}
	tip_id := sub_id(id, 0x71b)

	layer_begin(ui, tip_id, layer_options)
	add_label_text(ui, sub_id(tip_id, 1), content)
	layer_end(ui)
}

// A negative fraction draws an indeterminate bar with no value.
progress :: proc(
	ui: ^UI,
	fraction: f32,
	label: string = "",
	style: ^Progress_Style = nil,
	loc := #caller_location,
) {
	id := make_id(ui, loc)
	if fraction < 0 {
		bar_idx := progress_track(ui, id, .Progress_Bar, label, style)
		info := node_a11y_mut(ui, &ui.nodes[bar_idx])
		info.max = 1
		info.indeterminate = true
		info.states += {.Busy}
		add_node(ui, sub_id(id, 2), .Box, {width = percent(30), height = grow()})
		bar_style := progress_style(ui, style)
		add_node(
			ui,
			sub_id(id, 1),
			.Box,
			{
				width = percent(40),
				height = grow(),
				fill = bar_style.fill,
				radius = bar_style.radius,
			},
		)
		leave(ui)
		return
	}

	bar_idx := progress_track(ui, id, .Progress_Bar, label, style)
	bar_a11y := node_a11y_mut(ui, &ui.nodes[bar_idx])
	bar_a11y.num = f64(fraction)
	bar_a11y.max = 1

	progress_fill(ui, id, clamp(fraction, 0, 1), progress_style(ui, style).fill, style)
	leave(ui)
}

meter :: proc(
	ui: ^UI,
	value: f32,
	min: f32 = 0,
	max: f32 = 100,
	label: string = "",
	style: ^Progress_Style = nil,
	loc := #caller_location,
) {
	id := make_id(ui, loc)
	bar_idx := progress_track(ui, id, .Meter, label, style)
	bar_a11y := node_a11y_mut(ui, &ui.nodes[bar_idx])
	bar_a11y.num = f64(value)
	bar_a11y.min = f64(min)
	bar_a11y.max = f64(max)
	bar_a11y.value = fmt.aprint(value, allocator = ui.temp)

	span: f32 = 1
	if max > min do span = max - min

	progress_fill(ui, id, clamp((value - min) / span, 0, 1), progress_style(ui, style).fill, style)
	leave(ui)
}

@(private)
progress_style :: proc(ui: ^UI, style: ^Progress_Style) -> ^Progress_Style {
	if style != nil do return style

	return &ui.styles.progress
}

@(private)
progress_track :: proc(
	ui: ^UI,
	id: Id,
	role: Role,
	label: string,
	custom: ^Progress_Style,
) -> i32 {
	style := progress_style(ui, custom)
	bar_box := Box {
		dir    = .Row,
		width  = grow(),
		height = fixed(style.height),
		radius = style.radius,
		fill   = style.track,
		clip   = true,
		role   = role,
		label  = label,
	}

	return enter_node(ui, id, bar_box)
}

@(private)
progress_fill :: proc(ui: ^UI, id: Id, fraction: f32, fill: Color, custom: ^Progress_Style) {
	style := progress_style(ui, custom)
	add_node(
		ui,
		sub_id(id, 1),
		.Box,
		{width = percent(fraction * 100), height = grow(), fill = fill, radius = style.radius},
	)
}

badge :: proc(
	ui: ^UI,
	content: string,
	variant: Variant = .Secondary,
	style: ^Badge_Style = nil,
	loc := #caller_location,
) {
	style := style
	if style == nil do style = &ui.styles.badge

	box := variant_box(style.variants[variant])
	box.hover = {}
	box.pressed = {}
	box.padding = style.padding
	box.radius = style.radius
	box.text = merge_style(box.text, style.text)

	id := make_id(ui, loc)
	enter_node(ui, id, box)
	add_label_text(ui, sub_id(id, 1), content)
	leave(ui)
}

kbd :: proc(ui: ^UI, content: string, style: ^Kbd_Style = nil, loc := #caller_location) {
	style := style
	if style == nil do style = &ui.styles.kbd

	id := make_id(ui, loc)

	key_box := Box {
		text = style.text,
	}
	surface_box(&key_box, style.surface)

	enter_node(ui, id, key_box)
	add_label_text(ui, sub_id(id, 1), content)
	leave(ui)
}

// A press on a label focuses the control that follows it.
label :: proc(ui: ^UI, content: string, loc := #caller_location) -> Result {
	result := text(ui, content, style_options(ui.styles.label), loc)
	node_idx := len(ui.nodes) - 1
	if node_idx > 0 && ui.nodes[node_idx].id == result.id {
		ui.nodes[node_idx].flags += {.Hit}
		ui.label_focus = ui.pointer.pressed[.Left] && hot_node(ui) == result.id
	}

	return result
}

muted :: proc(ui: ^UI, content: string, loc := #caller_location) -> Result {
	return text(ui, content, style_options(ui.styles.muted), loc)
}

@(private)
card_end :: proc(ui: ^UI, box: Box, style: ^Card_Style, loc: runtime.Source_Code_Location) {
	leave(ui)
}

@(require_results, deferred_in = card_end)
card :: proc(ui: ^UI, box: Box = {}, style: ^Card_Style = nil, loc := #caller_location) -> bool {
	style := style
	if style == nil do style = &ui.styles.card

	surface := style.surface
	card_box := box
	if card_box.padding == {} do card_box.padding = surface.padding
	if card_box.gap == 0 do card_box.gap = style.gap
	if card_box.fill.a == 0 do card_box.fill = surface.fill
	if card_box.border.a == 0 do card_box.border = surface.border
	if card_box.border_width == 0 do card_box.border_width = surface.border_width
	if card_box.radius == 0 do card_box.radius = surface.radius
	if card_box.shadow == {} do card_box.shadow = surface.shadow

	enter(ui, card_box, loc)

	return true
}

// Enter activates a link, Space doesn't. With a url, right click offers Open and Copy Link Address.
link :: proc(
	ui: ^UI,
	content: string,
	key: u64 = 0,
	style: ^Link_Style = nil,
	disabled := false,
	url := "",
	loc := #caller_location,
) -> Result {
	style := style
	if style == nil do style = &ui.styles.link

	id := make_id(ui, loc, key)
	result := interact_keys(ui, id, .Enter)
	if disabled {
		result.clicked = false
		result.hovered = false
	}

	color := style.color
	if result.hovered do color = style.hover

	link_box := Box {
		clickable = true,
		focusable = true,
		disabled = disabled,
		role = .Link,
		cursor = .Pointer,
		text = {color = color},
	}
	if disabled {
		link_box.cursor = .Default
		link_box.disabled_look = {
			opacity = 0.5,
		}
	}

	link_idx := add_node(ui, id, .Text, link_box)
	set_text(ui, link_idx, content)
	ui.nodes[link_idx].bits -= {.Wrap}
	if result.hovered && style.underline > 0 {
		node_set_draw(ui, link_idx, underline_draw, new_clone(style^, ui.temp))
	}

	ui.last_id = id
	ui.last_node = link_idx
	if url != "" && !disabled {
		if context_menu(ui, {key = u64(id)}) {
			if menu_item(ui, "Open") do result.clicked = true
			if menu_item(ui, "Copy Link Address") && ui.host.clipboard_set != nil {
				ui.host.clipboard_set(ui.host.user, url)
			}
		}
		ui.last_id = id
		ui.last_node = link_idx
	}

	return result
}

@(private)
underline_draw :: proc(ui: ^UI, node: ^Node) {
	nt := node_text(ui, node)
	if nt == nil || nt.layout == nil do return

	style := (^Link_Style)(ui.node_extras[node.extra_idx].draw_data)
	draw_rect(ui, {node.x, node.y + node.h - 2, nt.layout.width, style.underline}, nt.style.color)
}

Disclosure :: struct {
	key:   u64,
	style: ^Disclosure_Style,
}

@(private)
disclosure_end :: proc(
	ui: ^UI,
	title: string,
	open: ^bool,
	options: Disclosure,
	loc: runtime.Source_Code_Location,
	ok: bool,
) {
	if ok {
		// The body may fold itself: what it began with says whether it made the rest inert.
		body_idx := ui.stack[len(ui.stack) - 1]
		if .Inert in ui.nodes[body_idx].flags {
			invariant(ui.inert > 0, "dui: disclosure ends with nothing inert")
			ui.inert -= 1
		}
		leave(ui)
	}
	leave(ui)
}

@(require_results, deferred_in_out = disclosure_end)
disclosure :: proc(
	ui: ^UI,
	title: string,
	open: ^bool,
	options: Disclosure = {},
	loc := #caller_location,
) -> bool {
	style := options.style
	if style == nil do style = &ui.styles.disclosure

	id := make_id(ui, loc, options.key)
	enter_node(ui, sub_id(id, 0xd15), {width = grow()})

	header_id := sub_id(id, 1)
	result := interact(ui, header_id)
	if result.clicked {
		open^ = !open^
		ui.dirty = true
	}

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
			role = .Button,
			hover = {fill = style.hover},
			cursor = .Pointer,
		},
	)

	chevron := Icon.Chevron_Right
	header_a11y := node_a11y_mut(ui, &ui.nodes[header_idx])
	if open^ {
		header_a11y.states += {.Expanded}
		header_a11y.controls = sub_id(id, 2)
		chevron = .Chevron_Down
	} else {
		header_a11y.states += {.Collapsed}
	}
	icon_child(ui, header_id, 2, chevron, style.chevron_size, style.chevron)

	title_idx := add_node(ui, sub_id(header_id, 3), .Text, {text = style.title})
	set_text(ui, title_idx, title)
	leave(ui)

	amount := presence_value(ui, sub_id(id, 0xd16), open^)
	if !open^ && amount <= 0 {
		// The hidden body keeps its children's state, like carets in its fields.
		append(&ui.hidden_states, sub_id(id, 2))
		return false
	}

	body := Box {
		role = .Group,
		label = title,
		width = grow(),
		padding = style.body_padding,
		gap = style.body_gap,
		clip = true,
		transition = {properties = {.Size}},
	}
	if amount < 1 {
		body.opacity = max(amount, MIN_OPACITY)
	}
	if !open^ || amount <= 0 do body.height = fixed(0)

	body_flags: Node_Flags
	if !open^ {
		ui.inert += 1
		body_flags = {.Inert}
	}
	enter_node(ui, sub_id(id, 2), body, body_flags)

	return true
}
