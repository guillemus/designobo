package dui

import "base:runtime"
import "core:fmt"
import "core:strings"

TABLE_HEADER_TAG :: 0x7ab1
TABLE_BODY_TAG :: 0x7ab2
TABLE_CONTENT_TAG :: 0x7ab3
TABLE_MEMORY_TAG :: 0x7ab4
TABLE_CLIP_TAG :: 0x7ab5
TABLE_HANDLE_TAG :: 0x7ab6
TABLE_MENU_TAG :: 0x7ab7
TABLE_LEAD_TAG :: 0x7ab8
TABLE_ARROW_TAG :: 0x7ab9
TABLE_DRAG_THRESHOLD :: 4

Table_Style :: struct {
	surface:          Surface,
	header_height:    f32,
	row_height:       f32,
	padding:          Pad,
	header_text:      Text_Style,
	header_fill:      Color,
	line:             Color,
	selected:         Color,
	block:            Color,
	cursor:           Color,
	hover:            Color,
	row_header_width: f32,
	check_width:      f32,
	column_width:     f32,
	min_width:        f32,
	indent:           f32,
	arrow:            Color,
	arrow_size:       f32,
	sort_size:        f32,
}

Column :: struct {
	label:     string,
	width:     f32,
	min_width: f32,
	sortable:  bool,
	fixed:     bool,
	pinned:    bool,
}

Table_Mode :: enum u8 {
	Rows,
	Cells,
}

Table_Sort :: struct {
	column:     int,
	descending: bool,
}

Table_Cell_Ref :: struct {
	row:    u64,
	column: int,
}

Table_Edit :: struct {
	row:    u64,
	column: int,
	text:   string,
}

// App-owned table state. Rows are named by the keys the app passes, so selection survives sorting and
// filtering. sort is the app's to apply; edit holds a committed cell edit for one frame, and
// layout_changed is true for one frame when a column resize, fit or move ends.
Table_State :: struct {
	order:          [dynamic]int,
	widths:         [dynamic]f32,
	sort:           [dynamic]Table_Sort,
	selected:       [dynamic]u64,
	expanded:       [dynamic]u64,
	cursor:         Table_Cell_Ref,
	anchor:         Table_Cell_Ref,
	editing:        bool,
	edit:           Table_Edit,
	layout_changed: bool,
}

Table :: struct {
	label:       string,
	width:       Size,
	height:      Size,
	keys:        []u64,
	mode:        Table_Mode,
	multi:       bool,
	tree:        bool,
	row_headers: bool,
	row_numbers: bool,
	checks:      bool,
	editable:    bool,
	no_header:   bool,
	key:         u64,
	style:       ^Table_Style,
}

Table_Row :: struct {
	label:    string,
	level:    i32,
	branch:   bool,
	disabled: bool,
}

Table_Cell :: struct {
	label:    string,
	row_span: int,
	col_span: int,
}

@(private)
Table_Memory :: struct {
	resize:       int,
	resize_x:     f32,
	resize_w:     f32,
	move:         int,
	move_x:       f32,
	moving:       bool,
	fit:          int,
	fit_w:        f32,
	selecting:    bool,
	press_scroll: Vec2,
	focus_to:     Table_Cell_Ref,
	reveal:       bool,
	edit:         strings.Builder,
	edit_fresh:   bool,
	edit_field:   Id,
}

@(private)
Table_Built_Row :: struct {
	index:    int,
	key:      u64,
	id:       Id,
	level:    i32,
	branch:   bool,
	expanded: bool,
}

@(private)
Table_Built_Cell :: struct {
	row:    int,
	column: int,
	id:     Id,
}

Table_Ctx :: struct {
	id:         Id,
	state:      ^Table_State,
	memory:     ^Table_Memory,
	options:    Table,
	style:      ^Table_Style,
	columns:    []Column,
	xs:         []f32,
	pos:        []int,
	headers:    []Id,
	visible:    [dynamic]int,
	lead:       f32,
	pinned:     f32,
	total:      f32,
	scroll_x:   f32,
	view_w:     f32,
	view_h:     f32,
	first:      int,
	last:       int,
	next_row:   int,
	cursor_row: int,
	anchor_row: int,
	extra_done: bool,
	row:        int,
	row_key:    u64,
	row_id:     Id,
	row_clip:   bool,
	row_info:   Table_Row,
	expanded:   bool,
	next_col:   int,
	rows:       [dynamic]Table_Built_Row,
	cells:      [dynamic]Table_Built_Cell,
	focused:    Table_Built_Cell,
	click:      int,
	mods:       Mods,
	header_n:   i32,
	lead_n:     i32,
}

@(private)
table_memory_destroy :: proc(ui: ^UI, data: rawptr) {
	memory := (^Table_Memory)(data)
	strings.builder_destroy(&memory.edit)
}

@(private)
key_index :: proc(keys: []u64, key: u64) -> int {
	if key == 0 do return -1

	for each, idx in keys {
		if each == key do return idx
	}

	return -1
}

@(private)
has_key :: proc(list: []u64, key: u64) -> bool {
	for each in list {
		if each == key do return true
	}

	return false
}

@(private)
toggle_key :: proc(list: ^[dynamic]u64, key: u64, on: bool) {
	for each, idx in list {
		if each != key do continue

		if !on do ordered_remove(list, idx)
		return
	}

	if on do append(list, key)
}

table_sort_of :: proc(state: ^Table_State, column: int) -> (dir: Sort_Dir, priority: int) {
	for sort, sort_idx in state.sort {
		if sort.column == column {
			dir = .Ascending
			if sort.descending do dir = .Descending

			return dir, sort_idx + 1
		}
	}

	return .None, 0
}

table_selected :: proc(state: ^Table_State, key: u64) -> bool {
	return has_key(state.selected[:], key)
}

table_expanded :: proc(state: ^Table_State, key: u64) -> bool {
	return has_key(state.expanded[:], key)
}

table_state_destroy :: proc(state: ^Table_State) {
	delete(state.order)
	delete(state.widths)
	delete(state.sort)
	delete(state.selected)
	delete(state.expanded)
	state^ = {}
}

@(private)
table_sync_columns :: proc(ui: ^UI, state: ^Table_State, memory: ^Table_Memory, columns: []Column) {
	if len(state.widths) == len(columns) && table_order_valid(ui, state.order[:], len(columns)) {
		return
	}

	// The columns changed under a resize, move or fit, or under the cursor: those indices no longer fit.
	memory.resize = -1
	memory.move = -1
	memory.moving = false
	memory.fit = -1
	last_column := max(len(columns) - 1, 0)
	state.cursor.column = clamp(state.cursor.column, 0, last_column)
	state.anchor.column = clamp(state.anchor.column, 0, last_column)

	clear(&state.order)
	clear(&state.widths)
	for column, column_idx in columns {
		append(&state.order, column_idx)
		width := column.width
		if width <= 0 {
			width = ui.styles.table.column_width
		}

		append(&state.widths, width)
	}
}

// The app may restore a saved order, so it's checked before use.
@(private)
table_order_valid :: proc(ui: ^UI, order: []int, column_count: int) -> bool {
	if len(order) != column_count do return false

	seen := make([]bool, column_count, ui.temp)
	for column in order {
		if column < 0 || column >= column_count || seen[column] do return false

		seen[column] = true
	}

	return true
}

@(private)
column_min :: proc(table_ctx: ^Table_Ctx, column: int) -> f32 {
	min_width := table_ctx.columns[column].min_width
	if min_width > 0 do return min_width

	return table_ctx.style.min_width
}

@(private)
table_layout_columns :: proc(table_ctx: ^Table_Ctx) {
	state := table_ctx.state
	table_ctx.lead = 0
	if table_ctx.options.row_numbers {
		table_ctx.lead += table_ctx.style.row_header_width
	}
	if table_ctx.options.checks {
		table_ctx.lead += table_ctx.style.check_width
	}

	column_x := table_ctx.lead
	table_ctx.pinned = table_ctx.lead
	for column, display in state.order {
		table_ctx.pos[column] = display
		table_ctx.xs[column] = column_x
		column_x += state.widths[column]

		spec := table_ctx.columns[column]
		if spec.pinned || spec.fixed do table_ctx.pinned = column_x
	}

	table_ctx.total = column_x
}

@(private)
table_pick_columns :: proc(table_ctx: ^Table_Ctx) {
	clear(&table_ctx.visible)
	visible_left := table_ctx.scroll_x + table_ctx.pinned
	visible_right := table_ctx.scroll_x + table_ctx.view_w

	cursor := -1
	if table_ctx.options.mode == .Cells && table_ctx.state.cursor.row != 0 {
		cursor = table_ctx.state.cursor.column
	}

	for column in table_ctx.state.order {
		column_x := table_ctx.xs[column]
		column_width := table_ctx.state.widths[column]
		spec := table_ctx.columns[column]
		pinned := spec.pinned || spec.fixed
		in_view := column_x + column_width > visible_left && column_x < visible_right
		if pinned || in_view || column == cursor || column == table_ctx.memory.fit {
			append(&table_ctx.visible, column)
		}
	}
}

@(private)
table_in_block :: proc(table_ctx: ^Table_Ctx, row, column: int) -> bool {
	if table_ctx.options.mode != .Cells || table_ctx.cursor_row < 0 {
		return false
	}

	anchor_row := table_ctx.anchor_row
	anchor_column := table_ctx.state.anchor.column
	if anchor_row < 0 {
		anchor_row = table_ctx.cursor_row
		anchor_column = table_ctx.state.cursor.column
	}
	if anchor_column < 0 || anchor_column >= len(table_ctx.pos) {
		return false
	}
	invariant(
		table_ctx.state.cursor.column >= 0 && table_ctx.state.cursor.column < len(table_ctx.pos),
		"dui: table cursor column is outside the columns",
	)

	low_row := min(anchor_row, table_ctx.cursor_row)
	high_row := max(anchor_row, table_ctx.cursor_row)
	anchor_pos := table_ctx.pos[anchor_column]
	cursor_pos := table_ctx.pos[table_ctx.state.cursor.column]
	column_pos := table_ctx.pos[column]
	low_pos := min(anchor_pos, cursor_pos)
	high_pos := max(anchor_pos, cursor_pos)

	return row >= low_row && row <= high_row && column_pos >= low_pos && column_pos <= high_pos
}

@(private)
table_row_in_block :: proc(table_ctx: ^Table_Ctx, row: int) -> bool {
	if len(table_ctx.columns) == 0 do return false

	first_column := table_ctx.state.order[0]
	last_column := table_ctx.state.order[len(table_ctx.state.order) - 1]
	return(
		table_in_block(table_ctx, row, first_column) &&
		table_in_block(table_ctx, row, last_column) \
	)
}

@(private)
table_set_cursor :: proc(table_ctx: ^Table_Ctx, row, column: int, extend: bool) {
	keys := table_ctx.options.keys
	if row < 0 || row >= len(keys) do return

	state := table_ctx.state
	state.cursor = {keys[row], column}
	table_ctx.cursor_row = row
	if !extend {
		state.anchor = state.cursor
		table_ctx.anchor_row = row
	}
}

@(require_results, deferred_in = table_end)
table :: proc(
	ui: ^UI,
	state: ^Table_State,
	columns: []Column,
	options: Table = {},
	loc := #caller_location,
) -> bool {
	style := options.style
	if style == nil {
		style = &ui.styles.table
	}

	id := make_id(ui, loc, options.key)
	memory, fresh := get_state(
		ui,
		sub_id(id, TABLE_MEMORY_TAG),
		Table_Memory,
		table_memory_destroy,
	)
	if fresh {
		memory.resize = -1
		memory.move = -1
		memory.fit = -1
	}

	table_sync_columns(ui, state, memory, columns)
	state.edit = {}
	state.layout_changed = false

	keys := options.keys
	header_n: i32 = 1
	if options.no_header do header_n = 0

	table_ctx := Table_Ctx {
		id = id,
		state = state,
		memory = memory,
		options = options,
		style = style,
		columns = columns,
		xs = make([]f32, len(columns), ui.temp),
		pos = make([]int, len(columns), ui.temp),
		headers = make([]Id, len(columns), ui.temp),
		visible = make([dynamic]int, 0, len(columns), ui.temp),
		rows = make([dynamic]Table_Built_Row, 0, 32, ui.temp),
		cells = make([dynamic]Table_Built_Cell, 0, 64, ui.temp),
		focused = {row = -1},
		click = -1,
		cursor_row = key_index(keys, state.cursor.row),
		anchor_row = key_index(keys, state.anchor.row),
		header_n = header_n,
		lead_n = i32(options.row_numbers) + i32(options.checks),
	}
	table_layout_columns(&table_ctx)

	body_id := sub_id(id, TABLE_BODY_TAG)
	table_ctx.view_w = table_ctx.total
	previous, ok := prev_get(ui, id)
	if ok && previous.rect.w > 0 {
		table_ctx.view_w = previous.rect.w
	}

	table_ctx.view_h = ui.size.y
	// Rows are as wide as the view and built for its height, as last laid out.
	if body, body_ok := prev_get(ui, body_id); body_ok {
		append(&ui.rect_reads, Rect_Read{body_id, body.rect})
	}
	if scroll := scroll_state(ui, body_id); scroll != nil {
		if scroll.view.x > 0 do table_ctx.view_w = scroll.view.x
		if scroll.view.y > 0 do table_ctx.view_h = scroll.view.y

		if memory.reveal {
			memory.reveal = false
			for key, row_idx in keys {
				if !has_key(state.selected[:], key) do continue

				top := f32(row_idx) * style.row_height
				if top < scroll.offset.y ||
				   top + style.row_height > scroll.offset.y + table_ctx.view_h {
					scroll.offset.y = max(0, top - (table_ctx.view_h - style.row_height) / 2)
					scroll.pending = {}
				}
				break
			}
		}
	}

	role := Role.Table
	if options.mode == .Cells do role = .Grid
	if options.tree do role = .Tree_Grid

	table_box := surface_layer_box(style.surface, options.width, role, options.label)
	table_box.height = options.height
	table_box.clip = true
	table_box.focusable = options.mode == .Rows
	if table_box.width == {} do table_box.width = grow()

	table_idx := enter_node(ui, id, table_box)
	place := &node_a11y_mut(ui, &ui.nodes[table_idx]).place
	place.rows = i32(len(keys)) + table_ctx.header_n
	place.cols = i32(len(columns)) + table_ctx.lead_n

	scroll_x: f32
	if scroll := scroll_state(ui, body_id); scroll != nil {
		scroll_x = scroll.offset.x
	}
	table_ctx.scroll_x = scroll_x
	table_pick_columns(&table_ctx)

	append(&ui.tables, table_ctx)
	stored_ctx := &ui.tables[len(ui.tables) - 1]
	if !options.no_header do table_header(ui, stored_ctx)

	body_idx := scroll_begin(ui, body_id, {width = grow(), height = grow()}, true)
	body_scroll :=
		ui.node_extras[ui.nodes[body_idx].extra_idx].scroll if ui.nodes[body_idx].extra_idx >= 0 else {}
	// The header is built already, at the offset from before the body took its scroll.
	if body_scroll.x != stored_ctx.scroll_x do ui.dirty = true
	stored_ctx.scroll_x = body_scroll.x
	offset := body_scroll.y
	stored_ctx.first = int(offset / style.row_height) - 2
	stored_ctx.last = int((offset + stored_ctx.view_h) / style.row_height) + 2

	content_height := f32(len(keys)) * style.row_height
	enter_node(
		ui,
		sub_id(id, TABLE_CONTENT_TAG),
		{width = grow(min = stored_ctx.total), height = fixed(content_height)},
	)

	if options.mode == .Cells do roving_begin(ui, id)

	stored_ctx.next_row = max(stored_ctx.first, 0)
	return true
}

// Iterates the rows to build: those in view, then the cursor row.
table_rows :: proc(ui: ^UI) -> (int, bool) {
	table_ctx := &ui.tables[len(ui.tables) - 1]
	count := len(table_ctx.options.keys)
	if table_ctx.next_row <= min(table_ctx.last, count - 1) {
		row := table_ctx.next_row
		table_ctx.next_row += 1
		return row, true
	}

	if !table_ctx.extra_done {
		table_ctx.extra_done = true
		cursor := table_ctx.cursor_row
		if cursor >= 0 && cursor < count && (cursor < table_ctx.first || cursor > table_ctx.last) {
			return cursor, true
		}
	}

	return -1, false
}

// Iterates the columns of the current row to build, in display order.
table_columns :: proc(ui: ^UI) -> (int, bool) {
	table_ctx := &ui.tables[len(ui.tables) - 1]
	if table_ctx.next_col < len(table_ctx.visible) {
		column := table_ctx.visible[table_ctx.next_col]
		table_ctx.next_col += 1
		return column, true
	}

	return -1, false
}

@(private)
table_header :: proc(ui: ^UI, table_ctx: ^Table_Ctx) {
	style := table_ctx.style
	state := table_ctx.state
	memory := table_ctx.memory
	header_id := sub_id(table_ctx.id, TABLE_HEADER_TAG)

	enter_node(
		ui,
		header_id,
		{
			width = grow(),
			height = fixed(style.header_height),
			clip = true,
			fill = style.header_fill,
			border = style.line,
			border_sides = {bottom = 1},
			role = .Row,
		},
	)

	lead_x: f32
	if table_ctx.options.checks {
		check_id := sub_id(header_id, TABLE_LEAD_TAG + 1)
		enter_node(
			ui,
			check_id,
			{
				position = .Absolute,
				offset = {lead_x, 0},
				width = fixed(style.check_width),
				height = fixed(style.header_height),
				align = .Center,
				justify = .Center,
				role = .Column_Header,
				label = "Selection",
			},
		)

		keys := table_ctx.options.keys
		selected_count := 0
		for key in keys {
			if has_key(state.selected[:], key) do selected_count += 1
		}

		all_selected := selected_count > 0 && selected_count == len(keys)
		before := all_selected
		result := checkbox(
			ui,
			"",
			&all_selected,
			{mixed = selected_count > 0 && !all_selected, key = u64(check_id)},
		)
		table_patch_control(ui, result.id, "Select all")
		if all_selected != before {
			clear(&state.selected)
			if all_selected {
				for key in keys {
					append(&state.selected, key)
				}
			}
			ui.dirty = true
		}

		leave(ui)
		lead_x += style.check_width
	}

	if table_ctx.options.row_numbers {
		corner_id := sub_id(header_id, TABLE_LEAD_TAG + 2)
		corner := interact(ui, corner_id)
		if corner.clicked && len(table_ctx.options.keys) > 0 && len(table_ctx.columns) > 0 {
			last_row := len(table_ctx.options.keys) - 1
			last_column := state.order[len(state.order) - 1]
			table_set_cursor(table_ctx, 0, state.order[0], false)
			table_set_cursor(table_ctx, last_row, last_column, true)
			ui.dirty = true
		}

		add_node(
			ui,
			corner_id,
			.Box,
			{
				position = .Absolute,
				offset = {lead_x, 0},
				width = fixed(style.row_header_width),
				height = fixed(style.header_height),
				clickable = true,
				role = .Column_Header,
				role_name = "corner",
				label = "Select all",
				hover = {fill = style.hover},
			},
		)
	}

	clip_open := false
	for column in table_ctx.visible {
		spec := table_ctx.columns[column]
		pinned := spec.pinned || spec.fixed
		if !pinned && !clip_open {
			enter_node(
				ui,
				sub_id(header_id, TABLE_CLIP_TAG),
				{
					position = .Absolute,
					offset = {table_ctx.pinned, 0},
					width = fixed(max(table_ctx.view_w - table_ctx.pinned, 0)),
					height = fixed(style.header_height),
					clip = true,
				},
			)
			clip_open = true
		}

		cell_x := table_ctx.xs[column]
		if !pinned do cell_x -= table_ctx.pinned + table_ctx.scroll_x

		table_header_cell(ui, table_ctx, column, cell_x)
	}

	if clip_open do leave(ui)
	leave(ui)

	invariant(memory.resize < len(state.widths), "dui: resized table column is outside the columns")
	invariant(memory.move < len(state.order), "dui: moved table column is outside the columns")
	if memory.resize >= 0 {
		if ui.pointer.down[.Left] {
			width := max(
				column_min(table_ctx, memory.resize),
				memory.resize_w + pointer_pos(ui).x - memory.resize_x,
			)
			if width != state.widths[memory.resize] {
				state.widths[memory.resize] = width
				ui.dirty = true
			}
			ui.cursor = .Resize_EW
		} else {
			state.layout_changed = state.widths[memory.resize] != memory.resize_w
			memory.resize = -1
		}
	}

	if memory.move >= 0 {
		if ui.pointer.down[.Left] {
			if abs(pointer_pos(ui).x - memory.move_x) >= TABLE_DRAG_THRESHOLD {
				// The header cells are built already: build again so the moved one follows.
				if !memory.moving do ui.dirty = true
				memory.moving = true
				ui.cursor = .Grabbing
			}
		} else {
			if memory.moving {
				table_drop_column(ui, table_ctx, memory.move, pointer_pos(ui).x)
			}

			memory.move = -1
			memory.moving = false
			ui.dirty = true
		}
	}
}

@(private)
table_patch_control :: proc(ui: ^UI, id: Id, label: string) {
	node_idx := find_node_back(ui, id)
	if node_idx >= 0 {
		node_a11y_mut(ui, &ui.nodes[node_idx]).label = tclone(ui, label)
	}

	for &entry in ui.focus_order {
		if entry.id == id do entry.tab = false
	}
}

@(private)
table_header_cell :: proc(ui: ^UI, table_ctx: ^Table_Ctx, column: int, cell_x: f32) {
	style := table_ctx.style
	state := table_ctx.state
	memory := table_ctx.memory
	spec := table_ctx.columns[column]
	header_id := sub_id(table_ctx.id, TABLE_HEADER_TAG)
	cell_id := sub_id(header_id, u64(column) + 1)
	table_ctx.headers[column] = cell_id
	handle_id := sub_id(cell_id, TABLE_HANDLE_TAG)
	movable := !spec.fixed

	result := interact(ui, cell_id)
	handle := interact(ui, handle_id)

	if handle.hovered && ui.pointer.pressed[.Left] && !spec.fixed {
		memory.resize = column
		memory.resize_x = pointer_pos(ui).x
		memory.resize_w = state.widths[column]
	}
	if handle.double_clicked && !spec.fixed {
		memory.fit = column
		memory.fit_w = 0
		memory.resize = -1
		ui.dirty = true
	}
	if result.pressed && ui.pointer.pressed[.Left] && !handle.hovered {
		if movable {
			memory.move = column
			memory.move_x = pointer_pos(ui).x
			memory.moving = false
		}
		if table_ctx.options.mode == .Rows {
			set_focus(ui, table_ctx.id, false)
		} else if ui.focus_before != 0 && is_inside(ui, ui.focus_before, table_ctx.id) {
			set_focus(ui, ui.focus_before, false)
		}
	}
	// A key or assistive technology sorts even while the pointer moves a column.
	not_pointer := result.by_key || ui.a11y_clicked == cell_id
	if result.clicked && spec.sortable && (!memory.moving || not_pointer) {
		table_sort_click(ui, table_ctx, column, primary_mod(ui) in ui.mods && !result.by_key)
	}

	dir, priority := table_sort_of(state, column)
	moving := memory.moving && memory.move == column
	cell_box := Box {
		position = .Absolute,
		offset = {cell_x, 0},
		width = fixed(state.widths[column]),
		height = fixed(style.header_height),
		dir = .Row,
		align = .Center,
		gap = 4,
		padding = style.padding,
		clickable = spec.sortable || movable,
		focusable = spec.sortable,
		role = .Column_Header,
		label = spec.label,
		text = style.header_text,
		fill = style.header_fill,
		border = style.line,
		border_sides = {right = 1},
		hover = {fill = style.hover},
		focus = {border = {1, 1, 1, 0}},
	}
	if moving {
		cell_box.translate = {pointer_pos(ui).x - memory.move_x, 0}
		cell_box.opacity = 0.8
	}

	cell_idx := enter_node(ui, cell_id, cell_box)
	cell_a11y := node_a11y_mut(ui, &ui.nodes[cell_idx])
	cell_a11y.place.row = 1
	cell_a11y.place.col = i32(table_ctx.pos[column]) + 1 + table_ctx.lead_n
	cell_a11y.place.sort = dir
	cell_a11y.place.sortable = spec.sortable
	if len(state.sort) > 1 && priority > 0 {
		cell_a11y.value = fmt.aprint(priority, allocator = ui.temp)
	}

	label_idx := add_node(ui, sub_id(cell_id, 1), .Text, {width = grow()})
	set_text(ui, label_idx, spec.label)
	ui.nodes[label_idx].bits -= {.Wrap}
	ui.nodes[label_idx].flags += {.Hidden_A11y}
	if memory.fit == column {
		measured := layout_text(ui, spec.label, node_style(ui, &ui.nodes[label_idx]), 0, ui.temp)

		extra: f32 = 0
		if spec.sortable do extra = style.sort_size + 4 + 10

		memory.fit_w = max(memory.fit_w, measured.width + extra)
	}

	if dir != .None {
		chevron: Icon = .Chevron_Down
		if dir == .Ascending do chevron = .Chevron_Up

		icon_child(ui, cell_id, 2, chevron, style.sort_size, style.arrow)
		if len(state.sort) > 1 {
			number_idx := add_node(
				ui,
				sub_id(cell_id, 3),
				.Text,
				{text = {size = style.sort_size - 2}},
			)
			set_text(ui, number_idx, fmt.tprint(priority))
			ui.nodes[number_idx].flags += {.Hidden_A11y}
		}
	}

	if !spec.fixed {
		add_node(
			ui,
			handle_id,
			.Box,
			{
				position = .Absolute,
				offset = {state.widths[column] - 6, 0},
				width = fixed(8),
				height = fixed(style.header_height),
				clickable = true,
				cursor = .Resize_EW,
			},
			{.Hidden_A11y},
		)
	}
	leave(ui)

	ui.last_id = cell_id
	ui.last_node = cell_idx
	menu_id := sub_id(cell_id, TABLE_MENU_TAG)
	if context_menu(ui, {id = menu_id}) {
		menu := menu_state(ui, menu_id)
		if menu != nil && menu.node >= 0 && int(menu.node) < len(ui.nodes) {
			node_a11y_mut(ui, &ui.nodes[menu.node]).label = tclone(ui, spec.label)
		}

		if spec.sortable {
			if menu_item(ui, "Sort Ascending", {key = u64(column) * 4 + 1}) {
				table_sort_set(ui, table_ctx, column, false)
			}
			if menu_item(ui, "Sort Descending", {key = u64(column) * 4 + 2}) {
				table_sort_set(ui, table_ctx, column, true)
			}
		}

		if !spec.fixed && menu_item(ui, "Size to Fit", {key = u64(column) * 4 + 3}) {
			memory.fit = column
			memory.fit_w = 0
			ui.dirty = true
		}
	}
}

@(private)
table_sort_set :: proc(ui: ^UI, table_ctx: ^Table_Ctx, column: int, descending: bool) {
	clear(&table_ctx.state.sort)
	append(&table_ctx.state.sort, Table_Sort{column, descending})
	table_ctx.memory.reveal = true
	ui.dirty = true
}

@(private)
table_sort_click :: proc(ui: ^UI, table_ctx: ^Table_Ctx, column: int, add: bool) {
	state := table_ctx.state
	if add {
		for &sort, sort_idx in state.sort {
			if sort.column != column do continue

			if sort.descending {
				ordered_remove(&state.sort, sort_idx)
			} else {
				sort.descending = true
			}
			table_ctx.memory.reveal = true
			ui.dirty = true
			return
		}

		append(&state.sort, Table_Sort{column, false})
	} else if len(state.sort) == 1 && state.sort[0].column == column {
		state.sort[0].descending = !state.sort[0].descending
	} else {
		clear(&state.sort)
		append(&state.sort, Table_Sort{column, false})
	}

	table_ctx.memory.reveal = true
	ui.dirty = true
}

@(private)
table_drop_column :: proc(ui: ^UI, table_ctx: ^Table_Ctx, column: int, pointer_x: f32) {
	state := table_ctx.state
	from_pos := table_ctx.pos[column]
	pinned_count := 0
	fixed_count := 0
	for each in state.order {
		spec := table_ctx.columns[each]
		if spec.pinned || spec.fixed do pinned_count += 1
		if spec.fixed do fixed_count += 1
	}

	to_pos := len(state.order)
	for each, display in state.order {
		previous := prev_get(ui, table_ctx.headers[each]) or_continue
		if pointer_x < previous.rect.x + previous.rect.w / 2 {
			to_pos = display
			break
		}
	}

	if to_pos > from_pos do to_pos -= 1

	if table_ctx.columns[column].pinned {
		to_pos = clamp(to_pos, fixed_count, pinned_count - 1)
	} else {
		to_pos = max(to_pos, pinned_count)
	}

	to_pos = clamp(to_pos, 0, len(state.order) - 1)
	if to_pos == from_pos do return

	ordered_remove(&state.order, from_pos)
	inject_at(&state.order, to_pos, column)
	when DUI_ASSERTS {
		invariant(table_order_valid(ui, state.order[:], len(table_ctx.columns)), "dui: moved table column order is not a permutation")
	}
	state.layout_changed = true
}

@(require_results, deferred_in_out = table_row_end)
table_row :: proc(ui: ^UI, row: int, options: Table_Row = {}) -> bool {
	table_ctx := &ui.tables[len(ui.tables) - 1]
	style := table_ctx.style
	state := table_ctx.state
	key := table_ctx.options.keys[row]
	row_id := sub_id(table_ctx.id, key)

	table_ctx.row = row
	table_ctx.row_key = key
	table_ctx.row_id = row_id
	table_ctx.row_info = options
	table_ctx.next_col = 0
	table_ctx.row_clip = false
	table_ctx.expanded = options.branch && has_key(state.expanded[:], key)

	if ui.a11y_expand_id == row_id {
		if ui.a11y_press == row_id do ui.a11y_press = 0
		ui.a11y_expand_id = 0

		if options.branch && ui.a11y_expand != table_ctx.expanded {
			table_toggle(ui, table_ctx, key, ui.a11y_expand)
			table_ctx.expanded = ui.a11y_expand
		}
	}

	result := interact(ui, row_id)
	rows_mode := table_ctx.options.mode == .Rows
	if rows_mode && result.clicked && !options.disabled {
		table_ctx.click = row
		table_ctx.mods = ui.mods
	}

	selected := false
	if rows_mode {
		selected = has_key(state.selected[:], key)
	} else {
		selected = table_row_in_block(table_ctx, row)
	}

	fill: Color
	if rows_mode && selected do fill = style.selected

	row_hover: Look
	if rows_mode && !selected {
		row_hover = {
			fill = style.hover,
		}
	}

	row_idx := enter_node(
		ui,
		row_id,
		{
			position = .Absolute,
			offset = {0, f32(row) * style.row_height},
			width = grow(min = table_ctx.total),
			height = fixed(style.row_height),
			clickable = rows_mode,
			disabled = options.disabled,
			role = .Row,
			label = options.label,
			fill = fill,
			hover = row_hover,
			border = style.line,
			border_sides = {bottom = 1},
		},
	)
	row_a11y := node_a11y_mut(ui, &ui.nodes[row_idx])
	row_a11y.place.row = i32(row) + 1 + table_ctx.header_n
	if options.level > 0 {
		row_a11y.place.level = options.level
	}
	if selected {
		row_a11y.states += {.Selected}
	}
	if options.branch {
		if table_ctx.expanded {
			row_a11y.states += {.Expanded}
		} else {
			row_a11y.states += {.Collapsed}
		}
	}

	append(
		&table_ctx.rows,
		Table_Built_Row {
			index = row,
			key = key,
			id = row_id,
			level = options.level,
			branch = options.branch,
			expanded = table_ctx.expanded,
		},
	)

	lead_x := table_ctx.scroll_x
	if table_ctx.options.checks {
		check_id := sub_id(row_id, TABLE_LEAD_TAG + 1)
		enter_node(
			ui,
			check_id,
			{
				position = .Absolute,
				offset = {lead_x, 0},
				width = fixed(style.check_width),
				height = fixed(style.row_height),
				align = .Center,
				justify = .Center,
			},
		)
		on := has_key(state.selected[:], key)
		before := on
		check := checkbox(ui, "", &on, {key = u64(check_id)})
		table_patch_control(ui, check.id, fmt.tprintf("Select %s", options.label))
		if on != before {
			toggle_key(&state.selected, key, on)
			state.anchor = {key, 0}
			ui.dirty = true
		}

		leave(ui)
		lead_x += style.check_width
	}

	if table_ctx.options.row_numbers {
		number_id := sub_id(row_id, TABLE_LEAD_TAG + 2)
		number := interact(ui, number_id)
		if number.clicked && len(table_ctx.columns) > 0 {
			extend := .Shift in ui.mods
			table_set_cursor(table_ctx, row, state.order[0], extend)
			if !extend {
				last_column := state.order[len(state.order) - 1]
				table_set_cursor(table_ctx, row, last_column, true)
			}
			ui.dirty = true
		}

		whole := table_row_in_block(table_ctx, row)
		label := fmt.tprint(row + 1)

		number_fill := style.header_fill
		if whole do number_fill = style.block

		number_idx := enter_node(
			ui,
			number_id,
			{
				position = .Absolute,
				offset = {lead_x, 0},
				width = fixed(style.row_header_width),
				height = fixed(style.row_height),
				align = .Center,
				justify = .Center,
				clickable = true,
				role = .Row_Header,
				label = label,
				fill = number_fill,
				text = style.header_text,
				border = style.line,
				border_sides = {right = 1},
			},
		)
		number_a11y := node_a11y_mut(ui, &ui.nodes[number_idx])
		number_a11y.place.row = i32(row) + 1 + table_ctx.header_n
		number_a11y.place.col = 1
		if whole {
			number_a11y.states += {.Selected}
		}

		label_idx := add_node(ui, sub_id(number_id, 1), .Text, {})
		set_text(ui, label_idx, label)
		ui.nodes[label_idx].flags += {.Hidden_A11y}
		leave(ui)
	}

	return true
}

@(private)
table_row_end :: proc(ui: ^UI, row: int, options: Table_Row, ok: bool) {
	table_ctx := &ui.tables[len(ui.tables) - 1]
	if table_ctx.row_clip do leave(ui)
	leave(ui)
}

@(private)
table_toggle :: proc(ui: ^UI, table_ctx: ^Table_Ctx, key: u64, open: bool) {
	toggle_key(&table_ctx.state.expanded, key, open)
	ui.dirty = true
}

@(private)
table_span_width :: proc(table_ctx: ^Table_Ctx, column, span: int) -> f32 {
	width := table_ctx.state.widths[column]
	start := table_ctx.pos[column]
	for extra in 1 ..< max(span, 1) {
		if start + extra >= len(table_ctx.state.order) do break

		span_column := table_ctx.state.order[start + extra]
		width += table_ctx.state.widths[span_column]
	}

	return width
}

@(require_results, deferred_in_out = table_cell_end)
table_cell :: proc(ui: ^UI, column: int, text: string, options: Table_Cell = {}) -> bool {
	table_ctx := &ui.tables[len(ui.tables) - 1]
	style := table_ctx.style
	state := table_ctx.state
	memory := table_ctx.memory
	spec := table_ctx.columns[column]
	pinned := spec.pinned || spec.fixed
	cells_mode := table_ctx.options.mode == .Cells

	if !pinned && !table_ctx.row_clip {
		enter_node(
			ui,
			sub_id(table_ctx.row_id, TABLE_CLIP_TAG),
			{
				position = .Absolute,
				offset = {table_ctx.pinned + table_ctx.scroll_x, 0},
				width = fixed(max(table_ctx.view_w - table_ctx.pinned, 0)),
				height = fixed(
					style.row_height * f32(len(table_ctx.options.keys) - table_ctx.row),
				),
				clip = true,
			},
		)
		table_ctx.row_clip = true
	}

	cell_x := table_ctx.xs[column]
	if pinned {
		cell_x += table_ctx.scroll_x
	} else {
		cell_x -= table_ctx.pinned + table_ctx.scroll_x
	}

	row := table_ctx.row
	cell_id := sub_id(table_ctx.row_id, u64(column) + 1)
	label := options.label
	if label == "" do label = text

	first := table_ctx.pos[column] == 0
	on_cursor := state.cursor.row == table_ctx.row_key && state.cursor.column == column
	editing := state.editing && on_cursor

	if cells_mode {
		_ = interact(ui, cell_id)
		dragged_over := memory.selecting && ui.pointer.down[.Left] && pointer_over(ui, cell_id)
		if ui.active == cell_id && ui.pointer.pressed[.Left] && !table_ctx.row_info.disabled {
			table_set_cursor(table_ctx, row, column, .Shift in ui.mods)
			memory.selecting = true
			if scroll := scroll_state(ui, sub_id(table_ctx.id, TABLE_BODY_TAG)); scroll != nil {
				memory.press_scroll = scroll.offset
			}
			ui.dirty = true
		} else if dragged_over && (table_ctx.cursor_row != row || state.cursor.column != column) {
			table_set_cursor(table_ctx, row, column, true)
			memory.focus_to = state.cursor
			ui.dirty = true
		}

		if ui.right_click == cell_id && !table_in_block(table_ctx, row, column) {
			table_set_cursor(table_ctx, row, column, false)
			set_focus(ui, cell_id, false)
			ui.dirty = true
		}
		if ui.focus == cell_id do table_ctx.focused = {row, column, cell_id}
	}

	in_block := table_in_block(table_ctx, row, column)
	fill: Color
	if in_block do fill = style.block

	role := Role.Cell
	if cells_mode do role = .Grid_Cell
	if table_ctx.options.row_headers && first do role = .Row_Header

	row_span := max(options.row_span, 1)
	col_span := max(options.col_span, 1)
	cell_box := Box {
		position = .Absolute,
		offset = {cell_x, 0},
		width = fixed(table_span_width(table_ctx, column, options.col_span)),
		height = fixed(style.row_height * f32(row_span)),
		dir = .Row,
		align = .Center,
		gap = 4,
		padding = style.padding,
		clickable = cells_mode,
		focusable = cells_mode,
		role = role,
		label = label,
		fill = fill,
		focus = {border = style.cursor},
	}
	if !first || !table_ctx.options.tree {
		cell_box.border = style.line
		cell_box.border_sides = {
			right = 1,
		}
	}
	if pinned &&
	   !in_block &&
	   !(table_ctx.options.mode == .Rows && has_key(state.selected[:], table_ctx.row_key)) {
		cell_box.fill = style.surface.fill
	}

	flags: Node_Flags
	if cells_mode do flags = {.Roving_Item}

	cell_idx := enter_node(ui, cell_id, cell_box, flags)
	cell_a11y := node_a11y_mut(ui, &ui.nodes[cell_idx])
	cell_a11y.place.row = i32(row) + 1 + table_ctx.header_n
	cell_a11y.place.col = i32(table_ctx.pos[column]) + 1 + table_ctx.lead_n
	cell_a11y.place.row_span = i32(row_span)
	cell_a11y.place.col_span = i32(col_span)
	cell_a11y.place.header = table_ctx.headers[column]
	if in_block {
		cell_a11y.states += {.Selected}
	}

	if cells_mode && on_cursor {
		mark_stop(ui, cell_id)
	} else if cells_mode && state.cursor.row == 0 && row == 0 && first {
		mark_stop(ui, cell_id)
	}
	append(&table_ctx.cells, Table_Built_Cell{row, column, cell_id})

	if table_ctx.options.tree && first {
		level := max(table_ctx.row_info.level, 1)
		add_node(
			ui,
			sub_id(cell_id, 4),
			.Box,
			{width = fixed(f32(level - 1) * style.indent)},
			{.Hidden_A11y},
		)

		arrow_id := sub_id(cell_id, TABLE_ARROW_TAG)
		arrow_box := Box {
			width   = fixed(style.arrow_size + 4),
			height  = fixed(style.row_height),
			align   = .Center,
			justify = .Center,
		}
		if table_ctx.row_info.branch {
			arrow := interact(ui, arrow_id)
			if arrow.clicked {
				table_toggle(ui, table_ctx, table_ctx.row_key, !table_ctx.expanded)
			}

			arrow_box.clickable = true
			enter_node(ui, arrow_id, arrow_box, {.Hidden_A11y})

			arrow_icon: Icon = .Chevron_Right
			if table_ctx.expanded do arrow_icon = .Chevron_Down

			icon_child(ui, arrow_id, 1, arrow_icon, style.arrow_size, style.arrow)
			leave(ui)
		} else {
			add_node(ui, arrow_id, .Box, arrow_box, {.Hidden_A11y})
		}
	}

	if editing {
		table_edit_cell(ui, table_ctx, column, text, label)
	} else if text != "" {
		text_idx := add_node(ui, sub_id(cell_id, 1), .Text, {width = grow()})
		set_text(ui, text_idx, text)
		ui.nodes[text_idx].bits -= {.Wrap}
		ui.nodes[text_idx].bits += {.Clip}
		ui.nodes[text_idx].flags += {.Clip}
		if memory.fit == column {
			measured := layout_text(ui, text, node_style(ui, &ui.nodes[text_idx]), 0, ui.temp)

			indent: f32
			if table_ctx.options.tree && first {
				indent =
					f32(max(table_ctx.row_info.level, 1) - 1) * style.indent + style.arrow_size + 8
			}

			memory.fit_w = max(memory.fit_w, measured.width + indent)
		}
	}

	return true
}

@(private)
table_cell_end :: proc(ui: ^UI, column: int, text: string, options: Table_Cell, ok: bool) {
	cell_idx := ui.stack[len(ui.stack) - 1]
	leave(ui)
	ui.last_id = ui.nodes[cell_idx].id
	ui.last_node = cell_idx
}

@(private)
table_edit_cell :: proc(ui: ^UI, table_ctx: ^Table_Ctx, column: int, text, label: string) {
	memory := table_ctx.memory
	state := table_ctx.state
	if memory.edit_fresh {
		strings.builder_reset(&memory.edit)
		strings.write_string(&memory.edit, text)
	}

	result := field(
		ui,
		&memory.edit,
		{label = label, width = grow(), key = u64(table_ctx.row_key) ~ u64(column)},
	)
	memory.edit_field = result.id
	if memory.edit_fresh {
		memory.edit_fresh = false
		set_focus(ui, result.id, true)
		edit_end := strings.builder_len(memory.edit)
		set_field_selection(ui, result.id, edit_end, edit_end)
		ui.dirty = true
	}
	if !result.focused && ui.focus != result.id do return

	row := table_ctx.row
	commit :: proc(ui: ^UI, table_ctx: ^Table_Ctx, column: int) {
		state := table_ctx.state
		edited := tclone(ui, strings.to_string(table_ctx.memory.edit))
		state.edit = {state.cursor.row, column, edited}
		state.editing = false
		ui.dirty = true
	}

	switch {
	case key_pressed(ui, .Escape):
		state.editing = false
		memory.focus_to = state.cursor
		ui.dirty = true
	case result.submitted:
		commit(ui, table_ctx, column)
		table_set_cursor(table_ctx, min(row + 1, len(table_ctx.options.keys) - 1), column, false)
		memory.focus_to = state.cursor
	case key_pressed(ui, .Tab):
		commit(ui, table_ctx, column)
		next_pos := min(table_ctx.pos[column] + 1, len(state.order) - 1)
		table_set_cursor(table_ctx, row, state.order[next_pos], false)
		memory.focus_to = state.cursor
	}
}

@(private)
table_row_click :: proc(ui: ^UI, table_ctx: ^Table_Ctx) {
	state := table_ctx.state
	keys := table_ctx.options.keys
	key := keys[table_ctx.click]

	switch {
	case table_ctx.options.multi && .Shift in table_ctx.mods:
		from := key_index(keys, state.anchor.row)
		if from < 0 do from = table_ctx.click

		clear(&state.selected)
		for row in min(from, table_ctx.click) ..= max(from, table_ctx.click) {
			append(&state.selected, keys[row])
		}
	case table_ctx.options.multi && primary_mod(ui) in table_ctx.mods:
		toggle_key(&state.selected, key, !has_key(state.selected[:], key))
		state.anchor = {key, 0}
	case:
		clear(&state.selected)
		append(&state.selected, key)
		state.anchor = {key, 0}
	}

	state.cursor = {key, 0}
	ui.dirty = true
}

@(private)
table_page :: proc(table_ctx: ^Table_Ctx) -> int {
	return max(1, int(table_ctx.view_h / table_ctx.style.row_height))
}

@(private)
table_row_keys :: proc(ui: ^UI, table_ctx: ^Table_Ctx) {
	state := table_ctx.state
	keys := table_ctx.options.keys
	if len(keys) == 0 do return

	cursor_idx := key_index(keys, state.cursor.row)
	last_idx := len(keys) - 1

	for &event in ui.events {
		if event.handled || event.kind != .Key do continue

		mods := event.mods
		extend := mods == {.Shift} && table_ctx.options.multi
		plain := mods == {} || extend
		target := -1
		handled := true

		#partial switch event.key {
		case .Up:
			if plain {
				target = max(cursor_idx - 1, 0)
			}
		case .Down:
			if plain {
				target = min(cursor_idx + 1, last_idx)
			}
		case .Home:
			if plain {
				target = 0
			}
		case .End:
			if plain {
				target = last_idx
			}
		case .Page_Up:
			if plain {
				target = max(cursor_idx - table_page(table_ctx), 0)
			}
		case .Page_Down:
			if plain {
				target = min(cursor_idx + table_page(table_ctx), last_idx)
			}
		case .A:
			if mods == {primary_mod(ui)} && table_ctx.options.multi {
				clear(&state.selected)
				for key in keys {
					append(&state.selected, key)
				}
				ui.dirty = true
			} else {
				handled = false
			}
		case .Left, .Right:
			built := -1
			for row, row_idx in table_ctx.rows {
				if row.index == cursor_idx do built = row_idx
			}

			if mods != {} || built < 0 || !table_ctx.rows[built].branch {
				handled = false
				break
			}

			table_toggle(
				ui,
				table_ctx,
				table_ctx.rows[built].key,
				key_mirrored(ui, event.key) == .Right,
			)
		case:
			handled = false
		}
		if !handled do continue

		event.handled = true
		if target < 0 do continue

		if extend {
			from := key_index(keys, state.anchor.row)
			if from < 0 do from = target

			clear(&state.selected)
			for row in min(from, target) ..= max(from, target) {
				append(&state.selected, keys[row])
			}
		} else {
			clear(&state.selected)
			append(&state.selected, keys[target])
			state.anchor = {keys[target], 0}
		}

		state.cursor = {keys[target], 0}
		cursor_idx = target
		table_reveal_row(ui, table_ctx, target)
		ui.dirty = true
	}
}

@(private)
table_reveal_row :: proc(ui: ^UI, table_ctx: ^Table_Ctx, row: int) {
	scroll := scroll_state(ui, sub_id(table_ctx.id, TABLE_BODY_TAG))
	if scroll == nil do return

	row_height := table_ctx.style.row_height
	top := f32(row) * row_height
	if top < scroll.offset.y {
		scroll.offset.y = top
	} else if top + row_height > scroll.offset.y + table_ctx.view_h {
		scroll.offset.y = top + row_height - table_ctx.view_h
	}

	scroll.pending.y = 0
}

@(private)
table_cell_keys :: proc(ui: ^UI, table_ctx: ^Table_Ctx) {
	state := table_ctx.state
	memory := table_ctx.memory
	keys := table_ctx.options.keys
	order := state.order[:]
	if table_ctx.focused.row < 0 || len(order) == 0 do return

	row := table_ctx.focused.row
	column_pos := table_ctx.pos[table_ctx.focused.column]
	last_row := len(keys) - 1
	last_col := len(order) - 1

	for &event in ui.events {
		if event.handled || event.kind != .Key do continue

		mods := event.mods
		extend := mods == {.Shift}
		plain := mods == {} || extend
		to_row := row
		to_col := column_pos
		handled := true

		anchor_row := row
		if table_ctx.anchor_row >= 0 do anchor_row = table_ctx.anchor_row

		anchor_col := column_pos
		if state.anchor.row != 0 {
			invariant(
				state.anchor.column >= 0 && state.anchor.column < len(table_ctx.pos),
				"dui: table anchor column is outside the columns",
			)
			anchor_col = table_ctx.pos[state.anchor.column]
		}

		block := anchor_row != row || anchor_col != column_pos

		#partial switch event.key {
		case .Left, .Right:
			forward := key_mirrored(ui, event.key) == .Right
			built := -1
			for each, built_idx in table_ctx.rows {
				if each.index == row do built = built_idx
			}

			if !plain {
				handled = false
			} else if table_ctx.options.tree && column_pos == 0 && built >= 0 && !extend {
				tree_row := table_ctx.rows[built]
				switch {
				case forward && tree_row.branch && !tree_row.expanded:
					table_toggle(ui, table_ctx, tree_row.key, true)
				case !forward && tree_row.branch && tree_row.expanded:
					table_toggle(ui, table_ctx, tree_row.key, false)
				case !forward && tree_row.level > 1:
					for parent_idx := built - 1; parent_idx >= 0; parent_idx -= 1 {
						parent_row := table_ctx.rows[parent_idx]
						if parent_row.level < tree_row.level {
							to_row = parent_row.index
							break
						}
					}
				case forward:
					to_col = min(column_pos + 1, last_col)
				}
			} else if block && !extend {
				to_row = anchor_row
				to_col = min(anchor_col, column_pos)
				if forward do to_col = max(anchor_col, column_pos)
			} else {
				to_col = max(column_pos - 1, 0)
				if forward do to_col = min(column_pos + 1, last_col)
			}
		case .Up:
			if mods == {} || extend {
				to_row = max(row - 1, 0)
			} else if mods == {primary_mod(ui)} {
				to_row = 0
			} else {
				handled = false
			}
		case .Down:
			if mods == {} || extend {
				to_row = min(row + 1, last_row)
			} else if mods == {primary_mod(ui)} {
				to_row = last_row
			} else {
				handled = false
			}
		case .Home:
			if plain {
				to_col = 0
			} else if mods == {.Ctrl} || mods == {.Cmd} {
				to_row = 0
				to_col = 0
			} else {
				handled = false
			}
		case .End:
			if plain {
				to_col = last_col
			} else if mods == {.Ctrl} || mods == {.Cmd} {
				to_row = last_row
				to_col = last_col
			} else {
				handled = false
			}
		case .Page_Up:
			if plain {
				to_row = max(row - table_page(table_ctx), 0)
			}
		case .Page_Down:
			if plain {
				to_row = min(row + table_page(table_ctx), last_row)
			}
		case .A:
			if mods == {primary_mod(ui)} {
				table_set_cursor(table_ctx, 0, order[0], false)
				table_set_cursor(table_ctx, last_row, order[last_col], true)
				ui.dirty = true
				event.handled = true
				continue
			}
			handled = false
		case .F2:
			if table_ctx.options.editable && mods == {} {
				state.editing = true
				memory.edit_fresh = true
				ui.dirty = true
			} else {
				handled = false
			}
		case:
			handled = false
		}
		if !handled do continue

		event.handled = true
		if to_row == row && to_col == column_pos && !(block && !extend) {
			continue
		}

		table_set_cursor(table_ctx, to_row, order[to_col], extend)
		memory.focus_to = state.cursor
		row = to_row
		column_pos = to_col
		ui.dirty = true
	}
}

// A drag past the body's edge extends the block to where the pointer would be had the content
// not scrolled since the press, and scrolls that cell into view.
@(private)
table_drag_edge :: proc(ui: ^UI, table_ctx: ^Table_Ctx) {
	body_id := sub_id(table_ctx.id, TABLE_BODY_TAG)
	body, found := prev_get(ui, body_id)
	scroll := scroll_state(ui, body_id)
	keys := table_ctx.options.keys
	if !found || scroll == nil || table_ctx.cursor_row < 0 || len(keys) == 0 do return

	view := body.rect
	pointer := pointer_pos(ui)
	press := table_ctx.memory.press_scroll
	row := table_ctx.cursor_row
	column := table_ctx.state.cursor.column
	invariant(
		column >= 0 && column < len(table_ctx.columns),
		"dui: table cursor column is outside the columns",
	)
	row_height := table_ctx.style.row_height
	moved := false

	// A cell that stays in view is under the pointer, not past the edge of those that scroll.
	under := table_ctx.columns[column]
	on_pinned := (under.pinned || under.fixed) && pointer.x >= view.x
	past_left := pointer.x < view.x + table_ctx.pinned && !on_pinned
	if pointer.x > view.x + table_ctx.view_w || past_left {
		content_x := pointer.x - view.x + press.x
		for each in table_ctx.state.order {
			spec := table_ctx.columns[each]
			if spec.pinned || spec.fixed do continue

			column = each
			if content_x < table_ctx.xs[each] + table_ctx.state.widths[each] do break
		}
		moved = true
	}

	if pointer.y > view.y + table_ctx.view_h || pointer.y < view.y {
		row = clamp(int((pointer.y - view.y + press.y) / row_height), 0, len(keys) - 1)
		moved = true
	}

	if !moved || (row == table_ctx.cursor_row && column == table_ctx.state.cursor.column) {
		return
	}

	table_set_cursor(table_ctx, row, column, true)
	table_ctx.memory.focus_to = table_ctx.state.cursor

	left := table_ctx.xs[column]
	right := left + table_ctx.state.widths[column]
	if right > scroll.offset.x + table_ctx.view_w {
		scroll.offset.x = right - table_ctx.view_w
	} else if left < scroll.offset.x + table_ctx.pinned {
		scroll.offset.x = max(0, left - table_ctx.pinned)
	}

	scroll.pending.x = 0
	table_reveal_row(ui, table_ctx, row)
	ui.dirty = true
}

@(private)
table_end :: proc(
	ui: ^UI,
	state: ^Table_State,
	columns: []Column,
	options: Table,
	loc: runtime.Source_Code_Location,
) {
	table_ctx := &ui.tables[len(ui.tables) - 1]
	memory := table_ctx.memory
	if options.mode == .Cells do pop(&ui.groups)

	if table_ctx.click >= 0 do table_row_click(ui, table_ctx)

	if memory.selecting && !ui.pointer.down[.Left] {
		memory.selecting = false
	} else if memory.selecting {
		table_drag_edge(ui, table_ctx)
	}

	if options.mode == .Rows && ui.focus == table_ctx.id {
		table_row_keys(ui, table_ctx)
	} else if options.mode == .Cells && !state.editing {
		table_cell_keys(ui, table_ctx)
	}

	if target := memory.focus_to; target.row != 0 {
		for cell in table_ctx.cells {
			if options.keys[cell.row] == target.row && cell.column == target.column {
				set_focus(ui, cell.id, !memory.selecting)
				memory.focus_to = {}
				break
			}
		}

		if memory.focus_to.row != 0 do ui.dirty = true
	}

	if memory.fit >= 0 && memory.fit < len(state.widths) && memory.fit_w > 0 {
		padding := table_ctx.style.padding
		state.widths[memory.fit] = max(
			column_min(table_ctx, memory.fit),
			memory.fit_w + padding.left + padding.right,
		)
		state.layout_changed = true
		memory.fit = -1
		memory.fit_w = 0
		ui.dirty = true
	}

	leave(ui)
	scroll_finish(ui)
	leave(ui)
	ui.last_id = table_ctx.id
	pop(&ui.tables)
}

@(private)
table_style :: proc(
	listbox: Listbox_Style,
	muted, border, background, accent: Color,
) -> Table_Style {
	return {
		surface = {
			fill = background,
			border = border,
			border_width = 1,
			radius = listbox.surface.radius,
		},
		header_height = 30,
		row_height = 28,
		padding = {8, 0, 8, 0},
		header_text = {weight = .Medium},
		header_fill = background,
		line = border,
		selected = listbox.option.selected,
		block = with_alpha(accent, 40),
		cursor = accent,
		hover = listbox.option.hover,
		row_header_width = 40,
		check_width = 32,
		column_width = 120,
		min_width = 40,
		indent = 16,
		arrow = muted,
		arrow_size = 14,
		sort_size = 12,
	}
}
