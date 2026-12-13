package dui

import "base:runtime"

Text_Options :: struct {
	size:            f32,
	color:           Color,
	weight:          Weight,
	font:            Font,
	mono:            bool,
	line_height:     f32,
	nowrap:          bool,
	ellipsis:        bool,
	align:           Align,
	dir:             Text_Dir,
	selectable:      bool,
	no_context_menu: bool,
	width:           Size,
	role:            Role,
	role_name:       string,
	key:             u64,
}

@(private)
parent_index :: #force_inline proc(ui: ^UI) -> i32 {
	n := len(ui.stack)
	if n == 0 do return -1

	return ui.stack[n - 1]
}

current_node :: #force_inline proc(ui: ^UI) -> ^Node {
	node_idx := parent_index(ui)
	if node_idx < 0 do return nil

	return &ui.nodes[node_idx]
}

current_id :: #force_inline proc(ui: ^UI) -> Id {
	node := current_node(ui)
	if node == nil do return 0

	return node.id
}

@(private)
current_text_style :: #force_inline proc(ui: ^UI) -> Text_Style {
	n := len(ui.style_stack)
	if n == 0 do return ui.styles.text

	return ui.style_stack[n - 1]
}

@(private)
node_extra :: #force_inline proc(ui: ^UI, node: ^Node) -> ^Node_Extra {
	if node.extra_idx < 0 do return nil

	return &ui.node_extras[node.extra_idx]
}

@(private)
node_extra_mut :: proc(ui: ^UI, node: ^Node) -> ^Node_Extra {
	if node.extra_idx < 0 {
		idx := i32(len(ui.node_extras))
		append(&ui.node_extras, Node_Extra{})
		node.extra_idx = idx
	}
	return &ui.node_extras[node.extra_idx]
}

@(private)
node_text :: #force_inline proc(ui: ^UI, node: ^Node) -> ^Node_Text {
	if node.text_idx < 0 do return nil

	return &ui.node_texts[node.text_idx]
}

@(private)
node_text_mut :: proc(ui: ^UI, node: ^Node) -> ^Node_Text {
	if node.text_idx < 0 {
		idx := i32(len(ui.node_texts))
		append(&ui.node_texts, Node_Text{})
		node.text_idx = idx
	}
	return &ui.node_texts[node.text_idx]
}

@(private)
node_a11y :: #force_inline proc(ui: ^UI, node: ^Node) -> ^A11y_Info {
	if node.a11y_idx < 0 do return nil

	return &ui.node_a11ys[node.a11y_idx]
}

@(private)
node_a11y_mut :: proc(ui: ^UI, node: ^Node) -> ^A11y_Info {
	if node.a11y_idx < 0 {
		idx := i32(len(ui.node_a11ys))
		info := A11y_Info {
			role  = node.role,
			label = node_box_label(ui, node),
		}
		if node.kind == .Text && node.text_idx >= 0 && info.label == "" {
			info.label = ui.node_texts[node.text_idx].text
		}
		if .Disabled in node.flags do info.states += {.Disabled}
		append(&ui.node_a11ys, info)
		node.a11y_idx = idx
	}
	return &ui.node_a11ys[node.a11y_idx]
}

@(private)
node_role :: #force_inline proc(ui: ^UI, node: ^Node) -> Role {
	if node.a11y_idx >= 0 do return ui.node_a11ys[node.a11y_idx].role

	return node.role
}

@(private)
node_box_label :: #force_inline proc(ui: ^UI, node: ^Node) -> string {
	if .Has_Label not_in node.bits do return ""

	return ui.node_extras[node.extra_idx].label
}

@(private)
node_a11y_label :: #force_inline proc(ui: ^UI, node: ^Node) -> string {
	if node.a11y_idx >= 0 do return ui.node_a11ys[node.a11y_idx].label
	if node.kind == .Text && node.text_idx >= 0 do return ui.node_texts[node.text_idx].text
	return node_box_label(ui, node)
}

@(private)
node_width :: #force_inline proc(ui: ^UI, node: ^Node) -> Size {
	if .Has_Bounds not_in node.bits {
		return {kind = node.width_kind, value = node.width_val}
	}
	ex := &ui.node_extras[node.extra_idx]
	return {kind = node.width_kind, value = node.width_val, min = ex.min_w, max = ex.max_w}
}

@(private)
node_height :: #force_inline proc(ui: ^UI, node: ^Node) -> Size {
	if .Has_Bounds not_in node.bits {
		return {kind = node.height_kind, value = node.height_val}
	}
	ex := &ui.node_extras[node.extra_idx]
	return {kind = node.height_kind, value = node.height_val, min = ex.min_h, max = ex.max_h}
}

@(private)
node_style :: #force_inline proc(ui: ^UI, node: ^Node) -> Text_Style {
	if node.text_idx >= 0 do return ui.node_texts[node.text_idx].style
	if node.extra_idx >= 0 do return ui.node_extras[node.extra_idx].style
	return ui.styles.text
}

@(private)
node_set_draw :: proc(ui: ^UI, node_idx: i32, draw: proc(ui: ^UI, node: ^Node), draw_data: rawptr) {
	node := &ui.nodes[node_idx]
	ex := node_extra_mut(ui, node)
	ex.draw = draw
	ex.draw_data = draw_data
	if ex.style == {} {
		ex.style = current_text_style(ui)
	}
	node.bits += {.Has_Draw}
}

@(private)
node_set_width :: #force_inline proc(ui: ^UI, node: ^Node, size: Size) {
	node.width_kind = size.kind
	node.width_val = size.value
	if size.min != 0 || size.max != 0 {
		ex := node_extra_mut(ui, node)
		ex.min_w = size.min
		ex.max_w = size.max
		node.bits += {.Has_Bounds}
	} else if .Has_Bounds in node.bits {
		ex := &ui.node_extras[node.extra_idx]
		ex.min_w = 0
		ex.max_w = 0
	}
}

@(private)
node_set_height :: #force_inline proc(ui: ^UI, node: ^Node, size: Size) {
	node.height_kind = size.kind
	node.height_val = size.value
	if size.min != 0 || size.max != 0 {
		ex := node_extra_mut(ui, node)
		ex.min_h = size.min
		ex.max_h = size.max
		node.bits += {.Has_Bounds}
	} else if .Has_Bounds in node.bits {
		ex := &ui.node_extras[node.extra_idx]
		ex.min_h = 0
		ex.max_h = 0
	}
}

@(private)
alloc_child :: #force_inline proc(ui: ^UI, parent: i32) -> i32 {
	new_node_idx := i32(len(ui.nodes))
	if int(new_node_idx) == cap(ui.nodes) {
		reserve(&ui.nodes, max(cap(ui.nodes) * 2, 1024))
	}
	non_zero_resize(&ui.nodes, int(new_node_idx) + 1)

	new_node := &ui.nodes[new_node_idx]
	new_node^ = Node {
		parent    = parent,
		first     = -1,
		last      = -1,
		next      = -1,
		end       = new_node_idx,
		extra_idx = -1,
		text_idx  = -1,
		a11y_idx  = -1,
	}

	if parent >= 0 {
		parent_node := &ui.nodes[parent]
		if parent_node.last >= 0 {
			ui.nodes[parent_node.last].next = new_node_idx
		} else {
			parent_node.first = new_node_idx
		}
		parent_node.last = new_node_idx
	}

	return new_node_idx
}

@(private)
alloc_linked_child :: #force_inline proc(ui: ^UI, parent: i32) -> i32 {
	if parent >= 0 && .Grid in ui.nodes[parent].flags {
		split_grid_run(ui, parent)
	}
	return alloc_child(ui, parent)
}

@(private)
finish_linked_child :: #force_inline proc(ui: ^UI, parent: i32, new_node_idx: i32) {
	if parent >= 0 && .Grid in ui.nodes[parent].flags {
		advance_grid_column(ui, parent, new_node_idx)
	}
	new_flags := ui.nodes[new_node_idx].flags
	if .Focusable in new_flags && (.Disabled not_in new_flags || .Focus_Disabled in new_flags) {
		register_focus(ui, new_node_idx)
	}
}

@(private)
resolve_text_style :: #force_inline proc(ui: ^UI, parent: i32, box_text: Text_Style) -> Text_Style {
	if parent < 0 do return box_text

	base := current_text_style(ui)
	if box_text == {} do return base

	text_style := box_text
	if ui.system.text_scale != 1 {
		text_style.size *= ui.system.text_scale
		text_style.line_height *= ui.system.text_scale
	}
	return merge_style(base, text_style)
}

add_node :: #force_inline proc(ui: ^UI, id: Id, kind: Node_Kind, box: Box, extra: Node_Flags = {}) -> i32 {
	idx, style := add_node_ptr(ui, id, kind, box, extra)
	if kind == .Box && style != current_text_style(ui) {
		node_extra_mut(ui, &ui.nodes[idx]).style = style
	}
	return idx
}

@(private)
add_node_ptr :: proc(
	ui: ^UI,
	id: Id,
	kind: Node_Kind,
	#by_ptr box: Box,
	extra_flags: Node_Flags = {},
	dir_override: Maybe(Dir) = nil,
	default_grid := false,
) -> (
	node_idx: i32,
	style: Text_Style,
) {
	assert(ui.in_frame, "dui: add nodes between begin and end")
	parent := parent_index(ui)

	has_disabled_look := false
	disabled_look_override: Look
	if box.disabled && box.disabled_look != {} {
		has_disabled_look = true
		disabled_look_override = box.disabled_look
	}

	style = resolve_text_style(ui, parent, box.text)
	if has_disabled_look && disabled_look_override.text.a > 0 {
		style.color = disabled_look_override.text
	}

	flags := extra_flags
	if box.clickable do flags += {.Clickable, .Hit}
	if box.block_pointer do flags += {.Hit}
	if box.focusable do flags += {.Focusable, .Hit}
	if box.disabled {
		flags += {.Disabled}
		flags -= {.Clickable}
	}
	if box.clip do flags += {.Clip}
	if box.hidden do flags += {.Hidden_A11y}

	has_hover := !has_disabled_look && box.hover != {}
	has_pressed := !has_disabled_look && box.pressed != {}
	has_focus := !has_disabled_look && box.focus != {}
	if has_hover || has_pressed || box.cursor != .Default {
		flags += {.Hit}
	}
	fill_min := box.fill_min
	if default_grid && len(box.columns) == 0 && fill_min == 0 {
		fill_min = 200
	}
	if len(box.columns) > 0 || fill_min > 0 {
		flags += {.Grid}
	}
	if ui.inert > 0 {
		flags -= {.Hit, .Clickable, .Focusable}
		flags += {.Hidden_A11y}
	}

	node_idx = alloc_linked_child(ui, parent)
	node := &ui.nodes[node_idx]
	node.id = id
	node.kind = kind
	node.flags = flags
	node.dir = dir_override.? or_else box.dir
	node.align = box.align
	node.justify = box.justify
	node.position = box.position
	node.width_kind = box.width.kind
	node.width_val = box.width.value
	node.height_kind = box.height.kind
	node.height_val = box.height.value
	node.gap = box.gap
	node.pad = box.padding
	node.cursor = box.cursor
	node.role = box.role

	bits: Node_Bits
	if box.wrap do bits += {.Wrap}
	if box.clip do bits += {.Clip}
	if box.border_above do bits += {.Border_Above}
	if box.select_text do bits += {.Select_Text}
	if has_disabled_look do bits += {.Has_Disabled_Look}
	if has_focus do bits += {.Has_Focus_Look}
	if box.material != .None do bits += {.Has_Material}
	node.bits = bits

	// Apply disabled look overrides to effective fill/border/opacity/gradient if set.
	eff_fill := box.fill
	eff_border := box.border
	eff_border_width := box.border_width
	eff_opacity := box.opacity
	has_gradient := box.gradient.count > 0
	if has_disabled_look {
		if disabled_look_override.fill.a > 0 do eff_fill = disabled_look_override.fill
		if disabled_look_override.gradient.count > 0 do has_gradient = true
		if disabled_look_override.border.a > 0 do eff_border = disabled_look_override.border
		if disabled_look_override.border_width > 0 do eff_border_width = disabled_look_override.border_width
		if disabled_look_override.opacity > 0 do eff_opacity = disabled_look_override.opacity
	}

	node.fill = eff_fill
	node.border = eff_border
	node.radius = box.radius
	node.border_width = eff_border_width

	has_transition := box.transition != {}
	has_states := has_hover || has_pressed || has_focus
	if has_states || has_transition {
		eff_gradient := box.gradient
		if has_disabled_look && disabled_look_override.gradient.count > 0 {
			eff_gradient = disabled_look_override.gradient
		}
		look_text := resolve_look_ptr(
			ui,
			node,
			id,
			box,
			&style,
			eff_fill,
			eff_border,
			eff_border_width,
			eff_opacity,
			&eff_gradient,
			has_hover,
			has_pressed,
			has_focus,
			has_transition,
		)
		if look_text.a > 0 do style.color = look_text
	} else {
		// Fast path: no interactive states or transition. Only allocate Node_Extra if cold fields exist.
		if has_gradient {
			ex := node_extra_mut(ui, node)
			ex.gradient = disabled_look_override.gradient if (has_disabled_look && disabled_look_override.gradient.count > 0) else box.gradient
			node.bits += {.Has_Gradient}
		}
		if eff_opacity > 0 && eff_opacity < 1 {
			ex := node_extra_mut(ui, node)
			ex.opacity = eff_opacity
			node.bits += {.Has_Opacity}
		}
		if box.shadow.color.a > 0 {
			ex := node_extra_mut(ui, node)
			ex.shadow = box.shadow
			node.bits += {.Has_Shadow}
		}
		if box.translate != {} {
			ex := node_extra_mut(ui, node)
			ex.translate = box.translate
			node.bits += {.Has_Translate}
		}
		if box.transform != {} && transform_set(box.transform) {
			ex := node_extra_mut(ui, node)
			ex.transform = box.transform
			node.bits += {.Has_Transform}
		}
	}

	// Cold layout/paint fields — only allocate Node_Extra if actually used!
	if box.width.min != 0 || box.width.max != 0 || box.height.min != 0 || box.height.max != 0 {
		ex := node_extra_mut(ui, node)
		ex.min_w = box.width.min
		ex.max_w = box.width.max
		ex.min_h = box.height.min
		ex.max_h = box.height.max
		node.bits += {.Has_Bounds}
	}
	if box.border_sides != {} || box.border_style != .Solid {
		ex := node_extra_mut(ui, node)
		ex.border_sides = box.border_sides
		ex.border_style = box.border_style
		node.bits += {.Has_Border_Sides}
	}
	if box.position == .Absolute && (box.offset != {} || box.anchor != {} || box.pivot != {}) {
		ex := node_extra_mut(ui, node)
		ex.offset = box.offset
		ex.anchor = box.anchor
		ex.pivot = box.pivot
	}
	if box.span != 0 || box.row_gap != 0 || fill_min != 0 || len(box.columns) > 0 {
		ex := node_extra_mut(ui, node)
		ex.span = i32(box.span)
		ex.row_gap = box.row_gap
		ex.fill_min = fill_min
		if len(box.columns) > 0 {
			columns := make([]Size, len(box.columns), ui.temp)
			copy(columns, box.columns)
			ex.columns = columns
		}
	}
	if len(box.label) > 0 {
		ex := node_extra_mut(ui, node)
		ex.label = tclone(ui, box.label)
		node.bits += {.Has_Label}
	}
	if len(box.image) > 0 {
		ex := node_extra_mut(ui, node)
		ex.image = tclone(ui, box.image)
		ex.fit = box.fit
		node.bits += {.Has_Image}
	}
	if len(box.svg) > 0 {
		ex := node_extra_mut(ui, node)
		ex.svg = tclone(ui, box.svg)
		ex.style = style
		node.bits += {.Has_Svg}
	}
	if box.material != .None {
		ex := node_extra_mut(ui, node)
		ex.material = box.material
	}
	if len(box.role_name) > 0 {
		a11y := node_a11y_mut(ui, node)
		a11y.role_name = tclone(ui, box.role_name)
	}
	if kind == .Text {
		nt := node_text_mut(ui, node)
		nt.style = style
	}

	finish_linked_child(ui, parent, node_idx)
	return node_idx, style
}

enter_node :: #force_inline proc(ui: ^UI, id: Id, box: Box, extra: Node_Flags = {}) -> i32 {
	return enter_node_ptr(ui, id, box, extra)
}

@(private)
enter_node_ptr :: proc(
	ui: ^UI,
	id: Id,
	#by_ptr box: Box,
	extra: Node_Flags = {},
	dir_override: Maybe(Dir) = nil,
	default_grid := false,
) -> i32 {
	new_node_idx, style := add_node_ptr(ui, id, .Box, box, extra, dir_override, default_grid)
	append(&ui.stack, new_node_idx)
	append(&ui.style_stack, style)
	append(&ui.scopes, id)
	cull_push(ui, new_node_idx)

	return new_node_idx
}

enter :: proc(ui: ^UI, box: Box, loc := #caller_location) -> Id {
	id := make_id(ui, loc, box.key)
	enter_node_ptr(ui, id, box)
	return id
}

leave :: proc(ui: ^UI) {
	assert(len(ui.stack) > 1, "dui: leave without enter")

	node_idx := pop(&ui.stack)
	pop(&ui.style_stack)
	pop(&ui.scopes)
	pop(&ui.cull_stack)

	node := &ui.nodes[node_idx]
	node.end = i32(len(ui.nodes) - 1)
	ui.last_id = node.id
	ui.last_node = node_idx
}

@(private)
leave_box :: proc(ui: ^UI) {
	assert(len(ui.stack) > 1, "dui: leave without enter")
	node_idx := ui.stack[len(ui.stack) - 1]
	if .Select_Text in ui.nodes[node_idx].bits {
		region_end(ui)
	}
	pop(&ui.stack)
	pop(&ui.style_stack)
	pop(&ui.scopes)
	pop(&ui.cull_stack)

	node := &ui.nodes[node_idx]
	node.end = i32(len(ui.nodes) - 1)
	ui.last_id = node.id
	ui.last_node = node_idx
}

@(private)
box_end :: #force_inline proc(ui: ^UI, box: Box, loc: runtime.Source_Code_Location, ok: bool) {
	if ok do leave_box(ui)
}

@(private)
box_is_hot_only_ptr :: #force_inline proc(#by_ptr box: Box) -> bool {
	return !box.disabled &&
		!box.select_text &&
		box.material == .None &&
		(box.opacity <= 0 || box.opacity >= 1) &&
		box.span == 0 &&
		box.row_gap == 0 &&
		box.fill_min == 0 &&
		len(box.columns) == 0 &&
		len(box.label) == 0 &&
		len(box.image) == 0 &&
		len(box.svg) == 0 &&
		len(box.role_name) == 0 &&
		box.width.min == 0 &&
		box.width.max == 0 &&
		box.height.min == 0 &&
		box.height.max == 0 &&
		box.border_sides == {} &&
		box.border_style == .Solid &&
		box.offset == {} &&
		box.anchor == {} &&
		box.pivot == {} &&
		box.gradient.count == 0 &&
		box.shadow.color.a == 0 &&
		box.translate == {} &&
		box.text == {} &&
		box.hover == {} &&
		box.pressed == {} &&
		box.focus == {} &&
		box.transition == {} &&
		box.transform == {}
}

@(require_results, deferred_in_out = box_end)
box :: #force_inline proc(ui: ^UI, box: Box, loc := #caller_location) -> bool {
	id := make_id(ui, loc, box.key)
	if try_cull_fast(ui, id, box.position, box.width, box.span) do return false

	b := box
	return enter_box_ptr(ui, id, b, nil, false)
}

@(require_results, deferred_in_out = box_end)
row :: #force_inline proc(ui: ^UI, box: Box, loc := #caller_location) -> bool {
	id := make_id(ui, loc, box.key)
	if try_cull_fast(ui, id, box.position, box.width, box.span) do return false

	b := box
	return enter_box_ptr(ui, id, b, Dir.Row, false)
}

@(require_results, deferred_in_out = box_end)
column :: #force_inline proc(ui: ^UI, box: Box, loc := #caller_location) -> bool {
	id := make_id(ui, loc, box.key)
	if try_cull_fast(ui, id, box.position, box.width, box.span) do return false

	b := box
	return enter_box_ptr(ui, id, b, Dir.Column, false)
}

@(require_results, deferred_in_out = box_end)
grid :: #force_inline proc(ui: ^UI, box: Box, loc := #caller_location) -> bool {
	id := make_id(ui, loc, box.key)
	if try_cull_fast(ui, id, box.position, box.width, box.span) do return false

	b := box
	return enter_box_ptr(ui, id, b, nil, true)
}

@(private)
enter_box_ptr :: proc(
	ui: ^UI,
	id: Id,
	#by_ptr box: Box,
	dir_override: Maybe(Dir) = nil,
	default_grid := false,
) -> bool {
	if !default_grid && box_is_hot_only_ptr(box) {
		assert(ui.in_frame, "dui: add nodes between begin and end")
		parent := parent_index(ui)

		flags: Node_Flags
		if box.clickable do flags += {.Clickable, .Hit}
		if box.block_pointer do flags += {.Hit}
		if box.focusable do flags += {.Focusable, .Hit}
		if box.clip do flags += {.Clip}
		if box.hidden do flags += {.Hidden_A11y}
		if box.cursor != .Default do flags += {.Hit}
		if ui.inert > 0 {
			flags -= {.Hit, .Clickable, .Focusable}
			flags += {.Hidden_A11y}
		}

		bits: Node_Bits
		if box.wrap do bits += {.Wrap}
		if box.clip do bits += {.Clip}
		if box.border_above do bits += {.Border_Above}

		dir := dir_override.? or_else box.dir
		node_idx := alloc_linked_child(ui, parent)
		node := &ui.nodes[node_idx]
		node.id = id
		node.kind = .Box
		node.flags = flags
		node.dir = dir
		node.align = box.align
		node.justify = box.justify
		node.position = box.position
		node.width_kind = box.width.kind
		node.width_val = box.width.value
		node.height_kind = box.height.kind
		node.height_val = box.height.value
		node.gap = box.gap
		node.pad = box.padding
		node.cursor = box.cursor
		node.role = box.role
		node.bits = bits
		node.fill = box.fill
		node.border = box.border
		node.radius = box.radius
		node.border_width = box.border_width

		finish_linked_child(ui, parent, node_idx)

		style := current_text_style(ui) if parent >= 0 else Text_Style{}
		append(&ui.stack, node_idx)
		append(&ui.style_stack, style)
		append(&ui.scopes, id)

		ctx := Cull_Ctx {
			parent_idx      = node_idx,
			parent_gap      = box.gap,
			is_plain_column = dir == .Column && .Wrap not_in bits && box.justify != .Between,
		}
		if len(ui.cull_stack) > 0 {
			outer := &ui.cull_stack[len(ui.cull_stack) - 1]
			ctx.scroller = outer.scroller
			ctx.scroll_offset = outer.scroll_offset
			ctx.in_rows = outer.in_rows
		}
		append(&ui.cull_stack, ctx)
		return true
	}

	if box.select_text {
		region_begin_ptr(ui, id, box, dir_override, default_grid)
		return true
	}

	enter_node_ptr(ui, id, box, {}, dir_override, default_grid)
	return true
}

leaf :: proc(ui: ^UI, box: Box, loc := #caller_location) -> Result {
	id := make_id(ui, loc, box.key)
	new_node_idx, _ := add_node_ptr(ui, id, .Box, box)
	ui.last_id = id
	ui.last_node = new_node_idx

	return interact(ui, id)
}

// Fast-path text node builder: never constructs a Box or calls resolve_look.
@(private)
add_text_node :: proc(
	ui: ^UI,
	id: Id,
	content: string,
	options: Text_Options,
	extra_flags: Node_Flags = {},
) -> i32 {
	assert(ui.in_frame, "dui: add nodes between begin and end")
	parent := parent_index(ui)

	style := current_text_style(ui)
	opt_style := Text_Style {
		font        = options.font,
		size        = options.size,
		color       = options.color,
		weight      = options.weight,
		line_height = options.line_height,
		mono        = options.mono,
		dir         = options.dir,
	}
	if opt_style != {} {
		if ui.system.text_scale != 1 {
			opt_style.size *= ui.system.text_scale
			opt_style.line_height *= ui.system.text_scale
		}
		style = merge_style(style, opt_style)
	}

	flags := extra_flags
	if options.selectable {
		flags += {.Clickable, .Focusable, .Hit, .Selectable, .No_Tab}
	}
	if options.ellipsis {
		flags += {.Clip}
	}
	if ui.inert > 0 {
		flags -= {.Hit, .Clickable, .Focusable}
		flags += {.Hidden_A11y}
	}

	new_node_idx := alloc_linked_child(ui, parent)
	node := &ui.nodes[new_node_idx]
	node.id = id
	node.kind = .Text
	node.flags = flags
	node.width_kind = options.width.kind
	node.width_val = options.width.value
	node.text_align = options.align
	node.role = options.role
	if options.selectable do node.cursor = .Text

	bits: Node_Bits
	if !options.nowrap && !options.ellipsis do bits += {.Wrap}
	if options.ellipsis do bits += {.Clip}
	if options.selectable do bits += {.Selectable}
	node.bits = bits

	if options.width.min != 0 || options.width.max != 0 {
		ex := node_extra_mut(ui, node)
		ex.min_w = options.width.min
		ex.max_w = options.width.max
		node.bits += {.Has_Bounds}
	}

	nt_idx := i32(len(ui.node_texts))
	append(&ui.node_texts, Node_Text{text = tclone(ui, content), style = style})
	node.text_idx = nt_idx

	if len(options.role_name) > 0 {
		a11y := node_a11y_mut(ui, node)
		a11y.role_name = tclone(ui, options.role_name)
	}

	finish_linked_child(ui, parent, new_node_idx)
	return new_node_idx
}

// Fast-path inline text child (e.g. button label): inherits parent's style directly.
@(private)
add_label_text :: proc(ui: ^UI, id: Id, content: string, wrap := false) -> i32 {
	parent := parent_index(ui)
	flags: Node_Flags
	if ui.inert > 0 do flags = {.Hidden_A11y}

	new_node_idx := alloc_linked_child(ui, parent)
	node := &ui.nodes[new_node_idx]
	node.id = id
	node.kind = .Text
	node.flags = flags
	if wrap do node.bits = {.Wrap}

	nt_idx := i32(len(ui.node_texts))
	append(&ui.node_texts, Node_Text{text = tclone(ui, content), style = current_text_style(ui)})
	node.text_idx = nt_idx

	finish_linked_child(ui, parent, new_node_idx)
	return new_node_idx
}

text :: proc(
	ui: ^UI,
	content: string,
	options: Text_Options = {},
	loc := #caller_location,
) -> Result {
	id := make_id(ui, loc, options.key)
	if !options.selectable && try_cull_fast(ui, id, .Flow, options.width, 0) {
		return {id = id}
	}

	new_node_idx := add_text_node(ui, id, content, options)
	node := &ui.nodes[new_node_idx]

	// Truncated text shows its full content as a tip.
	prev_at := prev_find(ui, id, true)
	truncated := options.ellipsis && prev_at >= 0 && .Truncated in ui.previous[prev_at].flags
	if truncated do node.flags += {.Hit}

	ui.last_id = id
	ui.last_node = new_node_idx
	if !options.selectable do sel_register(ui, new_node_idx)

	if !options.selectable && !truncated {
		result := Result{id = id}
		if prev_at >= 0 do result.rect = ui.previous[prev_at].rect
		return result
	}

	result := interact(ui, id)
	if options.selectable {
		selectable_text(ui, new_node_idx, result, !options.no_context_menu)
	}
	if truncated {
		tooltip(ui, content, {key = u64(id)})
		ui.last_id = id
		ui.last_node = new_node_idx
	}

	return result
}

heading :: proc(
	ui: ^UI,
	content: string,
	size: f32 = 0,
	level := 1,
	loc := #caller_location,
) -> Result {
	style := ui.styles.heading
	if size > 0 do style.size = size

	options := style_options(style)
	options.role = .Heading
	result := text(ui, content, options, loc)

	if ui.last_id == result.id && ui.last_node >= 0 {
		node_a11y_mut(ui, &ui.nodes[ui.last_node]).place.level = i32(clamp(level, 1, 6))
	}

	return result
}

@(private)
style_options :: proc(style: Text_Style) -> Text_Options {
	return {
		size = style.size,
		color = style.color,
		weight = style.weight,
		font = style.font,
		mono = style.mono,
		line_height = style.line_height,
		dir = style.dir,
	}
}

@(private)
add_plain_leaf :: proc(
	ui: ^UI,
	id: Id,
	w, h: Size,
	fill: Color = {},
	role := Role.None,
) -> i32 {
	assert(ui.in_frame, "dui: add nodes between begin and end")
	parent := parent_index(ui)
	flags: Node_Flags
	if ui.inert > 0 do flags = {.Hidden_A11y}

	new_node_idx := alloc_linked_child(ui, parent)
	node := &ui.nodes[new_node_idx]
	node.id = id
	node.kind = .Box
	node.flags = flags
	node.width_kind = w.kind
	node.width_val = w.value
	node.height_kind = h.kind
	node.height_val = h.value
	node.fill = fill
	node.role = role

	finish_linked_child(ui, parent, new_node_idx)
	ui.last_id = id
	ui.last_node = new_node_idx
	return new_node_idx
}

spacer :: proc(ui: ^UI, loc := #caller_location) {
	parent := current_node(ui)
	id := make_id(ui, loc, 0)
	if parent != nil && parent.dir == .Row {
		add_plain_leaf(ui, id, grow(), {})
	} else {
		add_plain_leaf(ui, id, {}, grow())
	}
	_ = interact(ui, id)
}

gap :: proc(ui: ^UI, size: f32, cross: f32 = -1, loc := #caller_location) {
	across := cross
	if cross < 0 do across = size

	parent := current_node(ui)
	id := make_id(ui, loc, 0)
	if parent != nil && parent.dir == .Row {
		add_plain_leaf(ui, id, fixed(size), fixed(across))
	} else {
		add_plain_leaf(ui, id, fixed(across), fixed(size))
	}
	_ = interact(ui, id)
}

pixels :: proc(ui: ^UI, count: f32) -> f32 {
	if ui.density <= 0 do return count

	return count / ui.density
}

divider :: proc(ui: ^UI, loc := #caller_location) {
	parent := current_node(ui)
	style := ui.styles.divider
	id := make_id(ui, loc, 0)
	if parent != nil && parent.dir == .Row {
		add_plain_leaf(ui, id, fixed(style.width), grow(), style.color, .Separator)
	} else {
		add_plain_leaf(ui, id, grow(), fixed(style.width), style.color, .Separator)
	}
	_ = interact(ui, id)
}

Draw_Proc :: proc(ui: ^UI, rect: Rect, data: rawptr)

@(private)
custom_trampoline :: proc(ui: ^UI, node: ^Node) {
	ex := node_extra(ui, node)
	if ex == nil do return

	draw := (^Draw_Proc)(ex.draw_data)
	if draw == nil do return

	data_slot := (^rawptr)(uintptr(ex.draw_data) + size_of(Draw_Proc))
	data := data_slot^
	draw^(ui, {node.x, node.y, node.w, node.h}, data)
}

custom :: proc {
	custom_typed,
	custom_plain,
}

custom_typed :: proc(
	ui: ^UI,
	box: Box,
	draw: proc(ui: ^UI, rect: Rect, data: ^$T),
	data: ^T,
	loc := #caller_location,
) -> Result {
	return custom_raw(ui, box, transmute(Draw_Proc)draw, data, loc)
}

custom_plain :: proc(
	ui: ^UI,
	box: Box,
	draw: proc(ui: ^UI, rect: Rect),
	loc := #caller_location,
) -> Result {
	return custom_raw(ui, box, draw_plain_tramp, rawptr(draw), loc)
}

@(private)
draw_plain_tramp :: proc(ui: ^UI, rect: Rect, data: rawptr) {
	draw := (proc(ui: ^UI, rect: Rect))(data)
	draw(ui, rect)
}

custom_raw :: proc(
	ui: ^UI,
	box: Box,
	draw: Draw_Proc,
	data: rawptr = nil,
	loc := #caller_location,
) -> Result {
	id := make_id(ui, loc, box.key)
	new_node_idx, style := add_node_ptr(ui, id, .Box, box)

	slots := make([]rawptr, 2, ui.temp)
	(^Draw_Proc)(&slots[0])^ = draw
	slots[1] = data

	ex := node_extra_mut(ui, &ui.nodes[new_node_idx])
	ex.draw = custom_trampoline
	ex.draw_data = &slots[0]
	ex.style = style
	ui.nodes[new_node_idx].bits += {.Has_Draw}

	ui.last_id = id
	ui.last_node = new_node_idx

	return interact(ui, id)
}

here :: proc(ui: ^UI) -> Result {
	return interact(ui, current_id(ui))
}

rect_of :: proc(ui: ^UI, id: Id) -> Rect {
	if previous, ok := prev_get(ui, id); ok {
		return previous.rect
	}

	return {}
}

width :: proc(ui: ^UI) -> f32 {
	node := current_node(ui)
	if node == nil do return ui.size.x

	if previous, ok := prev_get(ui, node.id); ok {
		return previous.rect.w - node.pad.left - node.pad.right
	}

	return ui.size.x
}
