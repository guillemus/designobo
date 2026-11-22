package ui

import "../platform"
import "core:math"
import "core:strings"

@(private)
INF :: f32(1e9)

@(private)
SIZE_EPSILON :: 0.01

@(private)
WINDOW_MARGIN :: 8

@(private)
pad_left :: #force_inline proc(padding: Pad) -> f32 {
	return padding.x + padding.left
}

@(private)
pad_right :: #force_inline proc(padding: Pad) -> f32 {
	return padding.x + padding.right
}

@(private)
pad_top :: #force_inline proc(padding: Pad) -> f32 {
	return padding.y + padding.top
}

@(private)
pad_bottom :: #force_inline proc(padding: Pad) -> f32 {
	return padding.y + padding.bottom
}

@(private)
size_axis :: proc(size: Size, value, min_value: f32) -> (f32, f32) {
	upper := INF
	if size.max > 0 {
		upper = size.max
	}

	switch size.kind {
	case .Fixed:
		return size.value, size.value
	case .Percent:
		return 0, 0
	case .Fit, .Grow:
		return clamp(value, size.min, upper), clamp(min_value, size.min, upper)
	}
	return value, min_value
}

@(private)
floating :: #force_inline proc(node: ^Node) -> bool {
	return node.el.float.to != .None
}

@(private)
fit_box :: proc(node_idx: i32) {
	node := &tick.nodes[node_idx]
	is_row := node.el.dir == .Row

	content_w, content_h, min_w, min_h: f32
	child_count: i32
	for child_idx := node.first; child_idx >= 0; child_idx = tick.nodes[child_idx].next {
		child := &tick.nodes[child_idx]
		if floating(child) {
			continue
		}

		if is_row {
			content_w += child.w
			if node.el.wrap {
				min_w = max(min_w, child.min_w)
			} else {
				min_w += child.min_w
			}
			content_h = max(content_h, child.h)
			min_h = max(min_h, child.min_h)
		} else {
			content_h += child.h
			min_h += child.min_h
			content_w = max(content_w, child.w)
			min_w = max(min_w, child.min_w)
		}
		child_count += 1
	}

	gaps := f32(max(child_count - 1, 0)) * node.el.gap
	if is_row {
		content_w += gaps
		if !node.el.wrap {
			min_w += gaps
		}
	} else {
		content_h += gaps
		min_h += gaps
	}
	node.count = child_count

	padding_x := pad_left(node.el.padding) + pad_right(node.el.padding)
	padding_y := pad_top(node.el.padding) + pad_bottom(node.el.padding)
	content_min_h := min_h
	if node.el.scroll {
		content_min_h = 0
	}

	node.w = content_w + padding_x
	node.h = content_h + padding_y
	node.min_w = min_w + padding_x
	node.min_h = content_min_h + padding_y
	node.w, node.min_w = size_axis(node.el.width, node.w, node.min_w)
	node.h, node.min_h = size_axis(node.el.height, node.h, node.min_h)
}

@(private)
axis_size :: #force_inline proc(node: ^Node, axis: int) -> ^f32 {
	if axis == 0 {
		return &node.w
	}
	return &node.h
}

@(private)
axis_min_size :: #force_inline proc(node: ^Node, axis: int) -> f32 {
	if axis == 0 {
		return node.min_w
	}
	return node.min_h
}

@(private)
sizing :: #force_inline proc(node: ^Node, axis: int) -> Size {
	if axis == 0 {
		return node.el.width
	}
	return node.el.height
}

@(private)
size_children :: proc(parent_idx: i32, axis: int) {
	parent := &tick.nodes[parent_idx]
	if parent.kind != .Box || parent.first < 0 {
		return
	}

	is_row := parent.el.dir == .Row
	is_main_axis := (axis == 0) == is_row
	padding_total := pad_top(parent.el.padding) + pad_bottom(parent.el.padding)
	if axis == 0 {
		padding_total = pad_left(parent.el.padding) + pad_right(parent.el.padding)
	}
	inner := axis_size(parent, axis)^ - padding_total
	no_shrink := axis == 1 && parent.el.scroll

	if parent.el.wrap && is_row && axis == 0 {
		for child_idx := parent.first; child_idx >= 0; child_idx = tick.nodes[child_idx].next {
			child := &tick.nodes[child_idx]
			if floating(child) {
				continue
			}

			width := child.el.width
			if width.kind == .Percent {
				child.w = inner * width.value
			}

			min_width := width.min
			if width.kind == .Fixed {
				min_width = child.min_w
			}
			child.w = max(min(child.w, inner), min_width)
		}
		return
	}

	if !is_main_axis {
		for child_idx := parent.first; child_idx >= 0; child_idx = tick.nodes[child_idx].next {
			child := &tick.nodes[child_idx]
			if floating(child) {
				continue
			}

			child_sizing := sizing(child, axis)
			child_size := axis_size(child, axis)
			if child_sizing.kind == .Percent {
				child_size^ = inner * child_sizing.value
			}

			limit := inner
			if no_shrink {
				limit = max(limit, child_size^)
			}

			if child_sizing.kind == .Grow {
				grow_max := INF
				if child_sizing.max > 0 {
					grow_max = child_sizing.max
				}
				child_size^ = min(limit, grow_max)
			}
			child_size^ = max(child_sizing.min, min(child_size^, limit))
		}
		return
	}

	gaps := f32(max(parent.count - 1, 0)) * parent.el.gap
	content := gaps
	for child_idx := parent.first; child_idx >= 0; child_idx = tick.nodes[child_idx].next {
		child := &tick.nodes[child_idx]
		if floating(child) {
			continue
		}

		child_sizing := sizing(child, axis)
		if child_sizing.kind == .Percent {
			axis_size(child, axis)^ = (inner - gaps) * child_sizing.value
		}
		content += axis_size(child, axis)^
	}
	remaining := inner - content

	if remaining < -SIZE_EPSILON && !no_shrink {
		shrinkable := make([dynamic]i32, 0, parent.count, context.temp_allocator)
		for child_idx := parent.first; child_idx >= 0; child_idx = tick.nodes[child_idx].next {
			child := &tick.nodes[child_idx]
			kind := sizing(child, axis).kind
			if floating(child) || kind == .Fixed || kind == .Percent {
				continue
			}

			if axis_size(child, axis)^ > axis_min_size(child, axis) + SIZE_EPSILON {
				append(&shrinkable, child_idx)
			}
		}

		for remaining < -SIZE_EPSILON && len(shrinkable) > 0 {
			largest, second: f32
			step := remaining
			for child_idx in shrinkable {
				size := axis_size(&tick.nodes[child_idx], axis)^
				if abs(size - largest) < SIZE_EPSILON {
					continue
				}

				if size > largest {
					second = largest
					largest = size
				}
				if size < largest {
					second = max(second, size)
					step = second - largest
				}
			}

			largest_count := 0
			for child_idx in shrinkable {
				size := axis_size(&tick.nodes[child_idx], axis)^
				if abs(size - largest) < SIZE_EPSILON {
					largest_count += 1
				}
			}
			step = max(step, remaining / f32(largest_count))

			for j := len(shrinkable) - 1; j >= 0; j -= 1 {
				child := &tick.nodes[shrinkable[j]]
				child_size := axis_size(child, axis)
				if abs(child_size^ - largest) >= SIZE_EPSILON {
					continue
				}

				before := child_size^
				child_size^ += step
				if child_size^ <= axis_min_size(child, axis) {
					child_size^ = axis_min_size(child, axis)
					unordered_remove(&shrinkable, j)
				}
				remaining -= child_size^ - before
			}
		}
	} else if remaining > SIZE_EPSILON {
		growable := make([dynamic]i32, 0, parent.count, context.temp_allocator)
		for child_idx := parent.first; child_idx >= 0; child_idx = tick.nodes[child_idx].next {
			child := &tick.nodes[child_idx]
			if floating(child) || sizing(child, axis).kind != .Grow {
				continue
			}
			append(&growable, child_idx)
		}

		for remaining > SIZE_EPSILON && len(growable) > 0 {
			smallest := INF
			second := INF
			step := remaining
			for child_idx in growable {
				size := axis_size(&tick.nodes[child_idx], axis)^
				if abs(size - smallest) < SIZE_EPSILON {
					continue
				}

				if size < smallest {
					second = smallest
					smallest = size
				}
				if size > smallest {
					second = min(second, size)
					step = second - smallest
				}
			}

			smallest_count := 0
			for child_idx in growable {
				size := axis_size(&tick.nodes[child_idx], axis)^
				if abs(size - smallest) < SIZE_EPSILON {
					smallest_count += 1
				}
			}
			step = min(step, remaining / f32(smallest_count))

			for j := len(growable) - 1; j >= 0; j -= 1 {
				child := &tick.nodes[growable[j]]
				child_size := axis_size(child, axis)
				if abs(child_size^ - smallest) >= SIZE_EPSILON {
					continue
				}

				before := child_size^
				grow_max := sizing(child, axis).max
				child_size^ += step
				if grow_max > 0 && child_size^ >= grow_max {
					child_size^ = grow_max
					unordered_remove(&growable, j)
				}
				remaining -= child_size^ - before
			}
		}
	}
}

@(private)
size_pass :: proc(node_idx: i32, axis: int) {
	size_children(node_idx, axis)
	for child_idx := tick.nodes[node_idx].first; child_idx >= 0; child_idx = tick.nodes[child_idx].next {
		if !floating(&tick.nodes[child_idx]) {
			size_pass(child_idx, axis)
		}
	}
}

@(private)
wrap_lines_of :: proc(node_idx: i32) -> f32 {
	node := &tick.nodes[node_idx]
	inner := node.w - pad_left(node.el.padding) - pad_right(node.el.padding)

	height, row_x, row_h: f32
	for child_idx := node.first; child_idx >= 0; child_idx = tick.nodes[child_idx].next {
		child := &tick.nodes[child_idx]
		if floating(child) {
			continue
		}

		if row_x > 0 && row_x + child.w > inner + SIZE_EPSILON {
			height += row_h + node.el.line_gap
			row_x = 0
			row_h = 0
		}
		row_x += child.w + node.el.gap
		row_h = max(row_h, child.h)
	}

	return height + row_h
}

@(private)
heights :: proc(node_idx: i32) {
	node := &tick.nodes[node_idx]
	if node.kind == .Text {
		text_wrap(node)
		node.h, node.min_h = size_axis(node.el.height, node.h, node.h)
		return
	}
	if node.kind != .Box || node.first < 0 {
		return
	}

	for child_idx := node.first; child_idx >= 0; child_idx = tick.nodes[child_idx].next {
		if !floating(&tick.nodes[child_idx]) {
			heights(child_idx)
		}
	}

	node = &tick.nodes[node_idx]
	content_h, min_h: f32
	if node.el.wrap && node.el.dir == .Row {
		content_h = wrap_lines_of(node_idx)
		min_h = content_h
	} else {
		child_count := 0
		for child_idx := node.first; child_idx >= 0; child_idx = tick.nodes[child_idx].next {
			child := &tick.nodes[child_idx]
			if floating(child) {
				continue
			}

			if node.el.dir == .Row {
				content_h = max(content_h, child.h)
				min_h = max(min_h, child.min_h)
			} else {
				content_h += child.h
				min_h += child.min_h
			}
			child_count += 1
		}

		if node.el.dir == .Column {
			gaps := f32(max(child_count - 1, 0)) * node.el.gap
			content_h += gaps
			min_h += gaps
		}
	}

	padding_y := pad_top(node.el.padding) + pad_bottom(node.el.padding)
	node.content_h = content_h + padding_y
	if node.el.scroll {
		min_h = 0
	}
	node.h, node.min_h = size_axis(node.el.height, content_h + padding_y, min_h + padding_y)
}

@(private)
anchor_at :: proc(area: Rect, anchor: Anchor) -> [2]f32 {
	fraction_x, fraction_y: f32
	switch anchor {
	case .Top_Left:
	case .Top:
		fraction_x = 0.5
	case .Top_Right:
		fraction_x = 1
	case .Left:
		fraction_y = 0.5
	case .Center:
		fraction_x = 0.5
		fraction_y = 0.5
	case .Right:
		fraction_x = 1
		fraction_y = 0.5
	case .Bottom_Left:
		fraction_y = 1
	case .Bottom:
		fraction_x = 0.5
		fraction_y = 1
	case .Bottom_Right:
		fraction_x = 1
		fraction_y = 1
	}
	return {area.x + area.w * fraction_x, area.y + area.h * fraction_y}
}

@(private)
window :: #force_inline proc() -> Rect {
	return {0, 0, platform.state.w, platform.state.h}
}

@(private)
root_size :: proc(node_idx: i32, avail: Rect) {
	node := &tick.nodes[node_idx]
	width := node.el.width
	height := node.el.height

	if width.kind == .Grow {
		max_w := INF
		if width.max > 0 {
			max_w = width.max
		}
		node.w = clamp(avail.w, width.min, max_w)
	}
	if width.kind == .Percent {
		node.w = avail.w * width.value
	}

	if height.kind == .Grow {
		max_h := INF
		if height.max > 0 {
			max_h = height.max
		}
		node.h = clamp(avail.h, height.min, max_h)
	}
	if height.kind == .Percent {
		node.h = avail.h * height.value
	}

	is_overflowing_text := node.kind == .Text && node.w > avail.w && width.kind != .Fixed
	if is_overflowing_text {
		node.w = max(avail.w, node.min_w)
	}
}

@(private)
layout_tree :: proc(node_idx: i32, avail: Rect) {
	root_size(node_idx, avail)
	size_pass(node_idx, 0)
	heights(node_idx)

	height_kind := tick.nodes[node_idx].el.height.kind
	if height_kind == .Grow || height_kind == .Percent {
		root_size(node_idx, avail)
	}
	size_pass(node_idx, 1)
}

@(private)
process_root :: proc(root_idx: i32) {
	root := &tick.nodes[root_idx]
	window_rect := window()
	if floating(root) {
		layout_tree(root_idx, window_rect)
		place_float(root_idx)
	} else {
		layout_tree(root_idx, window_rect)
		place(root_idx, root.x + root.el.offset.x, root.y + root.el.offset.y)
	}

	for i := 0; i < len(tick.floats); i += 1 {
		float_idx := tick.floats[i]
		layout_tree(float_idx, window_rect)
		place_float(float_idx)
	}

	queue_draw(root_idx)
	for i := 0; i < len(tick.floats); i += 1 {
		queue_draw(tick.floats[i])
	}
	clear(&tick.floats)
}

@(private)
queue_draw :: proc(node_idx: i32) {
	node := &tick.nodes[node_idx]
	if floating(node) && node.el.float.z > 0 {
		append(&tick.deferred, Deferred{node_idx, node.el.float.z})
		return
	}

	clip := NO_CLIP
	if floating(node) && node.el.float.clip && node.parent >= 0 {
		clip = clip_of(node.parent)
	}
	draw_tree(node_idx, clip, -1)
}

@(private)
clip_of :: proc(node_idx: i32) -> Rect {
	clip := NO_CLIP
	for ancestor_idx := node_idx; ancestor_idx >= 0; ancestor_idx = tick.nodes[ancestor_idx].parent {
		ancestor := &tick.nodes[ancestor_idx]
		if ancestor.el.clip || ancestor.el.scroll {
			ancestor_rect := Rect{ancestor.x, ancestor.y, ancestor.w, ancestor.h}
			clip = intersect(clip, ancestor_rect)
		}
		if floating(ancestor) {
			break
		}
	}
	return clip
}

@(private)
place_float :: proc(node_idx: i32) {
	node := &tick.nodes[node_idx]
	float_spec := node.el.float

	target := window()
	switch float_spec.to {
	case .None, .Window:
	case .Rect:
		target = float_spec.rect
	case .Parent:
		if node.parent >= 0 {
			parent := &tick.nodes[node.parent]
			target = {parent.x, parent.y, parent.w, parent.h}
		}
	case .Element:
		if element_rect, ok := rect_of(float_spec.id); ok {
			target = element_rect
		}
	}

	target_point := anchor_at(target, float_spec.on)
	self_point := anchor_at({0, 0, node.w, node.h}, float_spec.self)
	x := target_point.x - self_point.x + float_spec.offset.x
	y := target_point.y - self_point.y + float_spec.offset.y
	if float_spec.clamp {
		x = clamp(x, WINDOW_MARGIN, max(platform.state.w - node.w - WINDOW_MARGIN, WINDOW_MARGIN))
		y = clamp(y, WINDOW_MARGIN, max(platform.state.h - node.h - WINDOW_MARGIN, WINDOW_MARGIN))
	}

	place(node_idx, x + node.el.offset.x, y + node.el.offset.y)
}

@(private)
place :: proc(node_idx: i32, x, y: f32) {
	node := &tick.nodes[node_idx]
	node.x = x
	node.y = y
	tick.rects[node.id] = {x, y, node.w, node.h}
	if node.kind != .Box || node.first < 0 {
		return
	}

	content_x := x + pad_left(node.el.padding)
	content_y := y + pad_top(node.el.padding)
	inner_w := node.w - pad_left(node.el.padding) - pad_right(node.el.padding)
	inner_h := node.h - pad_top(node.el.padding) - pad_bottom(node.el.padding)

	scroll_offset: f32
	if node.el.scroll {
		scroll := scroll_state(node.id)
		scroll.content = node.content_h
		scroll.view = {x, y, node.w, node.h}
		max_scroll := max(scroll.content - node.h, 0)
		scroll.y = clamp(scroll.y, 0, max_scroll)
		scroll.to = clamp(scroll.to, 0, max_scroll)
		ratio := pixel_ratio()
		scroll_offset = math.round(scroll.y * ratio) / ratio
	}

	if node.el.wrap && node.el.dir == .Row {
		row_x, row_y, row_h: f32
		row_start := node.first
		for row_start >= 0 {
			for row_start >= 0 && floating(&tick.nodes[row_start]) {
				row_start = tick.nodes[row_start].next
			}
			if row_start < 0 {
				break
			}

			row_w: f32
			row_h = 0
			row_end := row_start
			row_count := 0
			for child_idx := row_start; child_idx >= 0; child_idx = tick.nodes[child_idx].next {
				child := &tick.nodes[child_idx]
				if floating(child) {
					continue
				}

				overflows := row_count > 0 && row_w + node.el.gap + child.w > inner_w + SIZE_EPSILON
				if overflows {
					break
				}

				lead_gap: f32
				if row_count > 0 {
					lead_gap = node.el.gap
				}
				row_w += lead_gap + child.w
				row_h = max(row_h, child.h)
				row_count += 1
				row_end = tick.nodes[child_idx].next
			}

			extra := max(inner_w - row_w, 0)
			row_x = 0
			switch node.el.justify {
			case .Start, .Between:
			case .Center:
				row_x = extra / 2
			case .End:
				row_x = extra
			}

			for child_idx := row_start; child_idx != row_end; child_idx = tick.nodes[child_idx].next {
				child := &tick.nodes[child_idx]
				if floating(child) {
					continue
				}

				cross_offset: f32
				switch node.el.align {
				case .Start:
				case .Center:
					cross_offset = (row_h - child.h) / 2
				case .End:
					cross_offset = row_h - child.h
				}

				child_x := content_x + row_x + child.el.offset.x
				child_y := content_y + row_y + cross_offset - scroll_offset + child.el.offset.y
				place(child_idx, child_x, child_y)
				row_x += child.w + node.el.gap
			}

			row_y += row_h + node.el.line_gap
			row_start = row_end
		}
		return
	}

	is_row := node.el.dir == .Row
	content := f32(max(node.count - 1, 0)) * node.el.gap
	for child_idx := node.first; child_idx >= 0; child_idx = tick.nodes[child_idx].next {
		child := &tick.nodes[child_idx]
		if floating(child) {
			continue
		}

		if is_row {
			content += child.w
		} else {
			content += child.h
		}
	}

	main_size := inner_h
	if is_row {
		main_size = inner_w
	}
	extra := max(main_size - content, 0)

	child_gap := node.el.gap
	main_pos: f32
	switch node.el.justify {
	case .Start:
	case .Center:
		main_pos = extra / 2
	case .End:
		main_pos = extra
	case .Between:
		if node.count > 1 {
			child_gap += extra / f32(node.count - 1)
		}
	}

	for child_idx := node.first; child_idx >= 0; child_idx = tick.nodes[child_idx].next {
		child := &tick.nodes[child_idx]
		if floating(child) {
			continue
		}

		cross := inner_w - child.w
		if is_row {
			cross = inner_h - child.h
		}

		cross_offset: f32
		switch node.el.align {
		case .Start:
		case .Center:
			cross_offset = cross / 2
		case .End:
			cross_offset = cross
		}

		if is_row {
			child_x := content_x + main_pos + child.el.offset.x
			child_y := content_y + cross_offset - scroll_offset + child.el.offset.y
			place(child_idx, child_x, child_y)
			main_pos += child.w + child_gap
		} else {
			child_x := content_x + cross_offset + child.el.offset.x
			child_y := content_y + main_pos - scroll_offset + child.el.offset.y
			place(child_idx, child_x, child_y)
			main_pos += child.h + child_gap
		}
	}
}

@(private)
style_of :: proc(node: ^Node) -> Surface_Style {
	style := surface_style(node.el.surface)
	if node.el.fill.a > 0 {
		style.fill = node.el.fill
	}
	if node.el.line.a > 0 {
		style.line = node.el.line
	}
	if node.el.radius > 0 {
		style.radius = node.el.radius
	}
	if node.el.shadow.color.a > 0 {
		style.shadow = node.el.shadow
	}
	return style
}

@(private)
draw_tree :: proc(node_idx: i32, clip: Rect, parent_hit: i32) {
	node := &tick.nodes[node_idx]
	area := Rect{node.x, node.y, node.w, node.h}
	visible := intersect(area, clip)
	style := style_of(node)

	if !node.el.passive {
		if style.fill.a > 0 || style.line.a > 0 || node.el.block {
			node.flags += {.Capture}
		}
		if node.el.scroll {
			node.flags += {.Scroll, .Capture}
		}
		if floating(node) {
			node.flags += {.Float}
		}
	}

	hit_idx := parent_hit
	wants_hit := node.flags != {} || node.el.cursor != .Default
	if !node.el.passive && wants_hit {
		hit_idx = i32(len(tick.hits))
		new_hit := Hit {
			id     = node.id,
			parent = parent_hit,
			rect   = visible,
			flags  = node.flags,
			cursor = node.el.cursor,
		}
		append(&tick.hits, new_hit)
	}

	if node.el.role != "" && visible.w >= 1 && visible.h >= 1 {
		target_label := strings.clone(node.el.label, platform.swap_alloc(&tick.labels))
		target := Target {
			id    = node.id,
			rect  = visible,
			role  = node.el.role,
			label = target_label,
			layer = len(tick.hits),
			hit   = hit_idx,
		}
		append(&tick.targets, target)
	}

	if node.el.drag_window {
		for &drag_rect in platform.state.drag {
			if drag_rect.w == 0 {
				drag_rect = area
				break
			}
		}
	}

	if visible.w <= 0 || visible.h <= 0 {
		if node.kind != .Box || node.el.clip || node.el.scroll {
			return
		}
	}

	paint_clip = clip
	if style.shadow.color.a > 0 {
		paint_shadow(area, style.shadow, style.radius)
	}
	if style.fill.a > 0 {
		paint_rect(area, style.fill, style.radius)
	}
	if node.el.background != nil {
		node.el.background(area, node.el.background_data)
		node = &tick.nodes[node_idx]
		paint_clip = clip
	}

	switch node.kind {
	case .Box:
	case .Text:
		text_draw(node)
		if .Selectable in node.flags {
			text_info(node)
		}
	case .Icon:
		paint_icon(node.icon, area, node.color)
	case .Custom:
		if node.draw != nil {
			node.draw(area, node.data)
		}
	}

	if node.first >= 0 {
		child_clip := clip
		if node.el.clip || node.el.scroll {
			child_clip = intersect(clip, area)
		}

		for child_idx := node.first; child_idx >= 0; child_idx = tick.nodes[child_idx].next {
			if !floating(&tick.nodes[child_idx]) {
				draw_tree(child_idx, child_clip, hit_idx)
			}
		}
		node = &tick.nodes[node_idx]
	}

	paint_clip = clip
	if style.line.a > 0 {
		stroke_width: f32 = 1
		if node.el.line_w > 0 {
			stroke_width = node.el.line_w
		}

		if node.el.edges == {} {
			if node.el.dashed {
				paint_dashed(area, style.line, style.radius, stroke_width)
			} else {
				paint_stroke(area, style.line, style.radius, stroke_width)
			}
		} else {
			hairline := 1 / pixel_ratio()
			if .Top in node.el.edges {
				paint_rect({area.x, area.y, area.w, hairline}, style.line)
			}
			if .Bottom in node.el.edges {
				paint_rect({area.x, area.y + area.h - hairline, area.w, hairline}, style.line)
			}
			if .Left in node.el.edges {
				paint_rect({area.x, area.y, hairline, area.h}, style.line)
			}
			if .Right in node.el.edges {
				paint_rect({area.x + area.w - hairline, area.y, hairline, area.h}, style.line)
			}
		}
	}

	if node.el.dividers.a > 0 && node.first >= 0 {
		divider_clip := clip
		if node.el.clip || node.el.scroll {
			divider_clip = intersect(clip, area)
		}
		paint_clip = divider_clip

		prev_child: ^Node
		for child_idx := node.first; child_idx >= 0; child_idx = tick.nodes[child_idx].next {
			child := &tick.nodes[child_idx]
			if floating(child) {
				continue
			}

			if prev_child != nil {
				if node.el.dir == .Row {
					divider_x := (prev_child.x + prev_child.w + child.x) / 2
					paint_vline(divider_x, area.y, area.y + area.h, node.el.dividers)
				} else {
					divider_y := (prev_child.y + prev_child.h + child.y) / 2
					paint_hline(area.x, area.x + area.w, divider_y, node.el.dividers)
				}
			}
			prev_child = child
		}
		paint_clip = clip
	}

	if node.el.scroll {
		scroll_bar_draw(node.id, area)
	}
}
