package doui

Command_Kind :: enum u8 {
	Rect,
	Line,
	Text,
	Clip,
	Shadow,
	Host,
	Group_Begin,
	Group_End,
	Image,
	Svg,
}

Command :: struct {
	kind:         Command_Kind,
	rect:         Rect,
	uv:           Rect,
	image:        string,
	color:        Color,
	border:       Color,
	border_width: f32,
	border_sides: Pad,
	border_style: Border_Style,
	gradient:     ^Gradient,
	radius:       f32,
	a, b:         Vec2,
	width:        f32,
	text:         string,
	font:         Font,
	size:         f32,
	opacity:      f32,
	user:         rawptr,
	rtl:          bool,
}

@(private)
Paint_State :: struct {
	clip:  Rect,
	alpha: f32,
}

@(private)
fade :: proc(ui: ^Context, color: Color) -> Color {
	alpha := ui_alpha(ui)
	if alpha >= 1 {
		return color
	}
	return {color.r, color.g, color.b, u8(f32(color.a) * alpha)}
}

@(private)
ui_alpha :: proc(ui: ^Context) -> f32 {
	if ui.paint_alpha <= 0 {
		return 1
	}
	return ui.paint_alpha
}

draw_rect :: proc(
	ui: ^Context,
	rect: Rect,
	fill: Color,
	radius: f32 = 0,
	border: Color = {},
	border_width: f32 = 0,
	border_sides: Pad = {},
	border_style := Border_Style.Solid,
	gradient: ^Gradient = nil,
) {
	has_border := border.a != 0 && (border_width > 0 || border_sides != {})
	has_gradient := gradient != nil && gradient.count > 0
	if fill.a == 0 && !has_gradient && !has_border do return

	command := Command {
		kind         = .Rect,
		rect         = rect,
		color        = fade(ui, fill),
		border       = fade(ui, border),
		border_width = border_width,
		border_sides = border_sides,
		border_style = border_style,
		radius       = radius,
	}
	if has_gradient {
		faded := gradient^
		for &stop in faded.stops[:faded.count] {
			stop.color = fade(ui, stop.color)
		}
		command.gradient = new_clone(faded, ui.temp)
	}
	append(&ui.commands, command)
}

draw_line :: proc(ui: ^Context, a, b: Vec2, width: f32, color: Color) {
	command := Command {
		kind  = .Line,
		a     = a,
		b     = b,
		width = width,
		color = fade(ui, color),
	}
	append(&ui.commands, command)
}

draw_text :: proc(ui: ^Context, pos: Vec2, text: string, font: Font, size: f32, color: Color, rtl := false) {
	if len(text) == 0 do return

	command := Command {
		kind  = .Text,
		rect  = {pos.x, pos.y, 0, 0},
		text  = text,
		font  = font,
		size  = size,
		color = fade(ui, color),
		rtl   = rtl,
	}
	append(&ui.commands, command)
}

draw_shadow :: proc(ui: ^Context, rect: Rect, radius: f32, shadow: Shadow) {
	if shadow.color.a == 0 do return

	shadow_rect := Rect {
		rect.x + shadow.offset.x - shadow.spread,
		rect.y + shadow.offset.y - shadow.spread,
		rect.w + 2 * shadow.spread,
		rect.h + 2 * shadow.spread,
	}
	command := Command {
		kind   = .Shadow,
		rect   = shadow_rect,
		uv     = rect,
		radius = radius + shadow.spread,
		width  = shadow.blur,
		color  = fade(ui, shadow.color),
	}
	append(&ui.commands, command)
}

draw_host :: proc(ui: ^Context, rect: Rect, user: rawptr) {
	append(&ui.commands, Command{kind = .Host, rect = rect, user = user})
}

@(private)
set_clip :: proc(ui: ^Context, rect: Rect, on: bool) {
	command := Command {
		kind = .Clip,
		rect = rect,
	}
	if !on {
		command.rect = {0, 0, -1, -1}
	}

	command_count := len(ui.commands)
	if command_count > 0 && ui.commands[command_count - 1].kind == .Clip {
		ui.commands[command_count - 1] = command
		return
	}
	append(&ui.commands, command)
}

text_origin :: proc(text_layout: ^Text_Layout, line: Line, x, y: f32) -> Vec2 {
	glyph_height := text_layout.ascent + text_layout.descent
	return {x, y + line.y + (text_layout.line_h - glyph_height) / 2}
}

draw_layout :: proc(ui: ^Context, text_layout: ^Text_Layout, x, y, w: f32, align: Align, color: Color) {
	align_text(text_layout, w, align)
	for line in text_layout.lines {
		if line.end <= line.start do continue

		origin := text_origin(text_layout, line, x + line.x, y)
		if !is_bidi(line) {
			draw_text(ui, origin, text_layout.text[line.start:line.end], text_layout.font, text_layout.size, color)
			continue
		}

		for run in line.runs {
			run_text := text_layout.text[run.start:run.end]
			draw_text(
				ui,
				{origin.x + run.x, origin.y},
				run_text,
				text_layout.font,
				text_layout.size,
				color,
				run.level & 1 == 1,
			)
		}
	}
}

draw_selection :: proc(
	ui: ^Context,
	text_layout: ^Text_Layout,
	x, y: f32,
	a, b: int,
	color: Color,
	radius: f32 = 0,
	pad: f32 = 0,
) {
	low := min(a, b)
	high := max(a, b)
	if low == high do return

	for line, line_idx in text_layout.lines {
		start := max(low, line.start)
		end := min(high, line.end)

		continues_below := high > line.end && line_idx + 1 < len(text_layout.lines)
		if start > end || (start == end && !continues_below) do continue

		if is_bidi(line) {
			for span in range_spans(text_layout, line_idx, start, end, ui.temp) {
				draw_rect(
					ui,
					{x + span[0] - pad, y + line.y, span[1] - span[0] + pad * 2, text_layout.line_h},
					color,
					radius,
				)
			}
			if continues_below && !line.soft {
				mark := text_layout.size * 0.35
				mark_x := line.rtl ? line.x - mark : line.x + line.width
				draw_rect(ui, {x + mark_x, y + line.y, mark, text_layout.line_h}, color, radius)
			}
			continue
		}

		x0 := line_x(text_layout, line_idx, start)
		x1 := line_x(text_layout, line_idx, end)
		if continues_below && !line.soft {
			x1 += text_layout.size * 0.35
		}
		if x1 <= x0 do continue

		draw_rect(ui, {x + x0 - pad, y + line.y, x1 - x0 + pad * 2, text_layout.line_h}, color, radius)
	}
}

@(private)
paint_node :: proc(ui: ^Context, node_idx: i32, clip: Rect, parent: Id) {
	node := &ui.nodes[node_idx]
	rect := node_rect(node)
	node.clip_rect = clip

	saved_alpha := ui.paint_alpha
	if .Disabled in node.flags && node.box.disabled_look == {} {
		ui.paint_alpha = ui_alpha(ui) * 0.5
	}
	is_drag_source := node.id == ui.drag.source && ui.drag.active
	if is_drag_source {
		ui.drag_command_start = len(ui.commands)
		ui.drag.painted = rect
	}
	grouped := node.box.opacity > 0 && node.box.opacity < 1
	if grouped {
		append(&ui.commands, Command{kind = .Group_Begin, opacity = node.box.opacity})
	}

	if .Hit in node.flags {
		hit_rect := rect_intersect(rect, clip)
		append(&ui.hits, Hit{id = node.id, rect = hit_rect, flags = node.flags})
	}

	ui.current[node.id] = Prev {
		rect   = rect,
		clip   = clip,
		parent = parent,
		flags  = node.flags,
		cursor = node.box.cursor,
	}

	parent_width := node.w
	if node.parent >= 0 {
		parent_width = ui.nodes[node.parent].w
	}
	if .Culled in node.flags {
		remember_culled_run(ui, node, rect, clip, parent_width)
	} else {
		ui.remembered[node.id] = Remembered {
			rect          = rect,
			clip          = clip,
			scroll_offset = ui.paint_scroll,
			scroller      = ui.paint_scroller,
			parent_width  = parent_width,
		}
	}

	visible_rect := rect_intersect(rect, clip)
	visible := visible_rect.w > 0 && visible_rect.h > 0
	if visible || .Layer in node.flags {
		if node.box.shadow.color.a > 0 {
			draw_shadow(ui, rect, node.box.radius, node.box.shadow)
		}

		gradient := &node.look.gradient
		if node.box.image != "" {
			draw_rect(ui, rect, node.look.fill, node.box.radius, gradient = gradient)
			draw_image(ui, rect, node.box.image, node.box.fit, node.box.radius)
			if !node.box.border_above {
				paint_border(ui, node, rect)
			}
		} else if node.box.border_above {
			draw_rect(ui, rect, node.look.fill, node.box.radius, gradient = gradient)
		} else {
			draw_rect(
				ui,
				rect,
				node.look.fill,
				node.box.radius,
				node.look.border,
				node.box.border_width,
				node.box.border_sides,
				node.box.border_style,
				gradient,
			)
		}
		if node.box.svg != "" {
			padding := node.box.padding
			content := Rect {
				rect.x + padding.left,
				rect.y + padding.top,
				rect.w - padding.left - padding.right,
				rect.h - padding.top - padding.bottom,
			}
			draw_svg(ui, content, node.box.svg, node.style.color)
		}
		if node.look.tint.a > 0 {
			draw_rect(ui, rect, node.look.tint, node.box.radius)
		}

		content_x := node.x + node.box.padding.left
		content_y := node.y + node.box.padding.top
		content_w := node.w - node.box.padding.left - node.box.padding.right

		if node.kind == .Text && node.layout != nil {
			align_text(node.layout, content_w, node.text_align)
			if node.selectable {
				paint_text_selection(ui, node, content_x, content_y)
			}
			if node.sel_hi > node.sel_lo {
				draw_selection(
					ui,
					node.layout,
					content_x,
					content_y,
					int(node.sel_lo),
					int(node.sel_hi),
					ui.styles.selection,
				)
			}
			draw_layout(ui, node.layout, content_x, content_y, content_w, node.text_align, node.style.color)
		}

		if node.kind == .Text && node.rich != nil {
			if node.sel_hi > node.sel_lo {
				draw_rich_selection(
					ui,
					node.rich,
					content_x,
					content_y,
					content_w,
					node.text_align,
					node.sel_lo,
					node.sel_hi,
					ui.styles.selection,
				)
			}
			draw_rich(ui, node.rich, content_x, content_y, content_w, node.text_align, clip)
		}

		if node.draw != nil {
			node.draw(ui, node)
		}
	}

	child_clip := clip
	clipped := .Clip in node.flags
	if clipped {
		child_clip = rect_intersect(clip, rect)
		set_clip(ui, child_clip, true)
	}

	saved_scroller := ui.paint_scroller
	saved_scroll := ui.paint_scroll
	if .Scroll_Y in node.flags {
		ui.paint_scroller = node.id
		ui.paint_scroll = node.scroll
	}

	for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
		if .Layer in ui.nodes[child_idx].flags do continue

		paint_node(ui, child_idx, child_clip, node.id)
	}
	ui.paint_scroller = saved_scroller
	ui.paint_scroll = saved_scroll

	node = &ui.nodes[node_idx]
	if clipped {
		set_clip(ui, clip, clip != ui.full_clip)
	}
	if node.box.border_above && (visible || .Layer in node.flags) {
		paint_border(ui, node, rect)
	}

	shows_ring := ui.focus_visible && .Focusable in node.flags && node.box.focus == {}
	draws_own_focus := .Text_Input in node.flags || .Selectable in node.flags
	if node.id == ui.focus && shows_ring && !draws_own_focus {
		ring := ui.styles.focus_ring
		ring_rect := Rect {
			rect.x - ring.offset,
			rect.y - ring.offset,
			rect.w + ring.offset * 2,
			rect.h + ring.offset * 2,
		}
		draw_rect(ui, ring_rect, {}, node.box.radius + ring.offset, ring.color, ring.width)
	}

	if grouped {
		append(&ui.commands, Command{kind = .Group_End})
	}
	if is_drag_source {
		ui.drag_command_end = len(ui.commands)
		if ui.drag.hide {
			ui.drag_saved = make([dynamic]Command, 0, ui.drag_command_end - ui.drag_command_start, ui.temp)
			append(&ui.drag_saved, ..ui.commands[ui.drag_command_start:ui.drag_command_end])
			resize(&ui.commands, ui.drag_command_start)
			set_clip(ui, clip, clip != ui.full_clip)
		}
	}
	ui.paint_alpha = saved_alpha
}

@(private)
paint_border :: proc(ui: ^Context, node: ^Node, rect: Rect) {
	draw_rect(
		ui,
		rect,
		{},
		node.box.radius,
		node.look.border,
		node.box.border_width,
		node.box.border_sides,
		node.box.border_style,
	)
}

@(private)
layer_parent :: proc(ui: ^Context, node_idx: i32) -> Id {
	parent_idx := ui.nodes[node_idx].parent
	if parent_idx < 0 {
		return 0
	}
	return ui.nodes[parent_idx].id
}

@(private)
remember_culled_run :: proc(ui: ^Context, node: ^Node, rect: Rect, clip: Rect, parent_width: f32) {
	run := ui.cull_items[node.cull_first:][:node.cull_count]
	predicted_top := run[0].rect.y
	parent_resized := abs(parent_width - node.cull_width) > 0.5
	if parent_resized {
		for item in run {
			delete_key(&ui.remembered, item.id)
		}
		return
	}

	run_moved := abs(rect.y - predicted_top) > 0.5
	if !run_moved do return

	gap: f32 = 0
	if node.parent >= 0 {
		gap = ui.nodes[node.parent].box.gap
	}

	item_y := rect.y
	for item in run {
		item_rect := run_item_rect(node, rect, run[0], item, &item_y, gap)

		ui.remembered[item.id] = Remembered {
			rect          = item_rect,
			clip          = clip,
			scroll_offset = ui.paint_scroll,
			scroller      = ui.paint_scroller,
			parent_width  = parent_width,
		}
	}
}

REMEMBERED_LIMIT :: 1 << 21

paint_all :: proc(ui: ^Context) {
	zone(.Paint)

	clear(&ui.commands)
	clear(&ui.hits)
	clear(&ui.current)

	ui.paint_alpha = 1
	ui.paint_scroller = 0
	ui.paint_scroll = {}
	if len(ui.remembered) > REMEMBERED_LIMIT {
		clear(&ui.remembered)
	}
	ui.full_clip = {0, 0, ui.size.x, ui.size.y}
	ui.drag_command_start = -1
	ui.drag_command_end = -1
	ui.drag_saved = nil
	if len(ui.nodes) == 0 do return

	paint_node(ui, 0, ui.full_clip, 0)

	sorted_layers := make([dynamic]Layer, 0, len(ui.layers), ui.temp)
	for layer in ui.layers {
		append(&sorted_layers, layer)
	}

	for a in 1 ..< len(sorted_layers) {
		for b := a; b > 0 && sorted_layers[b].order < sorted_layers[b - 1].order; b -= 1 {
			sorted_layers[b], sorted_layers[b - 1] = sorted_layers[b - 1], sorted_layers[b]
		}
	}

	for layer in sorted_layers {
		paint_node(ui, layer.node, ui.full_clip, layer_parent(ui, layer.node))
	}

	paint_drag_preview(ui)
}

@(private)
hash_commands :: proc(ui: ^Context) -> u64 {
	zone(.Hash)

	hash: u64 = 1469598103934665603
	for command in ui.commands {
		hash = mix(hash, u64(command.kind))
		hash = mix(hash, u64(transmute(u32)command.rect.x) | u64(transmute(u32)command.rect.y) << 32)
		hash = mix(hash, u64(transmute(u32)command.rect.w) | u64(transmute(u32)command.rect.h) << 32)
		hash = mix(hash, u64(transmute(u32)command.color) | u64(transmute(u32)command.border) << 32)
		hash = mix(hash, u64(transmute(u32)command.radius) | u64(transmute(u32)command.width) << 32)
		hash = mix(hash, u64(transmute(u32)command.border_width) | u64(command.border_style) << 32)
		hash = mix(
			hash,
			u64(transmute(u32)command.border_sides.left) | u64(transmute(u32)command.border_sides.top) << 32,
		)
		hash = mix(
			hash,
			u64(transmute(u32)command.border_sides.right) | u64(transmute(u32)command.border_sides.bottom) << 32,
		)
		if command.gradient != nil {
			hash = mix(hash, u64(transmute(u32)command.gradient.angle) | u64(command.gradient.count) << 32)
			for stop in command.gradient.stops {
				hash = mix(hash, u64(transmute(u32)stop.pos) | u64(transmute(u32)stop.color) << 32)
			}
		}
		hash = mix(hash, u64(transmute(u32)command.a.x) | u64(transmute(u32)command.b.y) << 32)
		hash = mix(hash, u64(transmute(u32)command.a.y) | u64(transmute(u32)command.b.x) << 32)
		hash = mix(hash, u64(command.font) | u64(transmute(u32)command.size) << 32)
		hash = mix(hash, u64(transmute(u32)command.opacity))
		hash = mix(hash, hash_string(command.text))
		hash = mix(hash, u64(transmute(u32)command.uv.x) | u64(transmute(u32)command.uv.y) << 32)
		hash = mix(hash, u64(transmute(u32)command.uv.w) | u64(transmute(u32)command.uv.h) << 32)
		hash = mix(hash, hash_string(command.image))
		hash = mix(hash, u64(uintptr(command.user)))
	}
	return hash
}
