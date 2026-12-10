package dui

import "base:runtime"

@(private)
focus_within :: proc(ui: ^UI, id: Id) -> bool {
	return within(ui, ui.focus, id)
}

@(private)
within :: proc(ui: ^UI, node_id, id: Id) -> bool {
	ancestor_id := node_id
	for _ in 0 ..< 256 {
		if ancestor_id == 0 do return false
		if ancestor_id == id do return true

		previous, ok := prev_get(ui, ancestor_id)
		if !ok do return false

		ancestor_id = previous.parent
	}
	return false
}

@(private)
try_cull :: proc(ui: ^UI, id: Id, box: Box) -> bool {
	if ui.cull_disabled || ui.no_cull || box.position == .Absolute || box.position == .Sticky {
		return false
	}

	painted := prev_build(ui, id)
	if painted >= 0 && .Layer in ui.previous[painted].flags {
		return false
	}
	if id in ui.uncull do return false

	remembered, remembered_ok := remembered_get(ui, id, painted)
	if !remembered_ok do return false

	parent_idx := ui.stack[len(ui.stack) - 1]
	parent_id := ui.nodes[parent_idx].id
	parent_remembered, parent_ok := remembered_get(ui, parent_id, prev_find(ui, parent_id))
	if !parent_ok do return false

	parent_resized := abs(parent_remembered.rect.w - remembered.parent_width) > 0.5
	if parent_resized do return false

	scroller, scroll_offset, rows := current_scroller(ui)
	// A rows list builds only rows near its view, and their place moves as it measures them.
	if rows do return false
	rect := remembered.rect
	if remembered.scroller == scroller {
		rect.x -= scroll_offset.x - remembered.scroll_offset.x
		rect.y -= scroll_offset.y - remembered.scroll_offset.y
	}

	clip := remembered.clip
	margin := max(clip.h, 200)
	near_y := rect.y + rect.h >= clip.y - margin && rect.y <= clip.y + clip.h + margin
	near_x := rect.x + rect.w >= clip.x - margin && rect.x <= clip.x + clip.w + margin
	if near_y && near_x do return false

	if ui.focus != 0 && focus_within(ui, id) {
		return false
	}

	for pin in ui.sel_pins {
		if within(ui, pin, id) do return false
	}

	width := box.width
	if width.kind == .Fit {
		width = fixed(rect.w)
	}

	// Painted last frame, so only the frame's record had it: culled, it must outlive that.
	if painted_whole(ui, painted) do ui.remembered[id] = remembered
	ui.culled[id] = true
	ui.last_id = id

	spacer_idx, merged := merge_culled(ui, parent_idx, width, rect)
	if merged {
		append(&ui.cull_items, Cull_Item{id = id, rect = rect, width = width})
		ui.last_node = spacer_idx
		return true
	}

	grid_spacer_idx, merged_into_grid := merge_grid_cell(
		ui,
		parent_idx,
		id,
		box.span,
		width,
		rect,
		remembered.parent_width,
	)
	if merged_into_grid {
		ui.last_node = grid_spacer_idx
		return true
	}

	culled_box := Box {
		width  = width,
		height = fixed(rect.h),
		span   = box.span,
	}
	new_node_idx := add_node(ui, id, .Box, culled_box, {.Culled, .Hidden_A11y})

	new_node := &ui.nodes[new_node_idx]
	new_node.cull_width = remembered.parent_width
	new_node.cull_first = i32(len(ui.cull_items))
	new_node.cull_count = 1
	append(&ui.cull_items, Cull_Item{id = id, rect = rect, width = width})

	ui.last_node = new_node_idx
	return true
}

@(private)
grid_column_count :: proc(node: ^Node) -> i32 {
	if .Grid not_in node.flags do return 0

	return i32(len(node.box.columns))
}

@(private)
grid_run_height :: proc(run: ^Grid_Run, row_gap: f32) -> f32 {
	height := run.rows_height
	if run.pending > 0 {
		if run.rows > 0 {
			height += row_gap
		}
		height += run.pending_height
	}
	return height
}

@(private)
merge_grid_cell :: proc(
	ui: ^UI,
	parent_idx: i32,
	id: Id,
	span: int,
	width: Size,
	rect: Rect,
	parent_width: f32,
) -> (
	i32,
	bool,
) {
	column_count := grid_column_count(&ui.nodes[parent_idx])
	if column_count == 0 || clamp(i32(span), 1, column_count) != 1 {
		return -1, false
	}

	spacer_idx := ui.nodes[parent_idx].last
	extends_run := spacer_idx >= 0 && ui.nodes[spacer_idx].grid_run > 0
	if !extends_run {
		starts_row := ui.nodes[parent_idx].grid_column == 0
		if !starts_row do return -1, false

		spacer_box := Box {
			width  = grow(),
			height = fixed(0),
			span   = int(column_count),
		}
		spacer_idx = add_node(ui, id, .Box, spacer_box, {.Culled, .Hidden_A11y})
		append(&ui.grid_runs, Grid_Run{columns = make([]f32, column_count, ui.temp)})

		new_spacer := &ui.nodes[spacer_idx]
		new_spacer.grid_run = i32(len(ui.grid_runs))
		new_spacer.cull_width = parent_width
		new_spacer.cull_first = i32(len(ui.cull_items))
	}

	parent_node := &ui.nodes[parent_idx]
	spacer := &ui.nodes[spacer_idx]
	run := &ui.grid_runs[spacer.grid_run - 1]

	item_width, _ := apply_size(width, 0, 0)
	column := parent_node.grid_column
	run.columns[column] = max(run.columns[column], item_width)
	run.pending += 1
	run.pending_height = max(run.pending_height, rect.h)
	spacer.cull_count += 1
	append(&ui.cull_items, Cull_Item{id = id, rect = rect, width = width})

	row_gap := row_gap_of(parent_node)
	parent_node.grid_column += 1
	row_done := parent_node.grid_column >= column_count
	if row_done {
		parent_node.grid_column = 0
		if run.rows > 0 {
			run.rows_height += row_gap
		}
		run.rows_height += run.pending_height
		run.rows += 1
		run.pending = 0
		run.pending_height = 0
	}

	spacer.box.height = fixed(grid_run_height(run, row_gap))
	return spacer_idx, true
}

@(private)
split_grid_run :: proc(ui: ^UI, parent_idx: i32) {
	spacer_idx := ui.nodes[parent_idx].last
	if spacer_idx < 0 || ui.nodes[spacer_idx].grid_run == 0 {
		return
	}

	spacer := &ui.nodes[spacer_idx]
	run := &ui.grid_runs[spacer.grid_run - 1]
	pending_count := run.pending
	if pending_count == 0 do return

	first_pending_idx := spacer.cull_first + spacer.cull_count - pending_count
	cull_width := spacer.cull_width
	spacer.cull_count -= pending_count
	run.pending = 0
	run.pending_height = 0
	spacer.box.height = fixed(run.rows_height)

	first_to_add: i32 = 0
	if spacer.cull_count == 0 {
		item := ui.cull_items[first_pending_idx]
		spacer.box = Box {
			width  = item.width,
			height = fixed(item.rect.h),
			span   = 1,
		}
		spacer.grid_run = 0
		spacer.cull_count = 1
		first_to_add = 1
	}

	for pending_idx in first_to_add ..< pending_count {
		item_idx := first_pending_idx + pending_idx
		item := ui.cull_items[item_idx]

		placeholder: Node
		placeholder.id = item.id
		placeholder.kind = .Box
		placeholder.flags = {.Culled, .Hidden_A11y}
		placeholder.box = Box {
			width  = item.width,
			height = fixed(item.rect.h),
			span   = 1,
		}
		placeholder.cull_width = cull_width
		placeholder.cull_first = item_idx
		placeholder.cull_count = 1
		append_child(ui, placeholder, parent_idx)
	}
}

@(private)
advance_grid_column :: proc(ui: ^UI, parent_idx: i32, child_idx: i32) {
	parent_node := &ui.nodes[parent_idx]
	column_count := grid_column_count(parent_node)
	if column_count == 0 || !in_flow(&ui.nodes[child_idx]) {
		return
	}

	span := clamp(i32(ui.nodes[child_idx].box.span), 1, column_count)
	if parent_node.grid_column + span > column_count {
		parent_node.grid_column = 0
	}
	parent_node.grid_column = (parent_node.grid_column + span) % column_count
}

@(private)
merge_culled :: proc(ui: ^UI, parent_idx: i32, width: Size, rect: Rect) -> (i32, bool) {
	parent_node := &ui.nodes[parent_idx]
	is_grid := .Grid in parent_node.flags
	is_plain_column :=
		parent_node.box.dir == .Column &&
		!parent_node.box.wrap &&
		parent_node.box.justify != .Between
	if is_grid || !is_plain_column || parent_node.last < 0 {
		return -1, false
	}

	spacer_idx := parent_node.last
	spacer := &ui.nodes[spacer_idx]
	if .Culled not_in spacer.flags do return -1, false

	if spacer.box.width != width {
		spacer_width, _ := apply_size(spacer.box.width, 0, 0)
		item_width, _ := apply_size(width, 0, 0)
		spacer.box.width = fixed(max(spacer_width, item_width))
	}
	spacer.box.height.value += parent_node.box.gap + rect.h
	spacer.cull_count += 1
	return spacer_idx, true
}

@(private)
current_scroller :: proc(ui: ^UI) -> (id: Id, offset: Vec2, rows: bool) {
	for stack_pos := len(ui.stack) - 1; stack_pos >= 0; stack_pos -= 1 {
		node_idx := ui.stack[stack_pos]
		node := &ui.nodes[node_idx]
		if .Scroll_Y in node.flags do return node.id, node.scroll, .Rows in node.flags
	}
	return 0, {}, false
}

@(private)
enter_or_cull :: proc(ui: ^UI, box: Box, loc: runtime.Source_Code_Location) -> bool {
	id := make_id(ui, loc, box.key)
	if try_cull(ui, id, box) do return false

	if box.select_text {
		region_begin(ui, id, box)
		return true
	}

	enter_node(ui, id, box)
	return true
}

@(private)
check_culled :: proc(ui: ^UI) {
	zone(.Cull_Check)

	clear(&ui.uncull)
	// The pass after a resize built every item at the new width; one more culls the far ones
	// again, so the frame settles with the tree the next frame would have.
	if ui.recull {
		ui.recull = false
		ui.dirty = true
	}
	if len(ui.culled) == 0 do return

	for &node in ui.nodes {
		if .Culled not_in node.flags do continue

		rect := node_rect(&node)
		run := ui.cull_items[node.cull_first:][:node.cull_count]

		parent_width := node.w
		gap: f32 = 0
		if node.parent >= 0 {
			parent_width = ui.nodes[node.parent].w
			gap = ui.nodes[node.parent].box.gap
		}

		parent_resized := abs(parent_width - node.cull_width) > 0.5
		if parent_resized {
			for item in run {
				ui.uncull[item.id] = true
			}
			ui.dirty = true
			ui.recull = true
			continue
		}

		clip := node.clip_rect
		overlaps_view := rect.y + rect.h > clip.y && rect.y < clip.y + clip.h
		if !overlaps_view do continue

		item_y := rect.y
		for item in run {
			item_rect := run_item_rect(&node, rect, run[0], item, &item_y, gap)
			item_visible := rect_intersect(item_rect, clip)
			if item_visible.w > 0 && item_visible.h > 0 {
				ui.uncull[item.id] = true
				ui.dirty = true
			}
		}
	}
	count(.Uncull, len(ui.uncull))
}

@(private)
run_item_rect :: proc(
	spacer: ^Node,
	spacer_rect: Rect,
	first: Cull_Item,
	item: Cull_Item,
	item_y: ^f32,
	gap: f32,
) -> Rect {
	// An outer scroll can move the run sideways as well as down.
	dx := spacer_rect.x - first.rect.x
	if spacer.grid_run > 0 {
		item_rect := item.rect
		item_rect.x += dx
		item_rect.y += spacer_rect.y - first.rect.y
		return item_rect
	}

	item_rect := Rect{item.rect.x + dx, item_y^, item.rect.w, item.rect.h}
	item_y^ += item.rect.h + gap
	return item_rect
}

culled_count :: proc(ui: ^UI) -> int {
	return len(ui.culled)
}
