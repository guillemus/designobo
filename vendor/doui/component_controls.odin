package doui

import "base:runtime"
import "core:fmt"
import "core:math"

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
	variant:    Variant,
	size:       Button_Size,
	icon:       Icon,
	icon_svg:   string,
	icon_image: string,
	icon_right: Icon,
	disabled:   bool,
	focusable:  Maybe(bool),
	width:      Size,
	key:        u64,
	label:      string,
	role_name:  string,
	selected:   bool,
	style:      ^Button_Style,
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
button_style :: proc(ui: ^Context, options: Button) -> ^Button_Style {
	if options.style != nil {
		return options.style
	}
	return &ui.styles.button
}

@(private)
button_box :: proc(ui: ^Context, options: Button) -> Box {
	style := button_style(ui, options)
	look := style.variants[options.variant]
	box := variant_box(look)
	if options.selected {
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
	box.height = fixed(metrics.height)
	box.width = options.width
	if options.size == .Icon && options.width == {} {
		box.width = fixed(metrics.height)
	}
	box.padding = {metrics.padding, 0, metrics.padding, 0}
	box.radius = style.radius
	box.clickable = true
	box.focusable = options.focusable.? or_else true
	box.disabled = options.disabled
	box.disabled_look = style.disabled
	box.cursor = .Pointer
	box.role = .Button
	box.label = options.label
	box.role_name = options.role_name
	box.text = merge_style(box.text, style.text)
	box.key = options.key
	return box
}

button :: proc(ui: ^Context, label: string, options: Button = {}, loc := #caller_location) -> Result {
	id := make_id(ui, loc, options.key)
	result := interact(ui, id)

	box := button_box(ui, options)
	if len(box.label) == 0 && len(label) == 0 && options.icon != .None {
		box.label = fmt.tprint(options.icon)
	}
	enter_node(ui, id, box)
	icon_size := button_style(ui, options).icon_size
	icon_source(ui, id, 1, options.icon, options.icon_svg, options.icon_image, icon_size)

	if len(label) > 0 {
		label_idx := add_node(ui, sub_id(id, 2), .Text, {})
		label_node := &ui.nodes[label_idx]
		label_node.text = tclone(ui, label)
		label_node.a11y.label = label_node.text
	}

	if options.icon_right != .None {
		icon_child(ui, id, 3, options.icon_right, icon_size)
	}

	leave(ui)
	return result
}

icon_button :: proc(ui: ^Context, icon: Icon, label: string, options: Button = {}, loc := #caller_location) -> Result {
	icon_options := options
	icon_options.icon = icon
	icon_options.size = .Icon
	icon_options.label = label
	if icon_options.variant == .Default {
		icon_options.variant = .Ghost
	}
	return button(ui, "", icon_options, loc)
}

@(private)
button_custom_end :: proc(ui: ^Context, options: Button, loc: runtime.Source_Code_Location) {
	leave(ui)
}

@(require_results, deferred_in = button_custom_end)
button_box_begin :: proc(ui: ^Context, options: Button, loc := #caller_location) -> bool {
	id := make_id(ui, loc, options.key)
	enter_node(ui, id, button_box(ui, options))
	return true
}

Check :: struct {
	disabled:  bool,
	indicator: bool,
	key:       u64,
	mixed:     bool,
	style:     ^Check_Style,
}

Switch :: struct {
	disabled: bool,
	key:      u64,
	style:    ^Switch_Style,
}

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
check_draw :: proc(ui: ^Context, node: ^Node) {
	check := (^Check_Draw)(node.draw_data)
	rect := node_rect(node)
	if check.mixed {
		draw_icon(ui, .Minus, rect_inset(rect, 1), check.mark)
	} else if check.on && check.svg != "" {
		draw_svg(ui, rect_inset(rect, check.inset), check.svg, check.mark)
	} else if check.on {
		draw_icon(ui, check.tick, rect_inset(rect, check.inset), check.mark)
	}
}

checkbox :: proc(ui: ^Context, label: string, value: ^bool, options: Check = {}, loc := #caller_location) -> Result {
	style := options.style
	if style == nil {
		style = &ui.styles.checkbox
	}
	id := make_id(ui, loc, options.key)
	interactive := !options.indicator
	result := Result {
		id = id,
	}
	if interactive {
		result = interact(ui, id)
		if result.clicked && !options.disabled {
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

	row := Box {
		dir = .Row,
		align = .Center,
		gap = style.gap,
		clickable = interactive,
		focusable = interactive,
		disabled = options.disabled,
		role = .Checkbox,
		cursor = interactive ? .Pointer : .Default,
		focus = {border = {1, 1, 1, 0}},
	}
	if options.disabled {
		look := style.disabled
		if on || options.mixed {
			look = style.disabled_on
		}
		if look != {} {
			fill = look.fill
			border = look.border
			if look.mark.a > 0 {
				mark = look.mark
			}
			row.disabled_look = {
				text    = look.text,
				opacity = 1,
			}
		}
	}

	row_idx := enter_node(ui, id, row)
	if on && !options.mixed {
		ui.nodes[row_idx].a11y.states += {.Checked}
	}
	if options.mixed {
		ui.nodes[row_idx].a11y.states += {.Mixed}
	}
	if options.indicator {
		ui.nodes[row_idx].a11y.states += {.Read_Only}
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
	if tick == .None {
		tick = .Check
	}
	check := new(Check_Draw, ui.temp)
	check^ = {on, options.mixed, mark, tick, style.tick_svg, style.tick_inset}
	ui.nodes[box_idx].draw = check_draw
	ui.nodes[box_idx].draw_data = check

	if result.focus_visible {
		ring_on(ui, box_idx, style.ring)
	}
	if len(label) > 0 {
		label_text(ui, id, label)
	}

	leave(ui)
	return result
}

@(private)
ring_on :: proc(ui: ^Context, node_idx: i32, ring: Shadow) {
	ui.nodes[node_idx].box.shadow = ring
}

@(private)
label_text :: proc(ui: ^Context, id: Id, label: string) {
	label_idx := add_node(ui, sub_id(id, 2), .Text, {})
	set_text(ui, label_idx, label)
	ui.nodes[label_idx].wrap = false
}

@(private)
Switch_Draw :: struct {
	t:     f32,
	style: Switch_Style,
}

@(private)
switch_draw :: proc(ui: ^Context, node: ^Node) {
	switch_data := (^Switch_Draw)(node.draw_data)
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
	ui: ^Context,
	label: string,
	value: ^bool,
	options: Switch = {},
	loc := #caller_location,
) -> Result {
	style := options.style
	if style == nil {
		style = &ui.styles.toggle
	}
	id := make_id(ui, loc, options.key)
	result := interact(ui, id)
	if result.clicked && !options.disabled {
		value^ = !value^
		result.changed = true
		ui.dirty = true
	}

	target: f32 = 0
	if value^ {
		target = 1
	}
	values := [1]f32{target}
	thumb := tween_slice(ui, sub_id(id, 0x5717), values[:], {duration = SWITCH_DURATION, ease = EASE_IN_OUT})[0]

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
			cursor = .Pointer,
			focus = {border = {1, 1, 1, 0}},
		},
	)
	if value^ {
		ui.nodes[row_idx].a11y.states += {.Checked}
	}

	track := blend(style.off, style.on, thumb)
	track_idx := add_node(
		ui,
		sub_id(id, 1),
		.Box,
		{width = fixed(style.width), height = fixed(style.height), radius = style.radius, fill = track},
	)

	switch_data := new(Switch_Draw, ui.temp)
	switch_data^ = {thumb, style^}
	ui.nodes[track_idx].draw = switch_draw
	ui.nodes[track_idx].draw_data = switch_data

	if result.focus_visible {
		ring_on(ui, track_idx, style.ring)
	}
	if len(label) > 0 {
		label_text(ui, id, label)
	}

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
	horizontal: bool,
	disabled:   bool,
	label:      string,
	key:        u64,
	style:      ^Radio_Style,
}

@(private)
radio_dot_draw :: proc(ui: ^Context, node: ^Node) {
	style := (^Radio_Style)(node.draw_data)
	rect := node_rect(node)
	dot := rect.w * style.dot_scale
	dot_rect := Rect{rect.x + (rect.w - dot) / 2, rect.y + (rect.h - dot) / 2, dot, dot}
	draw_rect(ui, dot_rect, style.dot, style.dot_radius)
}

radio_group :: proc(
	ui: ^Context,
	value: ^int,
	options: []string,
	group: Radio_Group = {},
	loc := #caller_location,
) -> Result {
	style := group.style
	if style == nil {
		style = &ui.styles.radio
	}
	id := make_id(ui, loc, group.key)

	group_result: Result
	group_result.id = id

	dir := Dir.Column
	gap := style.column_gap
	if group.horizontal {
		dir = .Row
		gap = style.row_gap
	}
	enter_node(ui, id, {dir = dir, gap = gap, role = .Radio_Group, label = group.label})
	roving_begin(ui, id)

	for option, option_idx in options {
		option_id := sub_id(id, u64(option_idx) + 100)
		result := interact(ui, option_id)
		if result.clicked && !group.disabled && value^ != option_idx {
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
				disabled = group.disabled,
				role = .Radio,
				cursor = .Pointer,
				focus = {border = {1, 1, 1, 0}},
			},
			{.Roving_Item},
		)
		if selected {
			ui.nodes[row_idx].a11y.states += {.Checked}
			mark_stop(ui, option_id)
		}

		border := style.border
		if selected {
			border = style.on_border
		}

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
				border_width = style.border_width,
			},
		)
		if selected {
			ui.nodes[circle_idx].draw = radio_dot_draw
			ui.nodes[circle_idx].draw_data = new_clone(style^, ui.temp)
		}
		if result.focus_visible {
			ring_on(ui, circle_idx, style.ring)
		}

		label_text(ui, option_id, option)
		leave(ui)
	}

	moved := roving_end(ui, id, {horizontal = true, vertical = true, loop = true})
	if moved != 0 && !group.disabled {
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
	min:      f32,
	max:      f32,
	step:     f32,
	width:    Size,
	disabled: bool,
	label:    string,
	key:      u64,
	style:    ^Slider_Style,
}

@(private)
Slider_Draw :: struct {
	t:     f32,
	style: Slider_Style,
}

@(private)
slider_draw :: proc(ui: ^Context, node: ^Node) {
	slider_data := (^Slider_Draw)(node.draw_data)
	style := &slider_data.style
	rect := node_rect(node)
	thumb := style.thumb_size
	track_h := style.track_height

	track_y := rect.y + (rect.h - track_h) / 2
	draw_rect(ui, {rect.x, track_y, rect.w, track_h}, style.track, style.track_radius)

	thumb_x := rect.x + slider_data.t * (rect.w - thumb)
	draw_rect(ui, {rect.x, track_y, thumb_x + thumb / 2 - rect.x, track_h}, style.fill, style.track_radius)

	thumb_y := rect.y + (rect.h - thumb) / 2
	if ui.focus == node.id && ui.focus_visible {
		spread := style.ring_spread
		ring_rect := Rect{thumb_x - spread, thumb_y - spread, thumb + spread * 2, thumb + spread * 2}
		draw_rect(ui, ring_rect, style.ring, style.thumb_radius + spread)
	}

	thumb_rect := Rect{thumb_x, thumb_y, thumb, thumb}
	if style.thumb_shadow != {} {
		draw_shadow(ui, thumb_rect, style.thumb_radius, style.thumb_shadow)
	}
	draw_rect(ui, thumb_rect, style.thumb, style.thumb_radius, style.thumb_border, style.thumb_border_width)
}

slider :: proc(
	ui: ^Context,
	value: ^f32,
	options: Slider = {min = 0, max = 100, step = 1},
	loc := #caller_location,
) -> Result {
	style := options.style
	if style == nil {
		style = &ui.styles.slider
	}
	id := make_id(ui, loc, options.key)
	result := interact(ui, id)

	lo := options.min
	hi := options.max
	if hi <= lo {
		hi = lo + 1
	}

	step := (hi - lo) / 100
	if options.step > 0 {
		step = options.step
	}

	old_value := value^
	new_value := clamp(value^, lo, hi)

	if !options.disabled {
		if ui.active == id && ui.pointer.down[.Left] && result.rect.w > 0 {
			thumb := style.thumb_size
			track_w := max(1, result.rect.w - thumb)
			fraction := clamp((ui.pointer.pos.x - result.rect.x - thumb / 2) / track_w, 0, 1)
			new_value = lo + fraction * (hi - lo)
			new_value = lo + math.round((new_value - lo) / step) * step
		}

		if result.focused {
			big_step := max(step, (hi - lo) / 10)
			if key_pressed(ui, .Right) || key_pressed(ui, .Up) {
				new_value += step
			}
			if key_pressed(ui, .Left) || key_pressed(ui, .Down) {
				new_value -= step
			}
			if key_pressed(ui, .Page_Up) {
				new_value += big_step
			}
			if key_pressed(ui, .Page_Down) {
				new_value -= big_step
			}
			if key_pressed(ui, .Home) {
				new_value = lo
			}
			if key_pressed(ui, .End) {
				new_value = hi
			}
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

	width := options.width
	if width == {} {
		width = grow()
	}

	slider_idx := add_node(
		ui,
		id,
		.Box,
		{
			width = width,
			height = fixed(style.height),
			clickable = true,
			focusable = true,
			disabled = options.disabled,
			role = .Slider,
			label = options.label,
			cursor = .Pointer,
			focus = {border = {1, 1, 1, 0}},
			key = options.key,
		},
	)

	node := &ui.nodes[slider_idx]
	node.a11y.num = f64(new_value)
	node.a11y.min = f64(lo)
	node.a11y.max = f64(hi)
	node.a11y.value = fmt.aprint(new_value, allocator = ui.temp)

	slider_data := new(Slider_Draw, ui.temp)
	slider_data^ = {(new_value - lo) / (hi - lo), style^}
	node.draw = slider_draw
	node.draw_data = slider_data

	ui.last_id = id
	ui.last_node = slider_idx
	return result
}

progress :: proc(
	ui: ^Context,
	fraction: f32,
	label: string = "",
	style: ^Progress_Style = nil,
	loc := #caller_location,
) {
	style := style
	if style == nil {
		style = &ui.styles.progress
	}
	id := make_id(ui, loc)

	bar_box := Box {
		width  = grow(),
		height = fixed(style.height),
		radius = style.radius,
		fill   = style.track,
		clip   = true,
		role   = .Slider,
		label  = label,
	}
	bar_idx := enter_node(ui, id, bar_box)

	node := &ui.nodes[bar_idx]
	node.a11y.num = f64(fraction)
	node.a11y.max = 1
	node.a11y.states += {.Read_Only}

	fill_width := percent(clamp(fraction, 0, 1) * 100)
	add_node(ui, sub_id(id, 1), .Box, {width = fill_width, height = grow(), fill = style.fill, radius = style.radius})
	leave(ui)
}

badge :: proc(
	ui: ^Context,
	content: string,
	variant: Variant = .Secondary,
	style: ^Badge_Style = nil,
	loc := #caller_location,
) {
	style := style
	if style == nil {
		style = &ui.styles.badge
	}
	box := variant_box(style.variants[variant])
	box.hover = {}
	box.pressed = {}
	box.padding = style.padding
	box.radius = style.radius
	box.text = merge_style(box.text, style.text)

	id := make_id(ui, loc)
	enter_node(ui, id, box)
	text_idx := add_node(ui, sub_id(id, 1), .Text, {})
	set_text(ui, text_idx, content)
	ui.nodes[text_idx].wrap = false
	leave(ui)
}

kbd :: proc(ui: ^Context, content: string, style: ^Kbd_Style = nil, loc := #caller_location) {
	style := style
	if style == nil {
		style = &ui.styles.kbd
	}
	id := make_id(ui, loc)

	key_box := Box {
		text = style.text,
	}
	surface_box(&key_box, style.surface)
	enter_node(ui, id, key_box)
	text_idx := add_node(ui, sub_id(id, 1), .Text, {})
	set_text(ui, text_idx, content)
	ui.nodes[text_idx].wrap = false
	leave(ui)
}

label :: proc(ui: ^Context, content: string, loc := #caller_location) -> Result {
	return text(ui, content, style_options(ui.styles.label), loc)
}

muted :: proc(ui: ^Context, content: string, loc := #caller_location) -> Result {
	return text(ui, content, style_options(ui.styles.muted), loc)
}

@(private)
card_end :: proc(ui: ^Context, box: Box, style: ^Card_Style, loc: runtime.Source_Code_Location) {
	leave(ui)
}

@(require_results, deferred_in = card_end)
card :: proc(ui: ^Context, box: Box = {}, style: ^Card_Style = nil, loc := #caller_location) -> bool {
	style := style
	if style == nil {
		style = &ui.styles.card
	}
	surface := style.surface
	card_box := box
	if card_box.padding == {} {
		card_box.padding = surface.padding
	}
	if card_box.gap == 0 {
		card_box.gap = style.gap
	}
	if card_box.fill.a == 0 {
		card_box.fill = surface.fill
	}
	if card_box.border.a == 0 {
		card_box.border = surface.border
	}
	if card_box.border_width == 0 {
		card_box.border_width = surface.border_width
	}
	if card_box.radius == 0 {
		card_box.radius = surface.radius
	}
	if card_box.shadow == {} {
		card_box.shadow = surface.shadow
	}

	enter(ui, card_box, loc)
	return true
}

link :: proc(
	ui: ^Context,
	content: string,
	key: u64 = 0,
	style: ^Link_Style = nil,
	loc := #caller_location,
) -> Result {
	style := style
	if style == nil {
		style = &ui.styles.link
	}
	id := make_id(ui, loc, key)
	result := interact(ui, id)

	color := style.color
	if result.hovered {
		color = style.hover
	}

	link_box := Box {
		clickable = true,
		focusable = true,
		role = .Link,
		cursor = .Pointer,
		text = {color = color},
	}
	link_idx := add_node(ui, id, .Text, link_box)
	set_text(ui, link_idx, content)
	ui.nodes[link_idx].wrap = false
	if result.hovered && style.underline > 0 {
		ui.nodes[link_idx].draw = underline_draw
		ui.nodes[link_idx].draw_data = new_clone(style^, ui.temp)
	}

	ui.last_id = id
	ui.last_node = link_idx
	return result
}

@(private)
underline_draw :: proc(ui: ^Context, node: ^Node) {
	if node.layout == nil do return

	style := (^Link_Style)(node.draw_data)
	draw_rect(ui, {node.x, node.y + node.h - 2, node.layout.width, style.underline}, node.style.color)
}

Disclosure :: struct {
	key:   u64,
	style: ^Disclosure_Style,
}

@(private)
disclosure_end :: proc(
	ui: ^Context,
	title: string,
	open: ^bool,
	options: Disclosure,
	loc: runtime.Source_Code_Location,
	ok: bool,
) {
	if ok {
		if !open^ {
			ui.inert -= 1
		}
		leave(ui)
	}
	leave(ui)
}

@(require_results, deferred_in_out = disclosure_end)
disclosure :: proc(
	ui: ^Context,
	title: string,
	open: ^bool,
	options: Disclosure = {},
	loc := #caller_location,
) -> bool {
	style := options.style
	if style == nil {
		style = &ui.styles.disclosure
	}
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
	if open^ {
		ui.nodes[header_idx].a11y.states += {.Expanded}
		chevron = .Chevron_Down
	} else {
		ui.nodes[header_idx].a11y.states += {.Collapsed}
	}
	icon_child(ui, header_id, 2, chevron, style.chevron_size, style.chevron)

	title_idx := add_node(ui, sub_id(header_id, 3), .Text, {text = style.title})
	set_text(ui, title_idx, title)
	leave(ui)

	amount := presence_value(ui, sub_id(id, 0xd16), open^)
	if !open^ && amount <= 0 {
		return false
	}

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
	if !open^ || amount <= 0 {
		body.height = fixed(0)
	}
	if !open^ {
		ui.inert += 1
	}
	enter_node(ui, sub_id(id, 2), body)
	return true
}
