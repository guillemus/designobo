package dui

@(private)
focus_within :: proc(ui: ^UI, id: Id) -> bool {
	if ui.focus == 0 || id == 0 do return false
	if ui.focus == id do return true

	if ui.focus_ancestors_for != ui.focus {
		clear(&ui.focus_ancestors)
		ui.focus_ancestors_for = ui.focus
		ancestor_id := ui.focus
		for _ in 0 ..< 256 {
			if ancestor_id == 0 do break
			append(&ui.focus_ancestors, ancestor_id)
			at := prev_find(ui, ancestor_id)
			if at < 0 do break
			ancestor_id = ui.previous[at].parent
		}
	}
	for anc in ui.focus_ancestors {
		if anc == id do return true
	}
	return false
}

@(private)
within :: proc(ui: ^UI, node_id, id: Id) -> bool {
	ancestor_id := node_id
	for _ in 0 ..< 256 {
		if ancestor_id == 0 do return false
		if ancestor_id == id do return true

		at := prev_find(ui, ancestor_id)
		if at < 0 do return false

		ancestor_id = ui.previous[at].parent
	}
	return false
}

@(private)
cull_push :: #force_inline proc(ui: ^UI, node_idx: i32) {
	node := &ui.nodes[node_idx]
	ctx := Cull_Ctx {
		parent_idx      = node_idx,
		parent_gap      = node.gap,
		is_grid         = .Grid in node.flags,
		is_plain_column = .Grid not_in node.flags &&
		                  node.dir == .Column &&
		                  .Wrap not_in node.bits &&
		                  node.justify != .Between,
	}
	if len(ui.cull_stack) > 0 {
		outer := &ui.cull_stack[len(ui.cull_stack) - 1]
		ctx.scroller = outer.scroller
		ctx.scroll_offset = outer.scroll_offset
		ctx.in_rows = outer.in_rows
	}
	if .Scroll_Y in node.flags {
		ctx.scroller = node.id
		ctx.scroll_offset = ui.node_extras[node.extra_idx].scroll if node.extra_idx >= 0 else {}
		ctx.in_rows = .Rows in node.flags
	}
	append(&ui.cull_stack, ctx)
}

@(private)
try_cull :: #force_inline proc(ui: ^UI, id: Id, box: Box) -> bool {
	return try_cull_fast(ui, id, box.position, box.width, box.span)
}

@(private)
try_cull_fast :: proc(ui: ^UI, id: Id, position: Position, box_width: Size, span: int) -> bool {
	if ui.cull_disabled || ui.no_cull || position == .Absolute || position == .Sticky {
		return false
	}

	ctx := &ui.cull_stack[len(ui.cull_stack) - 1]
	if ctx.in_rows do return false
	if ctx.parent_checked && !ctx.parent_ok do return false
	if len(ui.uncull) > 0 && id in ui.uncull do return false

	rect: Rect
	orig_rect: Rect
	grp: Remembered_Group
	rem_idx: i32 = -1
	from_painted := false

	// Fast streaming cursor hit for consecutive culled rows (zero hash lookups!).
	found := false
	cursor := ui.rem_cursor
	if int(cursor) < len(ui.rem_items) {
		item := &ui.rem_items[cursor]
		if item.id == id && item.group >= 0 {
			orig_rect = item.rect
			grp = ui.rem_groups[item.group]
			rem_idx = cursor
			ui.rem_cursor = cursor + 1
			found = true
		}
	}

	if !found {
		painted := prev_build(ui, id)
		if painted >= 0 {
			entry := &ui.previous[painted]
			if .Layer in entry.flags do return false
			if .Culled not_in entry.flags {
				orig_rect = entry.rect
				grp = {entry.clip, entry.scroll_offset, entry.scroller, entry.parent_width}
				from_painted = true
				found = true
			}
		}
		if !found {
			if len(ui.rem_index) == 0 do return false
			idx, ok := ui.rem_index[id]
			if !ok do return false
			item := &ui.rem_items[idx]
			if item.group < 0 do return false
			orig_rect = item.rect
			grp = ui.rem_groups[item.group]
			rem_idx = idx
			ui.rem_cursor = idx + 1
		}
	}

	if !ctx.parent_checked {
		ctx.parent_checked = true
		parent_id := ui.nodes[ctx.parent_idx].id
		if parent_rem, ok := remembered_get(ui, parent_id, prev_find(ui, parent_id)); ok {
			ctx.parent_width = parent_rem.rect.w
			ctx.parent_ok = true
		} else {
			return false
		}
	}

	if abs(ctx.parent_width - grp.parent_width) > 0.5 do return false

	rect = orig_rect
	if grp.scroller == ctx.scroller {
		rect.x -= ctx.scroll_offset.x - grp.scroll_offset.x
		rect.y -= ctx.scroll_offset.y - grp.scroll_offset.y
	}

	clip := grp.clip
	margin := max(clip.h, 200)
	near_y := rect.y + rect.h >= clip.y - margin && rect.y <= clip.y + clip.h + margin
	near_x := rect.x + rect.w >= clip.x - margin && rect.x <= clip.x + clip.w + margin
	if near_y && near_x do return false

	if ui.focus != 0 && focus_within(ui, id) do return false
	if len(ui.sel_pins) > 0 {
		for pin in ui.sel_pins {
			if within(ui, pin, id) do return false
		}
	}

	width := box_width
	if width.kind == .Fit do width = fixed(rect.w)

	// Painted last frame, so only the frame's record had it: culled, it must outlive that.
	if from_painted {
		rem_idx = rem_put(ui, id, orig_rect, grp)
	}
	ui.last_id = id

	parent_idx := ctx.parent_idx
	if ctx.is_plain_column {
		parent_node := &ui.nodes[parent_idx]
		spacer_idx := parent_node.last
		if spacer_idx >= 0 {
			spacer := &ui.nodes[spacer_idx]
			if .Culled in spacer.flags {
				if spacer.width_kind != width.kind ||
				   spacer.width_val != width.value ||
				   width.min != 0 ||
				   width.max != 0 ||
				   .Has_Bounds in spacer.bits {
					sp_w := node_width(ui, spacer)
					if sp_w != width {
						spacer_width, _ := apply_size(sp_w, 0, 0)
						item_width, _ := apply_size(width, 0, 0)
						node_set_width(ui, spacer, fixed(max(spacer_width, item_width)))
					}
				}
				spacer.height_val += ctx.parent_gap + rect.h
				ui.node_extras[spacer.extra_idx].cull_count += 1
				append(&ui.cull_items, Cull_Item{id = id, rect = rect, width = width, rem_idx = rem_idx})
				ui.last_node = spacer_idx
				return true
			}
		}
	} else if ctx.is_grid {
		grid_spacer_idx, merged_into_grid := merge_grid_cell(
			ui,
			parent_idx,
			id,
			span,
			width,
			rect,
			grp.parent_width,
			rem_idx,
		)
		if merged_into_grid {
			ui.last_node = grid_spacer_idx
			return true
		}
	}

	new_node_idx := add_culled_node(
		ui,
		parent_idx,
		id,
		width,
		rect.h,
		i32(span),
		grp.parent_width,
		i32(len(ui.cull_items)),
		1,
	)
	append(&ui.cull_items, Cull_Item{id = id, rect = rect, width = width, rem_idx = rem_idx})

	ui.last_node = new_node_idx
	return true
}

@(private)
add_culled_node :: proc(
	ui: ^UI,
	parent_idx: i32,
	id: Id,
	width: Size,
	height: f32,
	span: i32,
	cull_width: f32,
	cull_first: i32,
	cull_count: i32,
	link_grid := true,
) -> i32 {
	new_node_idx := alloc_linked_child(ui, parent_idx) if link_grid else alloc_child(ui, parent_idx)
	node := &ui.nodes[new_node_idx]
	node.id = id
	node.kind = .Box
	node.flags = {.Culled, .Hidden_A11y}
	node.width_kind = width.kind
	node.width_val = width.value
	node.height_kind = .Fixed
	node.height_val = height

	ex := node_extra_mut(ui, node)
	if width.min != 0 || width.max != 0 {
		ex.min_w = width.min
		ex.max_w = width.max
		node.bits += {.Has_Bounds}
	}
	ex.span = span
	ex.cull_width = cull_width
	ex.cull_first = cull_first
	ex.cull_count = cull_count

	if link_grid do finish_linked_child(ui, parent_idx, new_node_idx)
	return new_node_idx
}

@(private)
grid_column_count :: proc(ui: ^UI, node: ^Node) -> i32 {
	if .Grid not_in node.flags || node.extra_idx < 0 do return 0

	return i32(len(ui.node_extras[node.extra_idx].columns))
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
	rem_idx: i32,
) -> (
	i32,
	bool,
) {
	column_count := grid_column_count(ui, &ui.nodes[parent_idx])
	if column_count == 0 || clamp(i32(span), 1, column_count) != 1 {
		return -1, false
	}

	spacer_idx := ui.nodes[parent_idx].last
	extends_run := false
	if spacer_idx >= 0 {
		if sp_ex := node_extra(ui, &ui.nodes[spacer_idx]); sp_ex != nil && sp_ex.grid_run > 0 {
			extends_run = true
		}
	}
	if !extends_run {
		parent_ex := node_extra(ui, &ui.nodes[parent_idx])
		starts_row := parent_ex == nil || parent_ex.grid_column == 0
		if !starts_row do return -1, false

		spacer_idx = add_culled_node(
			ui,
			parent_idx,
			id,
			grow(),
			0,
			column_count,
			parent_width,
			i32(len(ui.cull_items)),
			0,
		)
		append(&ui.grid_runs, Grid_Run{columns = make([]f32, column_count, ui.temp)})
		node_extra(ui, &ui.nodes[spacer_idx]).grid_run = i32(len(ui.grid_runs))
	}

	parent_node := &ui.nodes[parent_idx]
	parent_ex := node_extra_mut(ui, parent_node)
	spacer := &ui.nodes[spacer_idx]
	spacer_ex := node_extra(ui, spacer)
	run := &ui.grid_runs[spacer_ex.grid_run - 1]

	item_width, _ := apply_size(width, 0, 0)
	column := parent_ex.grid_column
	run.columns[column] = max(run.columns[column], item_width)
	run.pending += 1
	run.pending_height = max(run.pending_height, rect.h)
	spacer_ex.cull_count += 1
	append(&ui.cull_items, Cull_Item{id = id, rect = rect, width = width, rem_idx = rem_idx})

	row_gap := row_gap_of(ui, parent_node)
	parent_ex.grid_column += 1
	row_done := parent_ex.grid_column >= column_count
	if row_done {
		parent_ex.grid_column = 0
		if run.rows > 0 {
			run.rows_height += row_gap
		}
		run.rows_height += run.pending_height
		run.rows += 1
		run.pending = 0
		run.pending_height = 0
	}

	spacer.height_kind = .Fixed
	spacer.height_val = grid_run_height(run, row_gap)
	return spacer_idx, true
}

@(private)
split_grid_run :: proc(ui: ^UI, parent_idx: i32) {
	spacer_idx := ui.nodes[parent_idx].last
	if spacer_idx < 0 do return

	spacer := &ui.nodes[spacer_idx]
	spacer_ex := node_extra(ui, spacer)
	if spacer_ex == nil || spacer_ex.grid_run == 0 {
		return
	}

	run := &ui.grid_runs[spacer_ex.grid_run - 1]
	pending_count := run.pending
	if pending_count == 0 do return

	first_pending_idx := spacer_ex.cull_first + spacer_ex.cull_count - pending_count
	cull_width := spacer_ex.cull_width
	spacer_ex.cull_count -= pending_count
	run.pending = 0
	run.pending_height = 0
	spacer.height_kind = .Fixed
	spacer.height_val = run.rows_height

	first_to_add: i32 = 0
	if spacer_ex.cull_count == 0 {
		item := ui.cull_items[first_pending_idx]
		node_set_width(ui, spacer, item.width)
		spacer.height_kind = .Fixed
		spacer.height_val = item.rect.h
		spacer_ex = node_extra(ui, spacer)
		spacer_ex.span = 1
		spacer_ex.grid_run = 0
		spacer_ex.cull_count = 1
		first_to_add = 1
	}

	for pending_idx in first_to_add ..< pending_count {
		item_idx := first_pending_idx + pending_idx
		item := ui.cull_items[item_idx]
		add_culled_node(ui, parent_idx, item.id, item.width, item.rect.h, 1, cull_width, item_idx, 1, false)
	}
}

@(private)
advance_grid_column :: proc(ui: ^UI, parent_idx: i32, child_idx: i32) {
	parent_node := &ui.nodes[parent_idx]
	column_count := grid_column_count(ui, parent_node)
	child := &ui.nodes[child_idx]
	if column_count == 0 || !in_flow(child) {
		return
	}

	child_span: i32 = 1
	if child_ex := node_extra(ui, child); child_ex != nil && child_ex.span > 0 {
		child_span = child_ex.span
	}
	span := clamp(child_span, 1, column_count)
	parent_ex := node_extra_mut(ui, parent_node)
	if parent_ex.grid_column + span > column_count {
		parent_ex.grid_column = 0
	}
	parent_ex.grid_column = (parent_ex.grid_column + span) % column_count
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
	if len(ui.cull_items) == 0 do return

	for &node, node_idx in ui.nodes {
		if .Culled not_in node.flags do continue

		ex := node_extra(ui, &node)
		rect := node_rect(&node)
		run := ui.cull_items[ex.cull_first:][:ex.cull_count]

		parent_width := node.w
		gap: f32 = 0
		if node.parent >= 0 {
			parent_width = ui.nodes[node.parent].w
			gap = ui.nodes[node.parent].gap
		}

		parent_resized := abs(parent_width - ex.cull_width) > 0.5
		if parent_resized {
			for item in run {
				ui.uncull[item.id] = true
			}
			ui.dirty = true
			ui.recull = true
			continue
		}

		clip := ui.current[node_idx].clip
		overlaps_view := rect.y + rect.h > clip.y && rect.y < clip.y + clip.h
		if !overlaps_view do continue

		item_y := rect.y
		for item in run {
			item_rect := run_item_rect(ex.grid_run > 0, rect, run[0], item, &item_y, gap)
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
	is_grid_run: bool,
	spacer_rect: Rect,
	first: Cull_Item,
	item: Cull_Item,
	item_y: ^f32,
	gap: f32,
) -> Rect {
	// An outer scroll can move the run sideways as well as down.
	dx := spacer_rect.x - first.rect.x
	if is_grid_run {
		item_rect := item.rect
		item_rect.x += dx
		item_rect.y += spacer_rect.y - first.rect.y
		return item_rect
	}

	item_rect := Rect{item.rect.x + dx, item_y^, item.rect.w, item.rect.h}
	item_y^ += item.rect.h + gap
	return item_rect
}

@(private)
is_culled :: proc(ui: ^UI, id: Id) -> bool {
	for hid in ui.hidden_states {
		if hid == id do return true
	}
	for item in ui.cull_items {
		if item.id == id do return true
	}
	return false
}

culled_count :: proc(ui: ^UI) -> int {
	return len(ui.cull_items) + len(ui.hidden_states)
}
