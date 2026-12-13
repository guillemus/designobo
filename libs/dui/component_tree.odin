package dui

import "base:runtime"
import "core:strings"
import "core:unicode/utf8"

TREE_CONTENT_TAG :: 0x7ee1
TREE_MEMORY_TAG :: 0x7ee2
TREE_ARROW_TAG :: 0xa770
TREE_SPRING_DELAY :: 0.7
TREE_DRAG_THRESHOLD :: 4

Tree_Style :: struct {
	surface:    Surface,
	row:        Option_Style,
	row_height: f32,
	indent:     f32,
	arrow:      Color,
	arrow_size: f32,
	arrow_box:  f32,
	drop:       Color,
}

// App-owned tree state. Rows are named by key, so expansion and selection survive sorting and filtering.
// indent, outdent and drop hold the user's request from this frame for the app to apply to its data.
Tree_State :: struct {
	expanded: [dynamic]u64,
	selected: [dynamic]u64,
	cursor:   u64,
	anchor:   u64,
	indent:   u64,
	outdent:  u64,
	drop:     Tree_Drop,
}

Tree_Drop :: struct {
	key:  u64,
	onto: u64,
}

Tree :: struct {
	label:   string,
	width:   Size,
	height:  Size,
	key:     u64,
	multi:   bool,
	outline: bool,
	drag:    bool,
	style:   ^Tree_Style,
}

Tree_Item :: struct {
	key:      u64,
	branch:   bool,
	icon:     Icon,
	disabled: bool,
}

@(private)
Tree_Row :: struct {
	key:      u64,
	id:       Id,
	label:    string,
	level:    i32,
	parent:   int,
	branch:   bool,
	expanded: bool,
	disabled: bool,
	icon:     Icon,
	node:     i32,
}

@(private)
Tree_Memory :: struct {
	parents:    map[u64]u64,
	deep:       u64,
	deep_frame: u64,
	drag:       u64,
	drag_from:  Vec2,
	dragging:   bool,
	over:       u64,
	over_since: f64,
	sprung:     [dynamic]u64,
}

Tree_Ctx :: struct {
	id:      Id,
	state:   ^Tree_State,
	memory:  ^Tree_Memory,
	options: Tree,
	style:   ^Tree_Style,
	rows:    [dynamic]Tree_Row,
	open:    [dynamic]int,
	first:   int,
	last:    int,
	content: i32,
	click:   int,
	mods:    Mods,
}

tree_key :: proc(label: string, parent: u64 = 0) -> u64 {
	return mix(parent, hash_string(label))
}

tree_expanded :: proc(state: ^Tree_State, key: u64) -> bool {
	for open_key in state.expanded {
		if open_key == key do return true
	}

	return false
}

tree_selected :: proc(state: ^Tree_State, key: u64) -> bool {
	for selected_key in state.selected {
		if selected_key == key do return true
	}

	return false
}

tree_set_expanded :: proc(state: ^Tree_State, key: u64, open: bool) {
	for open_key, open_idx in state.expanded {
		if open_key != key do continue

		if !open do unordered_remove(&state.expanded, open_idx)
		return
	}

	if open do append(&state.expanded, key)
}

tree_state_destroy :: proc(state: ^Tree_State) {
	delete(state.expanded)
	delete(state.selected)
	state^ = {}
}

@(private)
tree_memory_destroy :: proc(ui: ^UI, data: rawptr) {
	memory := (^Tree_Memory)(data)
	delete(memory.parents)
	delete(memory.sprung)
}

@(private)
tree_toggle_selected :: proc(state: ^Tree_State, key: u64) {
	for selected_key, selected_idx in state.selected {
		if selected_key == key {
			ordered_remove(&state.selected, selected_idx)
			return
		}
	}

	append(&state.selected, key)
}

@(private)
tree_descends :: proc(memory: ^Tree_Memory, key, ancestor: u64) -> bool {
	current_key := key
	for depth := 0; current_key != 0 && depth < MAX_CHAIN_DEPTH; depth += 1 {
		if current_key == ancestor do return true

		current_key = memory.parents[current_key] or_break
	}

	return false
}

@(private)
tree_inside_deep :: proc(tree_ctx: ^Tree_Ctx) -> bool {
	if tree_ctx.memory.deep == 0 do return false

	for open_idx in tree_ctx.open {
		if tree_ctx.rows[open_idx].key == tree_ctx.memory.deep {
			return true
		}
	}

	return false
}

@(private)
tree_collapse :: proc(ui: ^UI, tree_ctx: ^Tree_Ctx, key: u64, id: Id, deep: bool) {
	state := tree_ctx.state
	tree_set_expanded(state, key, false)
	if deep {
		for open_idx := len(state.expanded) - 1; open_idx >= 0; open_idx -= 1 {
			if tree_descends(tree_ctx.memory, state.expanded[open_idx], key) {
				unordered_remove(&state.expanded, open_idx)
			}
		}
	}

	if state.cursor != key &&
	   state.cursor != 0 &&
	   tree_descends(tree_ctx.memory, state.cursor, key) {
		had_focus := ui.focus == sub_id(tree_ctx.id, state.cursor)
		if tree_selected(state, state.cursor) && !tree_ctx.options.multi {
			clear(&state.selected)
			append(&state.selected, key)
		}

		state.cursor = key
		state.anchor = key
		if had_focus do set_focus(ui, id, ui.focus_visible)
	}

	ui.dirty = true
}

@(private)
tree_expand :: proc(ui: ^UI, tree_ctx: ^Tree_Ctx, key: u64, deep: bool) {
	tree_set_expanded(tree_ctx.state, key, true)
	if deep {
		tree_ctx.memory.deep = key
		tree_ctx.memory.deep_frame = ui.frame
	}

	ui.dirty = true
}

@(require_results, deferred_in = tree_end)
tree :: proc(ui: ^UI, state: ^Tree_State, options: Tree = {}, loc := #caller_location) -> bool {
	style := options.style
	if style == nil {
		style = &ui.styles.tree
	}

	id := make_id(ui, loc, options.key)
	memory, _ := get_state(ui, sub_id(id, TREE_MEMORY_TAG), Tree_Memory, tree_memory_destroy)
	state.indent = 0
	state.outdent = 0
	state.drop = {}

	tree_box := surface_layer_box(style.surface, options.width, .Tree, options.label)
	tree_box.height = options.height
	if tree_box.width == {} do tree_box.width = grow()

	scroll_begin(ui, id, tree_box, false)
	content_idx := enter_node(ui, sub_id(id, TREE_CONTENT_TAG), {width = grow()})

	offset: f32
	view_height := ui.size.y
	if scroll := scroll_state(ui, id); scroll != nil {
		offset = scroll.offset.y
		if scroll.view.y > 0 do view_height = scroll.view.y
	}

	row_height := style.row_height
	tree_ctx := Tree_Ctx {
		id      = id,
		state   = state,
		memory  = memory,
		options = options,
		style   = style,
		rows    = make([dynamic]Tree_Row, 0, 64, ui.temp),
		open    = make([dynamic]int, 0, 8, ui.temp),
		first   = int(offset / row_height) - 2,
		last    = int((offset + view_height) / row_height) + 2,
		content = content_idx,
		click   = -1,
	}
	append(&ui.trees, tree_ctx)
	roving_begin(ui, id)

	return true
}

// A row of the innermost tree. Returns true when the row is an expanded branch: emit its children
// inside the if block.
@(deferred_in_out = tree_item_end)
tree_item :: proc(ui: ^UI, label: string, options: Tree_Item = {}) -> bool {
	tree_ctx := &ui.trees[len(ui.trees) - 1]
	state := tree_ctx.state

	parent_idx := -1
	if len(tree_ctx.open) > 0 {
		parent_idx = tree_ctx.open[len(tree_ctx.open) - 1]
	}

	parent_key: u64
	level: i32 = 1
	if parent_idx >= 0 {
		parent_row := tree_ctx.rows[parent_idx]
		parent_key = parent_row.key
		level = parent_row.level + 1
	}

	key := options.key
	if key == 0 do key = tree_key(label, parent_key)

	row_id := sub_id(tree_ctx.id, key)
	tree_ctx.memory.parents[key] = parent_key

	expanded := options.branch && tree_expanded(state, key)
	if options.branch && !expanded && tree_inside_deep(tree_ctx) {
		tree_set_expanded(state, key, true)
		expanded = true
	}

	if ui.a11y_expand_id == row_id {
		if ui.a11y_press == row_id do ui.a11y_press = 0
		ui.a11y_expand_id = 0

		if options.branch && !options.disabled && ui.a11y_expand != expanded {
			if ui.a11y_expand {
				tree_expand(ui, tree_ctx, key, false)
			} else {
				tree_collapse(ui, tree_ctx, key, row_id, false)
			}
			expanded = ui.a11y_expand
		}
	}

	arrow_id := sub_id(row_id, TREE_ARROW_TAG)
	arrow := interact(ui, arrow_id)
	if options.branch && arrow.hovered && ui.pointer.pressed[.Left] && ui.focus == row_id {
		if ui.focus_before != row_id && is_inside(ui, ui.focus_before, tree_ctx.id) {
			set_focus(ui, ui.focus_before, false)
		}
	}
	if options.branch && !options.disabled && arrow.clicked {
		deep := .Alt in ui.mods
		if expanded {
			tree_collapse(ui, tree_ctx, key, row_id, deep)
		} else {
			tree_expand(ui, tree_ctx, key, deep)
		}
		expanded = !expanded
	}

	result := interact(ui, row_id)
	if result.clicked && !options.disabled {
		tree_ctx.click = len(tree_ctx.rows)
		tree_ctx.mods = ui.mods
	}

	row := Tree_Row {
		key      = key,
		id       = row_id,
		label    = label,
		level    = level,
		parent   = parent_idx,
		branch   = options.branch,
		expanded = expanded,
		disabled = options.disabled,
		icon     = options.icon,
		node     = -1,
	}
	append(&tree_ctx.rows, row)
	row_idx := len(tree_ctx.rows) - 1

	in_window := row_idx >= tree_ctx.first && row_idx <= tree_ctx.last
	if in_window || key == state.cursor || row_id == ui.focus {
		tree_build_row(ui, tree_ctx, row_idx)
	}

	if expanded do append(&tree_ctx.open, row_idx)

	return expanded
}

@(private)
tree_item_end :: proc(ui: ^UI, label: string, options: Tree_Item, open: bool) {
	if !open do return

	tree_ctx := &ui.trees[len(ui.trees) - 1]
	pop(&tree_ctx.open)
}

@(private)
tree_build_row :: proc(ui: ^UI, tree_ctx: ^Tree_Ctx, row_idx: int) {
	row := &tree_ctx.rows[row_idx]
	if row.node >= 0 do return

	style := tree_ctx.style
	state := tree_ctx.state
	selected := tree_selected(state, row.key)
	focused := ui.focus == row.id
	highlighted := focused && ui.focus_visible

	fill: Color
	if selected {
		fill = style.row.selected
	} else if highlighted {
		fill = style.row.highlight
	} else if tree_ctx.memory.dragging &&
	   tree_ctx.memory.over == row.key &&
	   tree_drop_ok(tree_ctx, row.key) {
		fill = style.drop
	}

	hover := Look {
		fill = style.row.hover,
	}
	if selected do hover = {}

	row_padding := style.row.padding
	row_box := Box {
		position = .Absolute,
		offset = {0, f32(row_idx) * style.row_height},
		width = grow(),
		height = fixed(style.row_height),
		dir = .Row,
		align = .Center,
		gap = style.row.gap,
		padding = {row_padding.left + f32(row.level - 1) * style.indent, 0, row_padding.right, 0},
		radius = style.row.radius,
		clickable = true,
		focusable = true,
		disabled = row.disabled,
		role = .Tree_Item,
		label = row.label,
		fill = fill,
		hover = hover,
		focus = {border = {1, 1, 1, 0}},
	}
	node_idx := enter_node(ui, row.id, row_box, {.Roving_Item})
	row.node = node_idx

	row_a11y := node_a11y_mut(ui, &ui.nodes[node_idx])
	row_a11y.place.level = row.level
	if selected {
		row_a11y.states += {.Selected}
	}
	if row.branch {
		if row.expanded {
			row_a11y.states += {.Expanded}
		} else {
			row_a11y.states += {.Collapsed}
		}
	}
	if row.key == state.cursor || (state.cursor == 0 && selected) {
		mark_stop(ui, row.id)
	}

	arrow_id := sub_id(row.id, TREE_ARROW_TAG)
	arrow_box := Box {
		width   = fixed(style.arrow_box),
		height  = fixed(style.row_height),
		align   = .Center,
		justify = .Center,
	}
	if row.branch {
		arrow_box.clickable = true
		enter_node(ui, arrow_id, arrow_box, {.Hidden_A11y})

		arrow_icon: Icon = .Chevron_Right
		if row.expanded do arrow_icon = .Chevron_Down

		icon_child(ui, arrow_id, 1, arrow_icon, style.arrow_size, style.arrow)
		leave(ui)
	} else {
		add_node(ui, arrow_id, .Box, arrow_box, {.Hidden_A11y})
	}

	if row.icon != .None {
		icon_child(ui, row.id, 2, row.icon, style.row.icon_size)
	}

	label_idx := add_node(ui, sub_id(row.id, 3), .Text, {width = grow()})
	set_text(ui, label_idx, row.label)
	ui.nodes[label_idx].bits -= {.Wrap}
	leave(ui)
}

@(private)
tree_drop_ok :: proc(tree_ctx: ^Tree_Ctx, onto: u64) -> bool {
	dragged := tree_ctx.memory.drag
	return dragged != 0 && onto != 0 && !tree_descends(tree_ctx.memory, onto, dragged)
}

@(private)
tree_move_to :: proc(ui: ^UI, tree_ctx: ^Tree_Ctx, row_idx: int, extend: bool) {
	state := tree_ctx.state
	row := &tree_ctx.rows[row_idx]
	state.cursor = row.key
	set_focus(ui, row.id, true)

	if tree_ctx.options.multi && extend {
		tree_select_range(tree_ctx, row_idx)
	} else {
		clear(&state.selected)
		append(&state.selected, row.key)
		state.anchor = row.key
	}

	if row.node < 0 do tree_build_row(ui, tree_ctx, row_idx)

	ui.dirty = true
}

@(private)
tree_row_of :: proc(tree_ctx: ^Tree_Ctx, key: u64) -> int {
	for row, row_idx in tree_ctx.rows {
		if row.key == key do return row_idx
	}

	return -1
}

@(private)
tree_select_range :: proc(tree_ctx: ^Tree_Ctx, to: int) {
	state := tree_ctx.state
	from := tree_row_of(tree_ctx, state.anchor)
	if from < 0 {
		from = to
		state.anchor = tree_ctx.rows[to].key
	}

	clear(&state.selected)

	for row_idx in min(from, to) ..= max(from, to) {
		row := tree_ctx.rows[row_idx]
		if !row.disabled do append(&state.selected, row.key)
	}
}

@(private)
tree_click :: proc(ui: ^UI, tree_ctx: ^Tree_Ctx) {
	state := tree_ctx.state
	row := tree_ctx.rows[tree_ctx.click]
	state.cursor = row.key

	switch {
	case tree_ctx.options.multi && .Shift in tree_ctx.mods:
		tree_select_range(tree_ctx, tree_ctx.click)
	case tree_ctx.options.multi && primary_mod(ui) in tree_ctx.mods:
		tree_toggle_selected(state, row.key)
		state.anchor = row.key
	case:
		clear(&state.selected)
		append(&state.selected, row.key)
		state.anchor = row.key
	}

	ui.dirty = true
}

@(private)
tree_typeahead :: proc(ui: ^UI, tree_ctx: ^Tree_Ctx, current: int, typed: string) -> int {
	if ui.time - ui.typeahead_time > TYPEAHEAD_RESET {
		clear(&ui.typeahead)
	}

	ui.typeahead_time = ui.time
	append(&ui.typeahead, typed)
	query := strings.to_lower(string(ui.typeahead[:]), ui.temp)

	first_rune, _ := utf8.decode_rune_in_string(query)
	same_rune := true
	for query_rune in query {
		same_rune &&= query_rune == first_rune
	}

	start_idx := current
	prefix := query
	if same_rune {
		prefix = query[:utf8.rune_size(first_rune)]
		start_idx = current + 1
	}

	for step in 0 ..< len(tree_ctx.rows) {
		row_idx := (start_idx + step) %% len(tree_ctx.rows)
		row := tree_ctx.rows[row_idx]
		if !row.disabled && strings.has_prefix(strings.to_lower(row.label, ui.temp), prefix) {
			return row_idx
		}
	}

	return -1
}

@(private)
tree_keys :: proc(ui: ^UI, tree_ctx: ^Tree_Ctx, cursor: int) {
	focus_idx := cursor
	state := tree_ctx.state
	style := tree_ctx.style

	page_rows := 1
	if scroll := scroll_state(ui, tree_ctx.id); scroll != nil {
		page_rows = max(1, int(scroll.view.y / style.row_height) - 1)
	}

	last_idx := len(tree_ctx.rows) - 1

	for &event in ui.events {
		if event.handled do continue

		row := tree_ctx.rows[focus_idx]
		if event.kind == .Text {
			event.handled = true
			if event.text == "*" {
				for sibling in tree_ctx.rows {
					if sibling.parent == row.parent && sibling.branch && !sibling.expanded {
						tree_expand(ui, tree_ctx, sibling.key, false)
					}
				}
			} else {
				found := tree_typeahead(ui, tree_ctx, focus_idx, event.text)
				if found >= 0 && found != focus_idx {
					tree_move_to(ui, tree_ctx, found, false)
					focus_idx = found
				}
			}
			continue
		}
		if event.kind != .Key do continue

		target := -1
		mods := event.mods
		extend := mods == {.Shift}
		plain := mods == {} || extend
		forward := key_mirrored(ui, event.key) == .Right
		handled := true

		#partial switch event.key {
		case .Up:
			if plain {
				target = max(focus_idx - 1, 0)
			}
		case .Down:
			if plain {
				target = min(focus_idx + 1, last_idx)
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
				target = max(focus_idx - page_rows, 0)
			}
		case .Page_Down:
			if plain {
				target = min(focus_idx + page_rows, last_idx)
			}
		case .A:
			if mods == {primary_mod(ui)} && tree_ctx.options.multi {
				clear(&state.selected)
				for each_row in tree_ctx.rows {
					append(&state.selected, each_row.key)
				}
				ui.dirty = true
			} else {
				handled = false
			}
		case .Left, .Right:
			if mods == {.Alt} && tree_ctx.options.outline {
				if forward {
					state.indent = row.key
				} else {
					state.outdent = row.key
				}
				ui.dirty = true
			} else if mods == {.Alt} {
				if forward && row.branch {
					tree_expand(ui, tree_ctx, row.key, true)
				} else if !forward {
					tree_collapse(ui, tree_ctx, row.key, row.id, true)
				}
			} else if mods == {} {
				switch {
				case forward && row.branch && !row.expanded:
					tree_expand(ui, tree_ctx, row.key, false)
				case forward &&
				     row.branch &&
				     focus_idx + 1 <= last_idx &&
				     tree_ctx.rows[focus_idx + 1].parent == focus_idx:
					target = focus_idx + 1
				case !forward && row.branch && row.expanded:
					tree_collapse(ui, tree_ctx, row.key, row.id, false)
				case !forward && row.parent >= 0:
					target = row.parent
				}
			} else {
				handled = false
			}
		case:
			handled = false
		}

		if !handled do continue

		event.handled = true
		if target >= 0 && target != focus_idx {
			tree_move_to(ui, tree_ctx, target, extend && event.key != .Left && event.key != .Right)
			focus_idx = target
		}
	}
}

@(private)
tree_drag :: proc(ui: ^UI, tree_ctx: ^Tree_Ctx) {
	memory := tree_ctx.memory
	state := tree_ctx.state
	pointer := ui.pointer

	if pointer.pressed[.Left] {
		memory.drag = 0
		memory.dragging = false
		for row in tree_ctx.rows {
			if ui.active == row.id {
				memory.drag = row.key
				memory.drag_from = pointer_pos(ui)
			}
		}
	}
	if memory.drag == 0 do return

	if !memory.dragging &&
	   pointer.down[.Left] &&
	   vlen(pointer_pos(ui) - memory.drag_from) >= TREE_DRAG_THRESHOLD {
		memory.dragging = true
		ui.dirty = true
	}
	if !memory.dragging {
		if !pointer.down[.Left] do memory.drag = 0

		return
	}

	over: u64
	for row in tree_ctx.rows {
		if row.node < 0 do continue

		previous := prev_get(ui, row.id) or_continue
		if rect_contains(previous.rect, pointer_pos(ui)) do over = row.key
	}

	if over != memory.over {
		memory.over = over
		memory.over_since = ui.time
		ui.dirty = true
	}

	over_idx := tree_row_of(tree_ctx, over)
	if over_idx >= 0 && pointer.down[.Left] {
		row := tree_ctx.rows[over_idx]
		if row.branch && !row.expanded && tree_drop_ok(tree_ctx, over) {
			due := memory.over_since + TREE_SPRING_DELAY
			if ui.time >= due {
				tree_expand(ui, tree_ctx, over, false)
				append(&memory.sprung, over)
			} else {
				wake(ui, due)
			}
		}
	}

	if !pointer.down[.Left] {
		if over != 0 && over != memory.drag && tree_drop_ok(tree_ctx, over) {
			state.drop = {
				key  = memory.drag,
				onto = over,
			}
		}

		for sprung in memory.sprung {
			tree_set_expanded(state, sprung, false)
		}

		clear(&memory.sprung)
		memory.drag = 0
		memory.dragging = false
		memory.over = 0
		ui.dirty = true
	}
}

@(private)
tree_end :: proc(ui: ^UI, state: ^Tree_State, options: Tree, loc: runtime.Source_Code_Location) {
	tree_ctx := &ui.trees[len(ui.trees) - 1]
	pop(&ui.groups)

	if tree_ctx.memory.deep != 0 && ui.frame > tree_ctx.memory.deep_frame {
		tree_ctx.memory.deep = 0
	}

	counts := make([]i32, len(tree_ctx.rows) + 1, ui.temp)
	places := make([]i32, len(tree_ctx.rows), ui.temp)
	for row, row_idx in tree_ctx.rows {
		parent_slot := row.parent + 1
		counts[parent_slot] += 1
		places[row_idx] = counts[parent_slot]
	}

	for row, row_idx in tree_ctx.rows {
		if row.node < 0 do continue

		place := &node_a11y_mut(ui, &ui.nodes[row.node]).place
		place.pos = places[row_idx]
		parent_slot := row.parent + 1
		place.set_size = counts[parent_slot]
	}

	if tree_ctx.click >= 0 do tree_click(ui, tree_ctx)
	if options.drag do tree_drag(ui, tree_ctx)

	focus_idx := -1
	for row, row_idx in tree_ctx.rows {
		if row.id == ui.focus do focus_idx = row_idx
	}

	if focus_idx >= 0 {
		state.cursor = tree_ctx.rows[focus_idx].key
		tree_keys(ui, tree_ctx, focus_idx)
	}

	node_set_height(
		ui,
		&ui.nodes[tree_ctx.content],
		fixed(f32(len(tree_ctx.rows)) * tree_ctx.style.row_height),
	)
	leave(ui)
	scroll_finish(ui)
	ui.last_id = tree_ctx.id
	pop(&ui.trees)
}

@(private)
tree_style :: proc(listbox: Listbox_Style, arrow, drop: Color) -> Tree_Style {
	row := listbox.option
	row.padding = {4, 0, 8, 0}
	row.gap = 4

	return {
		surface = listbox.surface,
		row = row,
		row_height = 28,
		indent = 16,
		arrow = arrow,
		arrow_size = 14,
		arrow_box = 20,
		drop = with_alpha(drop, 60),
	}
}
