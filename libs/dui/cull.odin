package dui

import "core:slice"

// What a control is inside of, as last built, kept for a frame: every box out of view asks.
@(private)
Ancestors :: struct {
	of:  Id,
	ids: [dynamic]Id,
}

@(private)
holds :: proc(ui: ^UI, id: Id, target: Id, ancestors: ^Ancestors) -> bool {
	if target == 0 || id == 0 do return false
	if target == id do return true

	if ancestors.of != target {
		clear(&ancestors.ids)
		ancestors.of = target
		ancestor_id := target
		for _ in 0 ..< 256 {
			if ancestor_id == 0 do break
			append(&ancestors.ids, ancestor_id)
			at := prev_find(ui, ancestor_id)
			if at < 0 do break
			ancestor_id = ui.previous[at].parent
		}
	}
	for ancestor_id in ancestors.ids {
		if ancestor_id == id do return true
	}
	return false
}

// Whether id holds the focused control or a tab stop beside it.
@(private)
holds_focus :: proc(ui: ^UI, id: Id) -> bool {
	if ui.focus == 0 || id == 0 do return false

	ancestors := &ui.focus_ancestors
	if ancestors.of != ui.focus {
		clear(&ancestors.ids)
		ancestors.of = ui.focus
		targets := [3]Id{ui.focus, ui.focus_sides[0], ui.focus_sides[1]}
		for target in targets {
			ancestor_id := target
			for _ in 0 ..< MAX_CHAIN_DEPTH {
				if ancestor_id == 0 || slice.contains(ancestors.ids[:], ancestor_id) do break

				append(&ancestors.ids, ancestor_id)
				at := prev_find(ui, ancestor_id)
				if at < 0 do break

				ancestor_id = ui.previous[at].parent
			}
		}
	}
	return slice.contains(ancestors.ids[:], id)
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
		is_plain_column = .Grid not_in
			node.flags && node.dir == .Column && .Wrap not_in node.bits && node.justify != .Between,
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
	if ctx.is_grid && grid_reshaped(ui, node) {
		ctx.parent_checked = true
		ctx.parent_ok = false
	}
	append(&ui.cull_stack, ctx)
}

@(private)
GRID_SHAPES_MIN :: 256

// Whether a grid has other columns than when last built. The cells it left out have a size from
// those, which would go into the new ones, so all are built once.
@(private)
grid_reshaped :: proc(ui: ^UI, node: ^Node) -> bool {
	if node.extra_idx < 0 do return false
	columns := ui.node_extras[node.extra_idx].columns
	if len(columns) == 0 do return false

	cell_widths_trim(ui)
	shape := hash_string(string(slice.to_bytes(columns)))
	old, seen := ui.grid_shapes[node.id]
	if seen && old == shape do return false

	if !seen && len(ui.grid_shapes) >= max(ui.grid_shapes_max, GRID_SHAPES_MIN) {
		for id in ui.grid_shapes {
			if _, known := remembered_get(ui, id, prev_find(ui, id)); !known {
				delete_key(&ui.grid_shapes, id)
			}
		}
		ui.grid_shapes_max = len(ui.grid_shapes) * 2
	}
	ui.grid_shapes[node.id] = shape
	// The next build leaves the far ones out again.
	if seen do ui.recull = true
	return true
}

@(private)
CELL_WIDTHS_MIN :: 4096

// Forgets the cells that are gone, once they may be half of all.
@(private)
cell_widths_trim :: proc(ui: ^UI) {
	if len(ui.cell_widths) <= max(ui.cell_widths_max, CELL_WIDTHS_MIN) do return

	for id in ui.cell_widths {
		if _, known := remembered_get(ui, id, prev_find(ui, id)); !known {
			delete_key(&ui.cell_widths, id)
		}
	}
	ui.cell_widths_max = len(ui.cell_widths) * 2
}

// What the app says of a box's size without building it. A culled one is built again when that
// changes, as the size it had is no longer right.
@(private)
cull_version :: #force_inline proc(height: Size) -> u64 {
	if height.kind != .Fixed do return 0
	return u64(transmute(u32)height.value) | 1 << 32
}

@(private)
try_cull :: #force_inline proc(ui: ^UI, id: Id, box: Box) -> bool {
	// Shown elsewhere than where its parent lays it out, which is all a skipped one leaves.
	if box.translate != {} do return false
	return try_cull_fast(ui, id, box.position, box.width, box.span, cull_version(box.height))
}

// What is out of view and not built may have changed size, which only building it tells. So once
// the UI is at rest, and now and then while it goes on by itself, everything is built once.
@(private)
Remeasure :: struct {
	// When it is due; 0 is never.
	at:      f64,
	wait:    f64,
	// In this build, which came out with a scroll area's content at another size.
	running: bool,
	changed: bool,
}

@(private)
REMEASURE_WAIT :: 0.25
// How much longer it waits for each node it takes, as when text keeps coming out of view.
@(private)
REMEASURE_NODE_WAIT :: 0.00002
// A caret that blinks makes it due over and over, so it waits longer each time nothing changed.
@(private)
REMEASURE_WAIT_MAX :: 30
// The time without a frame after which a frame is news again.
@(private)
REMEASURE_NEWS :: 1

@(private)
remeasure_begin :: proc(ui: ^UI, acted: bool) {
	remeasure := &ui.remeasure
	busy := acted || ui.time < ui.scroll_busy_until || ui.pointer.down != {} || ui.drag.active
	if busy || ui.time - ui.previous_time > REMEASURE_NEWS || remeasure.wait == 0 {
		remeasure.wait = REMEASURE_WAIT
	}

	switch {
	case busy || remeasure.at == 0:
		remeasure.at = ui.time + remeasure.wait
	case ui.time >= remeasure.at:
		remeasure.at = 0
		remeasure.running = len(ui.prev_cull_items) > 0
		remeasure.changed = false
	}
}

// Whether the frame asked for next is only to build what is out of view, which any frame may ask.
wakes_to_remeasure :: proc(ui: ^UI) -> bool {
	return ui.remeasure.at > 0 && ui.wake_at == ui.remeasure.at + WAKE_LATE
}

@(private)
remeasure_end :: proc(ui: ^UI) {
	remeasure := &ui.remeasure
	if remeasure.running {
		remeasure.running = false
		// The next build leaves them out again.
		ui.recull = true
		if remeasure.changed {
			remeasure.wait = REMEASURE_WAIT + f64(len(ui.nodes)) * REMEASURE_NODE_WAIT
		} else {
			remeasure.wait = min(remeasure.wait * 2, REMEASURE_WAIT_MAX)
		}
	}
	if remeasure.at > 0 && len(ui.cull_items) > 0 do wake_unawaited(ui, remeasure.at)
}

// Inlined, as most boxes are turned away by its first check.
@(private)
try_cull_fast :: #force_inline proc(
	ui: ^UI,
	id: Id,
	position: Position,
	box_width: Size,
	span: int,
	version: u64 = 0,
) -> bool {
	if ui.cull_disabled || ui.no_cull || ui.remeasure.running do return false
	if position == .Absolute || position == .Sticky do return false
	if try_cull_streak(ui, id, box_width, version) do return true

	return try_cull_slow(ui, id, box_width, span, version)
}

// try_cull_slow's answer for the item after the one it last put in a column's spacer, when
// nothing came between: the same parent, group and width, so only what is the item's own is checked.
@(private)
try_cull_streak :: #force_inline proc(ui: ^UI, id: Id, box_width: Size, version: u64) -> bool #no_bounds_check {
	streak := &ui.cull_streak
	if streak.build != ui.seen_frame || streak.spacer != ui.last_node do return false
	if int(streak.spacer) != len(ui.nodes) - 1 || int(streak.depth) != len(ui.cull_stack) {
		return false
	}

	cursor := ui.rem_cursor
	if int(cursor) >= len(ui.rem_items) do return false
	item := ui.rem_items[cursor]
	if item.id != id || item.group != streak.group || item.version != version do return false

	same_width :=
		box_width.kind == streak.width.kind &&
		box_width.value == streak.width.value &&
		box_width.min == 0 &&
		box_width.max == 0
	if !same_width || len(ui.uncull) > 0 || len(ui.sel_pins) > 0 do return false

	spacer := &ui.nodes[streak.spacer]
	spacer_ex := &ui.node_extras[spacer.extra_idx]
	if int(spacer_ex.cull_first + spacer_ex.cull_count) != len(ui.cull_items) do return false
	when DUI_ASSERTS {
		parent_idx := ui.cull_stack[len(ui.cull_stack) - 1].parent_idx
		invariant(
			spacer.parent == parent_idx && .Culled in spacer.flags,
			"dui: a cull streak's spacer is not the last child of the parent being built",
		)
	}

	rect := item.rect
	rect.x -= streak.shift.x
	rect.y -= streak.shift.y
	near_y := rect.y + rect.h >= streak.near_lo.y && rect.y <= streak.near_hi.y
	near_x := rect.x + rect.w >= streak.near_lo.x && rect.x <= streak.near_hi.x
	if near_y && near_x do return false

	none_gliding := ui.box_motion_count == 0 || (ui.glide_frame == ui.frame && len(ui.glide_ids) == 0)
	if (ui.focus != 0 || ui.active != 0 || !none_gliding) && cull_kept(ui, id) do return false

	ui.rem_cursor = cursor + 1
	ui.last_id = id
	spacer.height_val += streak.gap + rect.h
	spacer_ex.cull_count += 1
	array_push(&ui.cull_items, Cull_Item{id = id, rect = rect, width = box_width, rem_idx = cursor})
	return true
}

// Out of line, so that try_cull_streak saves no registers when nothing is focused, held or gliding.
@(private)
cull_kept :: #force_no_inline proc(ui: ^UI, id: Id) -> bool {
	if holds_focus(ui, id) do return true
	if holds(ui, id, ui.active, &ui.active_ancestors) do return true
	return box_gliding(ui, id)
}

// Lets try_cull_streak take the items after this one, culled into spacer_idx.
@(private)
cull_streak_start :: proc(ui: ^UI, ctx: ^Cull_Ctx, spacer_idx: i32, rem_idx: i32, grp: Remembered_Group) {
	streak := &ui.cull_streak
	streak.build = 0
	spacer := &ui.nodes[spacer_idx]
	plain_width := spacer.width_kind != .Fit && .Has_Bounds not_in spacer.bits
	if rem_idx < 0 || !plain_width do return

	clip := grp.clip
	margin := max(clip.h, 200)
	shift: Vec2
	if grp.scroller == ctx.scroller {
		shift = {ctx.scroll_offset.x - grp.scroll_offset.x, ctx.scroll_offset.y - grp.scroll_offset.y}
	}
	streak^ = {
		build   = ui.seen_frame,
		spacer  = spacer_idx,
		depth   = i32(len(ui.cull_stack)),
		group   = ui.rem_items[rem_idx].group,
		width   = {kind = spacer.width_kind, value = spacer.width_val},
		shift   = shift,
		near_lo = {clip.x - margin, clip.y - margin},
		near_hi = {clip.x + clip.w + margin, clip.y + clip.h + margin},
		gap     = ctx.parent_gap,
	}
}

@(private)
try_cull_slow :: proc(ui: ^UI, id: Id, box_width: Size, span: int, version: u64) -> bool {
	invariant(len(ui.cull_stack) > 0, "dui: culling ran outside a container")
	ctx := &ui.cull_stack[len(ui.cull_stack) - 1]
	// Pulled over one another, what they take together says nothing of where each one is.
	if ctx.in_rows || ctx.parent_gap < 0 do return false
	if ctx.parent_checked && !ctx.parent_ok do return false
	if len(ui.uncull) > 0 && id in ui.uncull do return false

	rect: Rect
	orig_rect: Rect
	grp: Remembered_Group
	rem_idx: i32 = -1
	from_painted := false
	painted: i32 = -1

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
		painted = prev_build(ui, id)
		if painted >= 0 {
			entry := &ui.previous[painted]
			if entry.flags & {.Layer, .Holds_Layer} != {} do return false
			if .Culled not_in entry.flags {
				orig_rect = entry.rect
				// Its real height, so that a run of them adds up to what they take when built.
				orig_rect.h += f32(entry.snapped) / SNAP_UNIT
				grp = {entry.clip, entry.scroll_offset, entry.scroller, entry.parent_width}
				from_painted = true
				found = true
			}
		}
		if !found {
			if len(ui.rem_index) == 0 do return false
			idx, ok := ui.rem_index[id]
			if !ok do return false
			invariant(
				idx >= 0 && int(idx) < len(ui.rem_items) && ui.rem_items[idx].id == id,
				"dui: remembered index does not point at its item",
			)
			item := &ui.rem_items[idx]
			if item.group < 0 do return false
			orig_rect = item.rect
			grp = ui.rem_groups[item.group]
			rem_idx = idx
			ui.rem_cursor = idx + 1
		}
	}

	if rem_idx >= 0 && ui.rem_items[rem_idx].version != version do return false

	if !ctx.parent_checked {
		ctx.parent_checked = true
		parent_id := ui.nodes[ctx.parent_idx].id
		if parent_rem, ok := remembered_get(ui, parent_id, prev_find(ui, parent_id)); ok {
			ctx.parent_width = parent_rem.rect.w
			if cull_flip_kept(ui, parent_id, ctx.parent_width) do return false
			ctx.parent_ok = true
		} else {
			return false
		}
	}

	if cull_resized(ui, ctx.parent_width, grp.parent_width) do return false

	rect = orig_rect
	if grp.scroller == ctx.scroller {
		rect.x -= ctx.scroll_offset.x - grp.scroll_offset.x
		rect.y -= ctx.scroll_offset.y - grp.scroll_offset.y
	}

	clip := grp.clip
	margin := max(clip.h, 200)
	near := Rect{clip.x - margin, clip.y - margin, clip.w + margin * 2, clip.h + margin * 2}
	if rects_touch(rect, near) do return false
	// What sticks out of it may show where it doesn't.
	moved := Vec2{rect.x - orig_rect.x, rect.y - orig_rect.y}
	if from_painted && painted_near(ui, painted, near, moved) do return false

	// The control with focus, the stops beside it and the one held down stay built, as in rows.
	if holds_focus(ui, id) do return false
	if holds(ui, id, ui.active, &ui.active_ancestors) do return false
	// One gliding to a new look goes on to it, as it would where it could be seen.
	if box_gliding(ui, id) do return false
	if len(ui.sel_pins) > 0 {
		for pin in ui.sel_pins {
			if within(ui, pin, id) do return false
		}
	}

	width := box_width
	width.value = size_value(width.value)
	cell: Cell_Width
	is_cell := false
	if ctx.is_grid && (width.kind == .Fit || width.kind == .Grow) {
		cell, is_cell = ui.cell_widths[id]
	}
	if is_cell {
		// Its column's width was not its own.
		width = Size {
			kind  = .Grow,
			value = 1,
			min   = cell.min,
		}
	} else if width.kind == .Fit {
		width = fixed(rect.w)
	}
	// Beside others in a row, it would be squeezed to nothing without what is in it.
	in_row := !ctx.is_grid && ui.nodes[ctx.parent_idx].dir == .Row
	if width.kind == .Grow && in_row do width.min = max(width.min, rect.w)

	// Painted last frame, so only the frame's record had it: culled, it must outlive that.
	if from_painted {
		rem_idx = rem_put(ui, id, orig_rect, grp, painted_focusable(ui, painted), version)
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
				append(
					&ui.cull_items,
					Cull_Item{id = id, rect = rect, width = width, rem_idx = rem_idx},
				)
				ui.last_node = spacer_idx
				cull_streak_start(ui, ctx, spacer_idx, rem_idx, grp)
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
	if ctx.is_plain_column do cull_streak_start(ui, ctx, new_node_idx, rem_idx, grp)
	return true
}

// Whether anything in what was painted at painted took focus. The record is in tree order, with
// each node's parent on the path to it.
@(private)
painted_focusable :: proc(ui: ^UI, painted: i32) -> b32 {
	entries := ui.previous[:]
	if entry_focusable(entries[painted].flags) do return true

	path := make([dynamic]Id, 0, 16, context.temp_allocator)
	append(&path, entries[painted].id)
	for entry in entries[painted + 1:] {
		// What a turn showed from behind was not recorded.
		if entry.id == 0 do continue

		for len(path) > 0 && path[len(path) - 1] != entry.parent do pop(&path)
		if len(path) == 0 do break
		if entry_focusable(entry.flags) do return true

		append(&path, entry.id)
	}
	return false
}

// Whether anything in what was painted at painted is near the view, now that it moved.
@(private)
painted_near :: proc(ui: ^UI, painted: i32, near: Rect, moved: Vec2) -> bool {
	entries := ui.previous[:]
	path := make([dynamic]Id, 0, 16, context.temp_allocator)
	append(&path, entries[painted].id)
	for entry in entries[painted + 1:] {
		if entry.id == 0 do continue

		for len(path) > 0 && path[len(path) - 1] != entry.parent do pop(&path)
		if len(path) == 0 do break

		append(&path, entry.id)
		// Cut off by a scroll area in it, it shows no further than that.
		if entry.clip != entries[painted].clip do continue
		if entry.rect.w <= 0 || entry.rect.h <= 0 do continue

		rect := entry.rect
		rect.x += moved.x
		rect.y += moved.y
		if rects_touch(rect, near) do return true
	}
	return false
}

@(private)
rects_touch :: #force_inline proc(a, b: Rect) -> bool {
	return a.x + a.w >= b.x && a.x <= b.x + b.w && a.y + a.h >= b.y && a.y <= b.y + b.h
}

// As finish_linked_child puts a node in the focus order; what was culled in it may hold one.
@(private)
entry_focusable :: #force_inline proc(flags: Node_Flags) -> bool {
	if .Culled in flags do return true
	return .Focusable in flags && (.Disabled not_in flags || .Focus_Disabled in flags)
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
	new_node_idx :=
		alloc_linked_child(ui, parent_idx) if link_grid else alloc_child(ui, parent_idx)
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
		append(&ui.grid_runs, Grid_Run{columns = make([]Cell_Width, column_count, ui.temp)})
		node_extra(ui, &ui.nodes[spacer_idx]).grid_run = i32(len(ui.grid_runs))
	}

	parent_node := &ui.nodes[parent_idx]
	parent_ex := node_extra_mut(ui, parent_node)
	spacer := &ui.nodes[spacer_idx]
	spacer_ex := node_extra(ui, spacer)
	invariant(
		spacer_ex.grid_run > 0 && int(spacer_ex.grid_run) <= len(ui.grid_runs),
		"dui: grid run index is out of range",
	)
	run := &ui.grid_runs[spacer_ex.grid_run - 1]
	invariant(len(run.columns) == int(column_count), "dui: grid run column count differs from the grid's")

	item_width := culled_cell_width(ui, id, width)
	column := parent_ex.grid_column
	invariant(
		column >= 0 && column < column_count,
		"dui: grid column is past the last column",
	)
	run_column := &run.columns[column]
	run_column.pref = max(run_column.pref, item_width.pref)
	run_column.min = max(run_column.min, item_width.min)
	run.pending += 1
	run.pending_height = max(run.pending_height, rect.h)
	spacer_ex.cull_count += 1
	invariant(run.pending <= spacer_ex.cull_count, "dui: grid run has more pending cells than culled items")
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
culled_cell_width :: proc(ui: ^UI, id: Id, width: Size) -> Cell_Width {
	if width.kind == .Grow {
		if cell, ok := ui.cell_widths[id]; ok do return cell
	}
	pref, smallest := apply_size(width, 0, 0)
	return {pref, smallest}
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
	invariant(
		int(spacer_ex.grid_run) <= len(ui.grid_runs),
		"dui: grid run index is out of range",
	)

	run := &ui.grid_runs[spacer_ex.grid_run - 1]
	pending_count := run.pending
	if pending_count == 0 do return
	invariant(
		pending_count <= spacer_ex.cull_count,
		"dui: grid run has more pending cells than culled items",
	)

	first_pending_idx := spacer_ex.cull_first + spacer_ex.cull_count - pending_count
	invariant(
		int(first_pending_idx + pending_count) <= len(ui.cull_items),
		"dui: grid run pending cells end past the culled items",
	)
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
		add_culled_node(
			ui,
			parent_idx,
			item.id,
			item.width,
			item.rect.h,
			1,
			cull_width,
			item_idx,
			1,
			false,
		)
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

// The width snap_to_pixels gives a box at x.
@(private)
snapped_width :: proc(ui: ^UI, x, width: f32) -> f32 {
	if width <= 0 do return width

	density: f32 = 1
	if ui.density > 0 do density = ui.density
	if density == 1 do return round_f32(x + width) - round_f32(x)

	inv_density := 1 / density
	left := round_f32(x * density) * inv_density
	right := round_f32((x + width) * density) * inv_density
	return right - left
}

// A parent that fits what is in it may come out a pixel wider with an item built than with it
// skipped, as both round. Past the first build that is no resize, or the two would take turns forever.
@(private)
cull_resized :: proc(ui: ^UI, width, before: f32) -> bool {
	slack: f32 = 0.5
	if ui.reruns > 0 do slack = 1.01
	return abs(width - before) > slack
}

// The scrollers around culled items sized at an old width: their content height is a guess
// until the next build sizes those items. Runs before snapping, so it judges each width as
// snapping will make it, by the rule check_culled goes by after: a scroller passed over here waits
// for the build that check_culled then asks for.
@(private)
cull_stale_scrollers :: proc(ui: ^UI) -> map[i32]bool {
	scrollers := make(map[i32]bool, context.temp_allocator)
	if len(ui.cull_items) == 0 do return scrollers

	for &node in ui.nodes {
		if .Culled not_in node.flags do continue

		width_node := &node
		if node.parent >= 0 do width_node = &ui.nodes[node.parent]
		parent_width := snapped_width(ui, width_node.x, width_node.w)
		if !cull_resized(ui, parent_width, node_extra(ui, &node).cull_width) do continue

		for ancestor_idx := node.parent; ancestor_idx >= 0; ancestor_idx = ui.nodes[ancestor_idx].parent {
			if .Scroll_Y in ui.nodes[ancestor_idx].flags do scrollers[ancestor_idx] = true
		}
	}
	return scrollers
}

@(private)
CULL_REACH :: 48

@(private)
CULL_FLIPS_MAX :: 256

// The parent came out at another width than the one it had with its children built, width. When
// it was resized, that happens once in a frame. When it fits its children, and one left out takes
// another room than one built, it happens again two builds later, and would forever.
@(private)
cull_flip :: proc(ui: ^UI, parent: Id, width: f32) {
	flip, seen := ui.cull_flips[parent]
	if seen && flip.frame == ui.frame do return

	if len(ui.cull_flips) >= CULL_FLIPS_MAX do clear(&ui.cull_flips)
	if seen && flip.time == ui.time {
		flip = {min(flip.lo, width), max(flip.hi, width), ui.time, ui.frame, true}
	} else {
		flip = {width, width, ui.time, ui.frame, false}
	}
	ui.cull_flips[parent] = flip
}

@(private)
cull_flip_kept :: proc(ui: ^UI, parent: Id, width: f32) -> bool {
	if len(ui.cull_flips) == 0 do return false

	flip := ui.cull_flips[parent] or_return
	return flip.kept && width >= flip.lo - 1.01 && width <= flip.hi + 1.01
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
		invariant(ex.cull_count > 0, "dui: culled node has no culled items")
		invariant(
			ex.cull_first >= 0 && int(ex.cull_first) + int(ex.cull_count) <= len(ui.cull_items),
			"dui: culled node's item run is out of range",
		)
		run := ui.cull_items[ex.cull_first:][:ex.cull_count]

		parent_width := node.w
		gap: f32 = 0
		align := Align.Start
		if node.parent >= 0 {
			parent_width = ui.nodes[node.parent].w
			gap = ui.nodes[node.parent].gap
			align = ui.nodes[node.parent].align
		}

		parent_resized := cull_resized(ui, parent_width, ex.cull_width)
		if parent_resized {
			for item in run {
				ui.uncull[item.id] = true
			}
			if node.parent >= 0 do cull_flip(ui, ui.nodes[node.parent].id, ex.cull_width)
			ui.dirty = true
			ui.recull = true
			continue
		}

		// A shadow or a turn can bring a box just past the edge into view.
		clip := ui.current[node_idx].clip
		clip = {clip.x - CULL_REACH, clip.y - CULL_REACH, clip.w + CULL_REACH * 2, clip.h + CULL_REACH * 2}
		overlaps_view := rect.y + rect.h > clip.y && rect.y < clip.y + clip.h
		if !overlaps_view do continue

		uncull_before := len(ui.uncull)
		item_y := rect.y
		for item in run {
			item_rect := run_item_rect(
				ex.grid_run > 0,
				rect,
				run[0],
				item,
				&item_y,
				gap,
				align,
				ui.rtl,
			)
			// One that was empty as last seen counts too: it may hold something by now.
			in_view_x := item_rect.x + item_rect.w > clip.x && item_rect.x < clip.x + clip.w
			in_view_y := item_rect.y + item_rect.h > clip.y && item_rect.y < clip.y + clip.h
			if in_view_x && in_view_y {
				ui.uncull[item.id] = true
				ui.dirty = true
			}
		}
		if len(ui.uncull) == uncull_before do continue

		for ancestor_idx := node.parent; ancestor_idx >= 0; ancestor_idx = ui.nodes[ancestor_idx].parent {
			ancestor := &ui.nodes[ancestor_idx]
			if .Scroll_Y not_in ancestor.flags do continue
			if state := scroll_state(ui, ancestor.id); state != nil {
				state.laid.remeasuring = true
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
	align: Align,
	rtl: bool,
) -> Rect {
	if is_grid_run {
		item_rect := item.rect
		// An outer scroll can move the run sideways as well as down.
		item_rect.x += spacer_rect.x - first.rect.x
		item_rect.y += spacer_rect.y - first.rect.y
		return item_rect
	}

	// Where the column puts it now: each was last seen at its own time, maybe with the column elsewhere.
	spare := spacer_rect.w - item.rect.w
	align := align
	if rtl && align == .Start {
		align = .End
	} else if rtl && align == .End {
		align = .Start
	}
	item_rect := Rect{spacer_rect.x, item_y^, item.rect.w, item.rect.h}
	#partial switch align {
	case .Center:
		item_rect.x += spare / 2
	case .End:
		item_rect.x += spare
	}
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
