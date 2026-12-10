package dui

import "core:slice"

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
	Gpu, // a region drawn by the app's own GPU work (region_gpu)
	// What follows up to the matching Transform_End draws through `mat` (Box.transform), from
	// the coordinates before it to those after. rect is what it covers before.
	Transform_Begin,
	Transform_End,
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
	callback:     rawptr,
	id:           Id,
	rtl:          bool,
	mat:          Mat3,
}

@(private)
Paint_State :: struct {
	clip:  Rect,
	alpha: f32,
}

@(private)
fade :: proc(ui: ^UI, color: Color) -> Color {
	alpha := ui_alpha(ui)
	if alpha >= 1 do return color

	return {color.r, color.g, color.b, u8(f32(color.a) * alpha)}
}

@(private)
ui_alpha :: proc(ui: ^UI) -> f32 {
	if ui.paint_alpha <= 0 do return 1

	return ui.paint_alpha
}

draw_rect :: proc(
	ui: ^UI,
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
	if fill.a == 0 && !has_gradient && !has_border {
		return
	}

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

draw_line :: proc(ui: ^UI, a, b: Vec2, width: f32, color: Color) {
	command := Command {
		kind  = .Line,
		a     = a,
		b     = b,
		width = width,
		color = fade(ui, color),
	}
	append(&ui.commands, command)
}

draw_text :: proc(
	ui: ^UI,
	pos: Vec2,
	text: string,
	font: Font,
	size: f32,
	color: Color,
	rtl := false,
) {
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

draw_shadow :: proc(ui: ^UI, rect: Rect, radius: f32, shadow: Shadow) {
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

// Calls Config.draw_host (Renderer.draw_host) with user here in paint order, e.g. in a region's
// draw.
draw_host :: proc(ui: ^UI, rect: Rect, user: rawptr) {
	append(&ui.commands, Command{kind = .Host, rect = rect, user = user})
}

@(private)
set_clip :: proc(ui: ^UI, rect: Rect, on: bool) {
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

@(private)
LONG_LINE :: 4096

// The part of a long left-to-right line inside the current clip, with a few ems of context on each
// side, so a huge pasted line costs the renderer what fits on screen rather than all of it.
@(private)
visible_span :: proc(
	ui: ^UI,
	text_layout: ^Text_Layout,
	line: Line,
	x: f32,
) -> (
	start, end: int,
	start_x: f32,
) {
	start, end, start_x = line.start, line.end, x
	if line.shape == nil || line.shape.rtl do return

	clip := Rect{0, 0, -1, -1}
	for command_idx := len(ui.commands) - 1; command_idx >= 0; command_idx -= 1 {
		if ui.commands[command_idx].kind == .Clip {
			clip = ui.commands[command_idx].rect
			break
		}
	}
	if clip.w < 0 do return

	clusters := line.shape.clusters[:]
	rel_start := line.start - line.para_start
	rel_end := line.end - line.para_start
	margin := 8 * text_layout.size
	left := clip.x - x + line.x0 - margin
	right := clip.x + clip.w - x + line.x0 + margin

	first_visible, _ := slice.binary_search_by(
		clusters,
		left,
		proc(cluster: Cluster, at: f32) -> slice.Ordering {
			return .Less if cluster.x + cluster.w <= at else .Greater
		},
	)
	past_visible, _ := slice.binary_search_by(
		clusters,
		right,
		proc(cluster: Cluster, at: f32) -> slice.Ordering {
			return .Less if cluster.x < at else .Greater
		},
	)
	// Past 2^24 em, f32 positions stop advancing and every cluster lands on the same x.
	most := int((right - left) / (0.05 * max(text_layout.size, 1))) + 64
	past_visible = min(past_visible, first_visible + most)

	lo := rel_start
	if first_visible < len(clusters) do lo = clamp(int(clusters[first_visible].offset), rel_start, rel_end)
	hi := rel_end
	if past_visible < len(clusters) do hi = clamp(int(clusters[past_visible].offset), lo, rel_end)

	start_x = x + cluster_x(line.shape, lo) - line.x0
	return line.para_start + lo, line.para_start + hi, start_x
}

draw_layout :: proc(ui: ^UI, text_layout: ^Text_Layout, x, y, w: f32, align: Align, color: Color) {
	align_text(text_layout, w, align)
	for line in text_layout.lines {
		if line.end <= line.start do continue

		origin := text_origin(text_layout, line, x + line.x, y)
		if !is_bidi(line) {
			start, end := line.start, line.end
			if end - start > LONG_LINE do start, end, origin.x = visible_span(ui, text_layout, line, origin.x)
			draw_text(
				ui,
				origin,
				text_layout.text[start:end],
				text_layout.font,
				text_layout.size,
				color,
			)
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
	ui: ^UI,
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
		if start > end || (start == end && !continues_below) {
			continue
		}

		if is_bidi(line) {
			for span in range_spans(text_layout, line_idx, start, end, ui.temp) {
				draw_rect(
					ui,
					{
						x + span[0] - pad,
						y + line.y,
						span[1] - span[0] + pad * 2,
						text_layout.line_h,
					},
					color,
					radius,
				)
			}
			if continues_below && !line.soft {
				mark := text_layout.size * 0.35
				mark_x := line.x + line.width
				if line.rtl do mark_x = line.x - mark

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

		draw_rect(
			ui,
			{x + x0 - pad, y + line.y, x1 - x0 + pad * 2, text_layout.line_h},
			color,
			radius,
		)
	}
}

// The clip inside a transformed box until a box in it clips: the transform's frame starts unclipped,
// and the renderer keeps the clip from outside it.
@(private)
UNCLIPPED :: Rect{-1e7, -1e7, 2e7, 2e7}

@(private)
paint_node :: proc(ui: ^UI, node_idx: i32, clip: Rect, parent: Id) {
	node := &ui.nodes[node_idx]
	rect := node_rect(node)
	clip := clip

	saved_world, saved_frame := ui.paint_world, ui.paint_frame
	transformed := false
	// The web host draws no transforms yet, so input there mustn't follow them either.
	if ODIN_OS != .JS && transform_set(node.box.transform) {
		local, back := transform_matrix(node.box.transform, rect)
		world := mat3_mul(ui.paint_world, local)
		inverse, ok := mat3_inverse(world)
		if back || !ok do return

		append(
			&ui.frames,
			Hit_Frame{inverse = inverse, clip = screen_clip(ui, clip), world = world},
		)
		ui.paint_frame = i32(len(ui.frames) - 1)
		ui.paint_world = world
		append(
			&ui.commands,
			Command{kind = .Transform_Begin, mat = local, rect = paint_bounds(ui, node_idx)},
		)
		clip = UNCLIPPED
		transformed = true
	}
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
		append(
			&ui.hits,
			Hit {
				id = node.id,
				rect = hit_rect,
				flags = node.flags,
				radius = node.box.radius,
				frame = ui.paint_frame,
			},
		)
	}

	parent_width := node.w
	if node.parent >= 0 {
		parent_width = ui.nodes[node.parent].w
	}
	if int(node_idx) >= len(ui.current) do resize(&ui.current, len(ui.nodes))
	ui.current[node_idx] = Prev {
		id            = node.id,
		rect          = rect,
		clip          = clip,
		parent        = parent,
		flags         = node.flags,
		cursor        = node.box.cursor,
		scroll_offset = ui.paint_scroll,
		scroller      = ui.paint_scroller,
		parent_width  = parent_width,
		frame         = ui.paint_frame,
	}
	if .Culled in node.flags {
		remember_culled_run(ui, node, rect, clip, parent_width)
	}

	visible_rect := rect_intersect(rect, clip)
	visible := visible_rect.w > 0 && visible_rect.h > 0
	if visible || .Layer in node.flags {
		if node.box.shadow.color.a > 0 {
			draw_shadow(ui, rect, node.box.radius, node.box.shadow)
		}

		gradient := &node.look.gradient
		fill := node.look.fill
		if ui.see_through && node.box.material != .None {
			fill = {}
		}
		if node.box.image != "" {
			draw_rect(ui, rect, fill, node.box.radius, gradient = gradient)
			draw_image(ui, rect, node.box.image, node.box.fit, node.box.radius)
			if !node.box.border_above {
				paint_border(ui, node, rect)
			}
		} else if node.box.border_above {
			draw_rect(ui, rect, fill, node.box.radius, gradient = gradient)
		} else {
			draw_rect(
				ui,
				rect,
				fill,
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
			draw_layout(
				ui,
				node.layout,
				content_x,
				content_y,
				content_w,
				node.text_align,
				node.style.color,
			)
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

	// Sticky children paint over the siblings that scroll under them.
	stuck := false
	for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
		child := &ui.nodes[child_idx]
		if .Layer in child.flags do continue

		if child.box.position == .Sticky {
			stuck = true
			continue
		}

		paint_node(ui, child_idx, child_clip, node.id)
	}
	for child_idx := node.first; stuck && child_idx >= 0; child_idx = ui.nodes[child_idx].next {
		child := &ui.nodes[child_idx]
		if .Layer not_in child.flags && child.box.position == .Sticky {
			paint_node(ui, child_idx, child_clip, node.id)
		}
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

	shows_ring :=
		ui.focus_visible && ui.window_focused && .Focusable in node.flags && node.box.focus == {}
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
	if transformed {
		append(&ui.commands, Command{kind = .Transform_End})
		ui.paint_world, ui.paint_frame = saved_world, saved_frame
	}
	if is_drag_source {
		ui.drag_command_end = len(ui.commands)
		if ui.drag.hide {
			ui.drag_saved = make(
				[dynamic]Command,
				0,
				ui.drag_command_end - ui.drag_command_start,
				ui.temp,
			)
			append(&ui.drag_saved, ..ui.commands[ui.drag_command_start:ui.drag_command_end])
			resize(&ui.commands, ui.drag_command_start)
			set_clip(ui, clip, clip != ui.full_clip)
		}
	}
	ui.paint_alpha = saved_alpha
}

// clip, in the current transform's frame, as upright bounds on screen within the frames around it.
@(private)
screen_clip :: proc(ui: ^UI, clip: Rect) -> Rect {
	if ui.paint_frame == 0 do return clip

	outer := ui.frames[ui.paint_frame].clip
	if clip == UNCLIPPED do return outer

	bounds, ok := mat3_bounds(ui.paint_world, clip)
	if !ok do return outer

	return rect_intersect(outer, bounds)
}

// What a box and the boxes in it may paint over, before its own transform: shadows, focus rings
// and transformed children included.
@(private)
paint_bounds :: proc(ui: ^UI, node_idx: i32) -> Rect {
	node := &ui.nodes[node_idx]
	bounds := node_rect(node)
	if shadow := node.box.shadow; shadow.color.a > 0 {
		reach := shadow.blur + max(shadow.spread, 0)
		cast_by := Rect {
			bounds.x + shadow.offset.x - reach,
			bounds.y + shadow.offset.y - reach,
			bounds.w + reach * 2,
			bounds.h + reach * 2,
		}
		bounds = rect_union(bounds, cast_by)
	}
	ring := ui.styles.focus_ring.offset + ui.styles.focus_ring.width
	bounds = {bounds.x - ring, bounds.y - ring, bounds.w + ring * 2, bounds.h + ring * 2}
	if .Clip in node.flags do return bounds

	for child_idx := node.first; child_idx >= 0; child_idx = ui.nodes[child_idx].next {
		child := &ui.nodes[child_idx]
		if .Layer in child.flags do continue

		inside := paint_bounds(ui, child_idx)
		if transform_set(child.box.transform) {
			local, _ := transform_matrix(child.box.transform, node_rect(child))
			if moved, ok := mat3_bounds(local, inside); ok do inside = moved
		}
		bounds = rect_union(bounds, inside)
	}
	return bounds
}

@(private)
paint_border :: proc(ui: ^UI, node: ^Node, rect: Rect) {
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
layer_parent :: proc(ui: ^UI, node_idx: i32) -> Id {
	parent_idx := ui.nodes[node_idx].parent
	if parent_idx < 0 do return 0

	return ui.nodes[parent_idx].id
}

@(private)
remember_culled_run :: proc(ui: ^UI, node: ^Node, rect: Rect, clip: Rect, parent_width: f32) {
	run := ui.cull_items[node.cull_first:][:node.cull_count]
	parent_resized := abs(parent_width - node.cull_width) > 0.5
	if parent_resized {
		for item in run {
			delete_key(&ui.remembered, item.id)
		}
		return
	}

	run_moved := abs(rect.y - run[0].rect.y) > 0.5 || abs(rect.x - run[0].rect.x) > 0.5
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

paint_all :: proc(ui: ^UI) {
	zone(.Paint)

	clear(&ui.commands)
	clear(&ui.hits)
	resize(&ui.current, len(ui.nodes))
	slice.zero(ui.current[:])

	ui.paint_alpha = 1
	clear(&ui.frames)
	append(&ui.frames, Hit_Frame{inverse = MAT3_IDENTITY, clip = UNCLIPPED, world = MAT3_IDENTITY})
	ui.paint_frame = 0
	ui.paint_world = MAT3_IDENTITY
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

	paint_backdrop(ui)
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

// Over a see-through window, paints the window background everywhere but the material boxes,
// which then show the system material behind the window.
@(private)
paint_backdrop :: proc(ui: ^UI) {
	ui.see_through = false
	if !ui.vibrancy || ui.system.reduce_transparency || ui.system.forced_colors {
		return
	}

	open := make([dynamic]Rect, 0, 8, ui.temp)
	append(&open, ui.full_clip)
	for &node in ui.nodes {
		if node.box.material == .None || .Culled in node.flags || .Layer in node.flags {
			continue
		}

		cut := rect_intersect(node_rect(&node), ui.full_clip)
		if cut.w <= 0 || cut.h <= 0 {
			continue
		}

		ui.see_through = true
		pieces := make([dynamic]Rect, 0, len(open) * 4, ui.temp)
		for piece in open {
			hit := rect_intersect(piece, cut)
			if hit.w <= 0 || hit.h <= 0 {
				append(&pieces, piece)
				continue
			}

			right := piece.x + piece.w
			bottom := piece.y + piece.h
			append(&pieces, Rect{piece.x, piece.y, piece.w, hit.y - piece.y})
			append(&pieces, Rect{piece.x, hit.y + hit.h, piece.w, bottom - hit.y - hit.h})
			append(&pieces, Rect{piece.x, hit.y, hit.x - piece.x, hit.h})
			append(&pieces, Rect{hit.x + hit.w, hit.y, right - hit.x - hit.w, hit.h})
		}
		open = pieces
	}
	if !ui.see_through do return

	for piece in open {
		if piece.w > 0 && piece.h > 0 {
			draw_rect(ui, piece, ui.styles.background, 0)
		}
	}
}

@(private)
hash_commands :: proc(ui: ^UI) -> u64 {
	zone(.Hash)

	hash: u64 = 1469598103934665603
	for command in ui.commands {
		hash = mix(hash, u64(command.kind))
		hash = mix(
			hash,
			u64(transmute(u32)command.rect.x) | u64(transmute(u32)command.rect.y) << 32,
		)
		hash = mix(
			hash,
			u64(transmute(u32)command.rect.w) | u64(transmute(u32)command.rect.h) << 32,
		)
		hash = mix(
			hash,
			u64(transmute(u32)command.color) | u64(transmute(u32)command.border) << 32,
		)
		hash = mix(
			hash,
			u64(transmute(u32)command.radius) | u64(transmute(u32)command.width) << 32,
		)
		hash = mix(hash, u64(transmute(u32)command.border_width) | u64(command.border_style) << 32)
		hash = mix(
			hash,
			u64(transmute(u32)command.border_sides.left) |
			u64(transmute(u32)command.border_sides.top) << 32,
		)
		hash = mix(
			hash,
			u64(transmute(u32)command.border_sides.right) |
			u64(transmute(u32)command.border_sides.bottom) << 32,
		)
		if command.gradient != nil {
			hash = mix(
				hash,
				u64(transmute(u32)command.gradient.angle) | u64(command.gradient.count) << 32,
			)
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
		hash = mix(hash, u64(uintptr(command.callback)) ~ u64(command.id))
		if command.kind == .Transform_Begin {
			for value in command.mat {
				hash = mix(hash, u64(transmute(u32)value))
			}
		}
	}
	return hash
}
