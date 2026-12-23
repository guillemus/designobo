package dui

import "base:intrinsics"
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
parent_index :: #force_inline proc(ui: ^UI) -> i32 #no_bounds_check {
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
current_text_style :: #force_inline proc(ui: ^UI) -> Text_Style #no_bounds_check {
	style := &ui.styles.text
	n := len(ui.style_stack)
	if n > 0 do style = &ui.style_stack[n - 1]

	return style^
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
		array_push(&ui.node_texts, Node_Text{})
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
node_set_draw :: proc(
	ui: ^UI,
	node_idx: i32,
	draw: proc(ui: ^UI, node: ^Node),
	draw_data: rawptr,
) {
	node := &ui.nodes[node_idx]
	ex := node_extra_mut(ui, node)
	ex.draw = draw
	ex.draw_data = draw_data
	if ex.style == {} {
		ex.style = current_text_style(ui)
	}
	node.bits += {.Has_Draw}
}

// No box is smaller than nothing, nor NaN, as from an app taking a padding off a small window.
@(private)
size_value :: #force_inline proc(value: f32) -> f32 {
	if !(value > 0) do return 0

	return value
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
alloc_child :: #force_inline proc(ui: ^UI, parent: i32) -> i32 #no_bounds_check {
	new_node_idx := i32(len(ui.nodes))
	new_node := Node {
		parent    = parent,
		first     = -1,
		last      = -1,
		next      = -1,
		end       = new_node_idx,
		extra_idx = -1,
		text_idx  = -1,
		a11y_idx  = -1,
	}
	array_push(&ui.nodes, new_node)

	if parent >= 0 {
		parent_node := &ui.nodes[parent]
		invariant(parent_node.last >= 0 || parent_node.first < 0, "dui: node has a first child but no last")
		if parent_node.last >= 0 {
			invariant(ui.nodes[parent_node.last].next == -1, "dui: last child has a next sibling")
			ui.nodes[parent_node.last].next = new_node_idx
		} else {
			parent_node.first = new_node_idx
		}
		parent_node.last = new_node_idx
	}

	return new_node_idx
}

@(private)
alloc_linked_child :: #force_inline proc(ui: ^UI, parent: i32) -> i32 #no_bounds_check {
	if parent >= 0 && .Grid in ui.nodes[parent].flags {
		split_grid_run(ui, parent)
	}
	return alloc_child(ui, parent)
}

@(private)
finish_linked_child :: #force_inline proc(ui: ^UI, parent: i32, new_node_idx: i32) #no_bounds_check {
	if parent >= 0 && .Grid in ui.nodes[parent].flags {
		advance_grid_column(ui, parent, new_node_idx)
	}
	if parent >= 0 && .Disabled in ui.nodes[parent].flags {
		ui.nodes[new_node_idx].flags += {.Disabled}
		ui.nodes[new_node_idx].flags -= {.Clickable, .Focus_Disabled}
	}
	new_flags := ui.nodes[new_node_idx].flags
	if .Focusable in new_flags && (.Disabled not_in new_flags || .Focus_Disabled in new_flags) {
		register_focus(ui, new_node_idx)
	}
}

@(private)
resolve_text_style :: #force_inline proc(
	ui: ^UI,
	parent: i32,
	box_text: Text_Style,
) -> Text_Style {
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

add_node :: #force_inline proc(
	ui: ^UI,
	id: Id,
	kind: Node_Kind,
	box: Box,
	extra: Node_Flags = {},
) -> i32 {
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
	// What a disabled box holds is disabled too, as in a disabled fieldset.
	if box.disabled || (parent >= 0 && .Disabled in ui.nodes[parent].flags) {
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
	invariant(.Disabled not_in flags || .Clickable not_in flags, "dui: disabled node is clickable")
	if ui.inert > 0 {
		invariant(flags & {.Hit, .Clickable, .Focusable} == {}, "dui: inert node keeps flags")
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
	node.width_val = size_value(box.width.value)
	node.height_kind = box.height.kind
	node.height_val = size_value(box.height.value)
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
			ex.gradient =
				disabled_look_override.gradient if (has_disabled_look && disabled_look_override.gradient.count > 0) else box.gradient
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

	if .Has_Transform in node.bits && turned_away(ui.node_extras[node.extra_idx].transform) {
		node.bits += {.Turned_Away}
		node.flags -= {.Hit, .Clickable, .Focusable}
		node.flags += {.Hidden_A11y}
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
	array_push(&ui.stack, new_node_idx)
	array_push(&ui.style_stack, style)
	array_push(&ui.scopes, id)
	cull_push(ui, new_node_idx)
	if .Turned_Away in ui.nodes[new_node_idx].bits do ui.inert += 1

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

	invariant(len(ui.style_stack) == len(ui.stack), "dui: style stack out of step with nodes")
	invariant(len(ui.cull_stack) == len(ui.stack), "dui: cull stack out of step with nodes")
	node := &ui.nodes[node_idx]
	invariant(node.parent == ui.stack[len(ui.stack) - 1], "dui: leave pops the wrong node")
	if .Turned_Away in node.bits do ui.inert -= 1
	node.end = i32(len(ui.nodes) - 1)
	ui.last_id = node.id
	ui.last_node = node_idx
}

@(private)
leave_box :: proc(ui: ^UI) #no_bounds_check {
	assert(len(ui.stack) > 1, "dui: leave without enter")
	node_idx := ui.stack[len(ui.stack) - 1]
	if .Select_Text in ui.nodes[node_idx].bits {
		leave_box_region(ui)
	}
	pop(&ui.stack)
	pop(&ui.style_stack)
	pop(&ui.scopes)
	pop(&ui.cull_stack)

	invariant(len(ui.style_stack) == len(ui.stack), "dui: style stack out of step with nodes")
	invariant(len(ui.cull_stack) == len(ui.stack), "dui: cull stack out of step with nodes")
	node := &ui.nodes[node_idx]
	invariant(node.parent == ui.stack[len(ui.stack) - 1], "dui: leave pops the wrong node")
	if .Turned_Away in node.bits do ui.inert -= 1
	node.end = i32(len(ui.nodes) - 1)
	ui.last_id = node.id
	ui.last_node = node_idx
}

// Out of line, so that leaving a plain box sets up no frame for it.
@(private)
leave_box_region :: #force_no_inline proc(ui: ^UI) {
	region_end(ui)
}

@(private)
box_end :: #force_inline proc(ui: ^UI, box: Box, loc: runtime.Source_Code_Location, ok: bool) {
	if ok do leave_box(ui)
}

// box's bytes from offset FROM up to TO, OR'd together: zero means every field there is empty.
// Few wide loads, so for a box literal the compiler can work them out while building.
@(private)
box_bytes_or :: #force_inline proc "contextless" (box: ^Box, $FROM, $TO: int) -> u64 {
	Chunk :: #simd[8]u64
	WORDS_FROM :: (FROM + 7) / 8
	WORDS_TO :: TO / 8
	CHUNKS :: max(WORDS_TO - WORDS_FROM, 0) / 8
	CHUNKS_TO :: WORDS_FROM + CHUNKS * 8
	BYTES_HEAD :: min(WORDS_FROM * 8, TO)
	acc: u64
	when FROM < BYTES_HEAD {
		#unroll for i in FROM ..< BYTES_HEAD {
			acc |= u64(([^]u8)(box)[i])
		}
	}
	when CHUNKS > 0 {
		chunks: Chunk
		#unroll for i in 0 ..< CHUNKS {
			chunks |= intrinsics.unaligned_load((^Chunk)(&([^]u64)(box)[WORDS_FROM + i * 8]))
		}
		acc |= intrinsics.simd_reduce_or(chunks)
	}
	when CHUNKS_TO < WORDS_TO {
		#unroll for i in CHUNKS_TO ..< WORDS_TO {
			acc |= ([^]u64)(box)[i]
		}
	}
	when max(WORDS_TO * 8, BYTES_HEAD) < TO {
		#unroll for i in max(WORDS_TO * 8, BYTES_HEAD) ..< TO {
			acc |= u64(([^]u8)(box)[i])
		}
	}
	return acc
}

// Whether the box sets only what a plain box node holds, so it can skip resolving looks, motion
// and Node_Extra. All-zero bytes are stricter than == {} (-0 counts as set): such a box only takes
// the general path, which builds the same node.
@(private)
box_is_hot_only_ptr :: #force_inline proc(#by_ptr box: Box) -> bool {
	// A parameter's address can't be taken, but any holds it.
	box := (^Box)(any(box).data)
	SIZE_BOUNDS :: int(offset_of(Size, min))
	set := box_bytes_or(box, int(offset_of(Box, width)) + SIZE_BOUNDS, int(offset_of(Box, width)) + size_of(Size))
	set |= box_bytes_or(box, int(offset_of(Box, height)) + SIZE_BOUNDS, int(offset_of(Box, height)) + size_of(Size))
	set |= box_bytes_or(box, int(offset_of(Box, offset)), int(offset_of(Box, fill)))
	set |= box_bytes_or(box, int(offset_of(Box, material)), int(offset_of(Box, border)))
	set |= box_bytes_or(box, int(offset_of(Box, border_sides)), int(offset_of(Box, border_above)))
	set |= box_bytes_or(box, int(offset_of(Box, shadow)), int(offset_of(Box, disabled_look)))
	set |= box_bytes_or(box, int(offset_of(Box, translate)), int(offset_of(Box, clip)))
	set |= box_bytes_or(box, int(offset_of(Box, role_name)), int(offset_of(Box, clickable)))
	set |= box_bytes_or(box, int(offset_of(Box, select_text)), int(offset_of(Box, disabled)) + 1)
	hot_only := set == 0 && (box.opacity <= 0 || box.opacity >= 1)
	when DUI_ASSERTS {
		if hot_only {
			looks_empty := box.hover == {} && box.pressed == {} && box.focus == {} && box.text == {}
			motion_empty := box.transition == {} && box.transform == {} && box.translate == {}
			paint_empty := box.gradient.count == 0 && box.shadow.color.a == 0 && box.material == .None
			strings_empty := len(box.label) == 0 && len(box.image) == 0 && len(box.svg) == 0 && len(box.role_name) == 0
			invariant(looks_empty && motion_empty && paint_empty && strings_empty, "dui: a box with more than a plain node took the plain path")
		}
	}
	return hot_only
}

@(require_results, deferred_in_out = box_end)
box :: #force_inline proc(ui: ^UI, box: Box, loc := #caller_location) -> bool {
	hot_only := box_is_hot_only_ptr(box)
	id := make_id(ui, loc, box.key)
	if try_cull(ui, id, box) do return false

	if hot_only do return enter_box_hot(ui, id, box_hot_of(box, nil))
	return enter_box_ptr(ui, id, box, nil, false)
}

@(require_results, deferred_in_out = box_end)
row :: #force_inline proc(ui: ^UI, box: Box, loc := #caller_location) -> bool {
	hot_only := box_is_hot_only_ptr(box)
	id := make_id(ui, loc, box.key)
	if try_cull(ui, id, box) do return false

	if hot_only do return enter_box_hot(ui, id, box_hot_of(box, Dir.Row))
	return enter_box_ptr(ui, id, box, Dir.Row, false)
}

@(require_results, deferred_in_out = box_end)
column :: #force_inline proc(ui: ^UI, box: Box, loc := #caller_location) -> bool {
	hot_only := box_is_hot_only_ptr(box)
	id := make_id(ui, loc, box.key)
	if try_cull(ui, id, box) do return false

	if hot_only do return enter_box_hot(ui, id, box_hot_of(box, Dir.Column))
	return enter_box_ptr(ui, id, box, Dir.Column, false)
}

@(require_results, deferred_in_out = box_end)
grid :: #force_inline proc(ui: ^UI, box: Box, loc := #caller_location) -> bool {
	id := make_id(ui, loc, box.key)
	if try_cull(ui, id, box) do return false

	return enter_box_ptr(ui, id, box, nil, true)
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
		return enter_box_hot(ui, id, box_hot_of(box, dir_override))
	}

	if box.select_text {
		region_begin_ptr(ui, id, box, dir_override, default_grid)
		return true
	}

	enter_node_ptr(ui, id, box, {}, dir_override, default_grid)
	return true
}

// What a node takes from a box that box_is_hot_only_ptr passed.
@(private)
Box_Hot :: struct {
	flags:        Node_Flags,
	bits:         Node_Bits,
	dir:          Dir,
	align:        Align,
	justify:      Justify,
	position:     Position,
	width_kind:   Size_Kind,
	height_kind:  Size_Kind,
	cursor:       Cursor,
	role:         Role,
	width_val:    f32,
	height_val:   f32,
	gap:          f32,
	pad:          Pad,
	fill:         Color,
	border:       Color,
	radius:       f32,
	border_width: f32,
}

// Inlined where the box is built, so that for a literal only what it sets is copied.
@(private)
box_hot_of :: #force_inline proc(#by_ptr box: Box, dir_override: Maybe(Dir)) -> Box_Hot {
	flags: Node_Flags
	if box.clickable do flags += {.Clickable, .Hit}
	if box.block_pointer do flags += {.Hit}
	if box.focusable do flags += {.Focusable, .Hit}
	if box.clip do flags += {.Clip}
	if box.hidden do flags += {.Hidden_A11y}
	if box.cursor != .Default do flags += {.Hit}

	bits: Node_Bits
	if box.wrap do bits += {.Wrap}
	if box.clip do bits += {.Clip}
	if box.border_above do bits += {.Border_Above}

	return {
		flags = flags,
		bits = bits,
		dir = dir_override.? or_else box.dir,
		align = box.align,
		justify = box.justify,
		position = box.position,
		width_kind = box.width.kind,
		height_kind = box.height.kind,
		cursor = box.cursor,
		role = box.role,
		width_val = size_value(box.width.value),
		height_val = size_value(box.height.value),
		gap = box.gap,
		pad = box.padding,
		fill = box.fill,
		border = box.border,
		radius = box.radius,
		border_width = box.border_width,
	}
}

@(private)
enter_box_hot :: proc(ui: ^UI, id: Id, hot: Box_Hot) -> bool #no_bounds_check {
	assert(ui.in_frame, "dui: add nodes between begin and end")
	parent := parent_index(ui)

	flags := hot.flags
	if ui.inert > 0 {
		flags -= {.Hit, .Clickable, .Focusable}
		flags += {.Hidden_A11y}
	}

	node_idx := alloc_linked_child(ui, parent)
	node := &ui.nodes[node_idx]
	node.id = id
	node.kind = .Box
	node.flags = flags
	node.dir = hot.dir
	node.align = hot.align
	node.justify = hot.justify
	node.position = hot.position
	node.width_kind = hot.width_kind
	node.width_val = hot.width_val
	node.height_kind = hot.height_kind
	node.height_val = hot.height_val
	node.gap = hot.gap
	node.pad = hot.pad
	node.cursor = hot.cursor
	node.role = hot.role
	node.bits = hot.bits
	node.fill = hot.fill
	node.border = hot.border
	node.radius = hot.radius
	node.border_width = hot.border_width

	finish_linked_child(ui, parent, node_idx)

	style := current_text_style(ui) if parent >= 0 else Text_Style{}
	array_push(&ui.stack, node_idx)
	array_push(&ui.style_stack, style)
	array_push(&ui.scopes, id)

	ctx := Cull_Ctx {
		parent_idx      = node_idx,
		parent_gap      = hot.gap,
		is_plain_column = hot.dir == .Column && .Wrap not_in hot.bits && hot.justify != .Between,
	}
	if len(ui.cull_stack) > 0 {
		outer := &ui.cull_stack[len(ui.cull_stack) - 1]
		ctx.scroller = outer.scroller
		ctx.scroll_offset = outer.scroll_offset
		ctx.in_rows = outer.in_rows
	}
	array_push(&ui.cull_stack, ctx)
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
	node.width_val = size_value(options.width.value)
	node.text_align = options.align
	node.role = options.role
	if options.selectable do node.cursor = .Text

	bits: Node_Bits
	if !options.nowrap && !options.ellipsis do bits += {.Wrap}
	if options.ellipsis do bits += {.Clip, .Truncation_Tip}
	if options.selectable do bits += {.Selectable}
	node.bits = bits

	if options.width.min != 0 || options.width.max != 0 {
		ex := node_extra_mut(ui, node)
		ex.min_w = options.width.min
		ex.max_w = options.width.max
		node.bits += {.Has_Bounds}
	}

	nt_idx := i32(len(ui.node_texts))
	array_push(&ui.node_texts, Node_Text{text = tclone(ui, content), style = style})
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
	array_push(&ui.node_texts, Node_Text{text = tclone(ui, content), style = current_text_style(ui)})
	node.text_idx = nt_idx

	finish_linked_child(ui, parent, new_node_idx)
	return new_node_idx
}

text :: #force_inline proc(
	ui: ^UI,
	content: string,
	options: Text_Options = {},
	loc := #caller_location,
) -> Result {
	id := make_id(ui, loc, options.key)
	if text_is_plain(options) {
		return text_plain(ui, id, content, options.width, options.nowrap, options.align, options.role)
	}
	return text_with_options(ui, id, content, options)
}

// Text that only sets its width, wrapping, alignment or role: worked out where the options are
// built, so that a literal costs nothing.
@(private)
text_is_plain :: #force_inline proc(#by_ptr options: Text_Options) -> bool {
	return(
		!options.selectable &&
		!options.ellipsis &&
		options.size == 0 &&
		options.color == {} &&
		options.weight == .Inherit &&
		options.font == 0 &&
		!options.mono &&
		options.line_height == 0 &&
		options.dir == .Auto &&
		len(options.role_name) == 0 &&
		options.width.min == 0 &&
		options.width.max == 0 \
	)
}

// What add_text_node and text do for plain options.
@(private)
text_plain :: proc(
	ui: ^UI,
	id: Id,
	content: string,
	width: Size,
	nowrap: bool,
	align: Align,
	role: Role,
) -> Result #no_bounds_check {
	if try_cull_fast(ui, id, .Flow, width, 0) do return {id = id}

	assert(ui.in_frame, "dui: add nodes between begin and end")
	parent := parent_index(ui)
	flags: Node_Flags
	if ui.inert > 0 do flags = {.Hidden_A11y}

	new_node_idx := alloc_linked_child(ui, parent)
	node := &ui.nodes[new_node_idx]
	node.id = id
	node.kind = .Text
	node.flags = flags
	node.width_kind = width.kind
	node.width_val = size_value(width.value)
	node.text_align = align
	node.role = role
	if !nowrap do node.bits = {.Wrap}

	node.text_idx = i32(len(ui.node_texts))
	array_push(&ui.node_texts, Node_Text{text = tclone(ui, content), style = current_text_style(ui)})

	finish_linked_child(ui, parent, new_node_idx)

	prev_at := prev_find(ui, id, true)
	ui.last_id = id
	ui.last_node = new_node_idx
	sel_register(ui, new_node_idx)

	result := Result {
		id = id,
	}
	if prev_at >= 0 do result.rect = ui.previous[prev_at].rect
	return result
}

@(private)
text_with_options :: proc(ui: ^UI, id: Id, content: string, options: Text_Options) -> Result {
	if !options.selectable && try_cull_fast(ui, id, .Flow, options.width, 0) {
		return {id = id}
	}

	new_node_idx := add_text_node(ui, id, content, options)
	node := &ui.nodes[new_node_idx]

	// Truncated text shows its full content as a tip.
	prev_at := prev_find(ui, id, true)
	truncated := options.ellipsis && prev_at >= 0 && .Truncated in ui.previous[prev_at].flags
	if truncated {
		node.flags += {.Hit}
		append(&ui.cut_texts, id)
	}

	ui.last_id = id
	ui.last_node = new_node_idx
	if !options.selectable do sel_register(ui, new_node_idx)

	if !options.selectable && !truncated {
		result := Result {
			id = id,
		}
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

	// Out of view, it may be one of many that a single node stands in for.
	if ui.last_node >= 0 && ui.nodes[ui.last_node].id == result.id {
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
add_plain_leaf :: proc(ui: ^UI, id: Id, w, h: Size, fill: Color = {}, role := Role.None) -> i32 {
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
	node.width_val = size_value(w.value)
	node.height_kind = h.kind
	node.height_val = size_value(h.value)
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
	draw_clips_close(ui)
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

// How wide the content of the box being built is, as last laid out. If that changes, the frame is
// built again.
width :: proc(ui: ^UI) -> f32 {
	node := current_node(ui)
	if node == nil do return ui.size.x

	content_width := ui.size.x
	if previous, ok := prev_get(ui, node.id); ok {
		content_width = previous.rect.w - node.pad.left - node.pad.right
	}
	append(&ui.width_reads, Width_Read{node.id, content_width + node.pad.left + node.pad.right})
	return content_width
}
