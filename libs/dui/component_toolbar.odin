package dui

import "base:runtime"

TOOLBAR_TAG :: 0x7001

Toolbar :: struct {
	label:    string,
	vertical: bool,
	// The window's toolbar: on macOS its items go in a native toolbar in the title bar, which
	// View > Show Toolbar and Customize Toolbar act on.
	window:   bool,
	width:    Size,
	key:      u64,
}

Toolbar_Item :: struct {
	icon:     Icon,
	disabled: bool,
	key:      u64,
}

@(private)
Toolbar_State :: struct {
	last:   Id,
	widths: [dynamic]Toolbar_Width,
	count:  int,
	fixed:  f32,
	picked: int,
}

// An item's width as last built, and the hash of the label it had.
@(private)
Toolbar_Width :: struct {
	width: f32,
	label: u64,
}

@(private)
Overflow_Item :: struct {
	label:    string,
	value:    ^bool,
	disabled: bool,
	index:    int,
}

@(private)
Toolbar_Open :: struct {
	id:       Id,
	group:    Id,
	node:     i32,
	state:    ^Toolbar_State,
	options:  Toolbar,
	parent:   ^Toolbar_Open,
	index:    int,
	running:  f32,
	limit:    f32,
	gap:      f32,
	spilled:  bool,
	picked:   int,
	items:    [dynamic]Id,
	overflow: [dynamic]Overflow_Item,
}

@(private)
toolbar_destroy :: proc(ui: ^UI, data: rawptr) {
	toolbar_state := (^Toolbar_State)(data)
	delete(toolbar_state.widths)
}

@(private)
toolbar_end :: proc(ui: ^UI, options: Toolbar, loc: runtime.Source_Code_Location) {
	open := ui.toolbar
	state := open.state

	more_id: Id
	native := open.parent == nil && toolbar_native(ui, options)
	if native {
		for item in open.overflow {
			append(
				&ui.app_menu.toolbar_next,
				Native_Toolbar_Item {
					label = item.label,
					disabled = item.disabled,
					index = item.index,
				},
			)
		}
	} else if open.parent == nil && len(open.overflow) > 0 {
		more := button(ui, "»", {variant = .Ghost, size = .Small, label = "»"}, loc)
		more_id = more.id
		if menu(ui, more, {key = u64(open.id)}) {
			for item in open.overflow {
				if item.value != nil {
					menu_check(
						ui,
						item.label,
						item.value,
						{disabled = item.disabled, key = u64(item.index)},
					)
				} else if menu_item(
					ui,
					item.label,
					{disabled = item.disabled, key = u64(item.index)},
				) {
					state.picked = item.index
					ui.dirty = true
				}
			}
		}
	}

	if open.parent == nil {
		roving_end(
			ui,
			open.group,
			{
				horizontal = !options.vertical,
				vertical = options.vertical,
				loop = true,
				home_end = true,
			},
		)

		inside := false
		kept := false
		for entry in ui.focus_order {
			if entry.group != open.group do continue

			inside ||= entry.id == ui.focus
			kept ||= entry.id == state.last
		}

		if inside {
			state.last = ui.focus
		} else if kept {
			mark_stop(ui, state.last)
		} else {
			state.last = 0
		}
	}

	fixed: f32
	for child_idx := ui.nodes[open.node].first;
	    child_idx >= 0;
	    child_idx = ui.nodes[child_idx].next {
		child_id := ui.nodes[child_idx].id
		if child_id == more_id || !in_flow(&ui.nodes[child_idx]) do continue

		is_item := false
		for item in open.items {
			is_item ||= item == child_id
		}

		if !is_item {
			child_width := prev_get(ui, child_id).rect.w
			append(&ui.toolbar_reads, Width_Read{child_id, child_width})
			fixed += child_width + open.gap
		}
	}

	// A nested toolbar's items are measured into its root's state.
	if open.parent == nil {
		// What fits was worked out from these as they were.
		_, built := prev_get(ui, open.id)
		changed := state.count != open.index || abs(state.fixed - fixed) > 0.01
		if built && changed do ui.dirty = true
		state.fixed = fixed
		state.count = open.index
		invariant(state.count <= len(state.widths), "dui: toolbar has items it never measured")
	}

	leave(ui)
	ui.toolbar = open.parent
}

@(require_results, deferred_in = toolbar_end)
toolbar :: proc(ui: ^UI, options: Toolbar = {}, loc := #caller_location) -> bool {
	id := make_id(ui, loc, options.key)
	state, fresh := get_state(ui, sub_id(id, TOOLBAR_TAG), Toolbar_State, toolbar_destroy)
	if fresh do state.widths = make([dynamic]Toolbar_Width, ui.allocator)
	style := &ui.styles.button

	open := new(Toolbar_Open, ui.temp)
	open^ = {
		id       = id,
		state    = state,
		options  = options,
		parent   = ui.toolbar,
		gap      = 4,
		limit    = max(f32),
		items    = make([dynamic]Id, 0, 16, ui.temp),
		overflow = make([dynamic]Overflow_Item, 0, 8, ui.temp),
	}

	box_dir: Dir = .Row
	if options.vertical do box_dir = .Column

	box := Box {
		dir   = box_dir,
		gap   = open.gap,
		align = .Center,
		role  = .Toolbar,
		label = options.label,
		width = options.width,
	}

	if ui.toolbar == nil && toolbar_native(ui, options) {
		box.width = fixed(0)
		box.height = fixed(0)
		box.hidden = true
		open.limit = -1
		if ui.app_menu.toolbar_picked > 0 {
			open.picked = ui.app_menu.toolbar_picked
			ui.app_menu.toolbar_picked = 0
		}
	} else if ui.toolbar == nil {
		box.padding = all(4)
		box.radius = style.radius + 2
		box.border = ui.styles.field.border
		box.border_width = 1
		if box.width == {} && !options.vertical {
			box.width = grow()
		}
	} else {
		box.role = .Group
	}

	previous, ok := prev_get(ui, id)
	if ui.toolbar == nil && !options.vertical && open.limit >= 0 {
		append(&ui.rect_reads, Rect_Read{id, previous.rect})
	}
	if ok && ui.toolbar == nil && !options.vertical && open.limit >= 0 {
		right := min(previous.rect.x + previous.rect.w, previous.clip.x + previous.clip.w)
		available := right - previous.rect.x - box.padding.left - box.padding.right - state.fixed

		total: f32
		for item_idx in 0 ..< state.count {
			total += state.widths[item_idx].width + open.gap
		}

		if total - open.gap > available {
			// The last item's gap is in total already.
			open.limit = available - small_button_width(ui, "»")
		}
	}

	// The overflow menu's pick of the last frame: an item gone or no longer spilled drops it.
	if state.picked > 0 {
		open.picked = state.picked
		state.picked = 0
	}

	open.node = enter_node(ui, id, box)
	if ui.toolbar == nil {
		open.group = id
		roving_begin(ui, id)
	} else {
		// Its items count as the root's, so its box counts as none of the root's fixed width.
		append(&ui.toolbar.items, id)
		open.group = ui.toolbar.group
		open.index = ui.toolbar.index
		open.running = ui.toolbar.running
		open.limit = ui.toolbar.limit
		open.spilled = ui.toolbar.spilled
	}

	ui.toolbar = open
	return true
}

@(private)
toolbar_native :: proc(ui: ^UI, options: Toolbar) -> bool {
	return options.window && ui.app_menu.native_toolbar
}

@(private)
toolbar_fits :: proc(ui: ^UI, id: Id, label: string) -> (int, bool) {
	open := ui.toolbar
	if open == nil do return -1, true

	index := open.index
	open.index += 1
	state := open.state
	if open.parent != nil {
		state = toolbar_root(open).state
	}

	if index >= len(state.widths) do resize(&state.widths, index + 1)
	known := state.widths[index]
	label_hash := hash_string(label)
	width := known.width
	previous, ok := prev_get(ui, id)
	if ok && previous.rect.w > 0 {
		width = previous.rect.w
	} else if width == 0 || known.label != label_hash {
		width = small_button_width(ui, label)
	}

	// What fits was worked out from the width it had.
	if abs(known.width - width) > 0.01 do ui.dirty = true
	state.widths[index] = {width, label_hash}
	append(&ui.toolbar_reads, Width_Read{id, width})

	open.running += width + open.gap
	if open.running > open.limit {
		open.spilled = true
	}

	toolbar_sync(open)
	append(&open.items, id)

	return index, !open.spilled
}

@(private)
small_button_width :: proc(ui: ^UI, label: string) -> f32 {
	style := &ui.styles.button
	return measure_text(ui, label, style.text) + style.sizes[.Small].padding * 2
}

@(private)
toolbar_root :: proc(open: ^Toolbar_Open) -> ^Toolbar_Open {
	root := open
	for root.parent != nil {
		root = root.parent
	}

	return root
}

@(private)
toolbar_sync :: proc(open: ^Toolbar_Open) {
	for parent := open.parent; parent != nil; parent = parent.parent {
		parent.index = open.index
		parent.running = open.running
		parent.spilled = open.spilled
	}
}

@(private)
toolbar_spill :: proc(ui: ^UI, item: Overflow_Item) {
	root := toolbar_root(ui.toolbar)
	spilled := item
	spilled.label = tclone(ui, item.label)
	append(&root.overflow, spilled)
}

@(private)
toolbar_picked :: proc(ui: ^UI, index: int) -> bool {
	root := toolbar_root(ui.toolbar)
	if root.picked == index + 1 {
		root.picked = 0
		return true
	}

	return false
}

toolbar_button :: proc(
	ui: ^UI,
	label: string,
	options: Toolbar_Item = {},
	loc := #caller_location,
) -> bool {
	id := make_id(ui, loc, options.key)
	index, fits := toolbar_fits(ui, id, label)
	if !fits {
		toolbar_spill(ui, {label = label, disabled = options.disabled, index = index + 1})
		return toolbar_picked(ui, index)
	}

	button_options := Button {
		variant  = .Ghost,
		size     = .Small,
		icon     = options.icon,
		disabled = options.disabled,
		key      = options.key,
	}
	return button_id(ui, id, label, button_options).clicked
}

toolbar_toggle :: proc(
	ui: ^UI,
	label: string,
	value: ^bool,
	options: Toolbar_Item = {},
	loc := #caller_location,
) -> bool {
	id := make_id(ui, loc, options.key)
	index, fits := toolbar_fits(ui, id, label)
	if !fits {
		before := value^
		toolbar_spill(
			ui,
			{label = label, value = value, disabled = options.disabled, index = index + 1},
		)
		if toolbar_picked(ui, index) && !options.disabled {
			value^ = !value^
			ui.dirty = true
		}
		return before != value^
	}

	button_options := Button {
		variant  = .Ghost,
		size     = .Small,
		icon     = options.icon,
		disabled = options.disabled,
		selected = value^,
		key      = options.key,
	}
	if button_id(ui, id, label, button_options).clicked && !options.disabled {
		value^ = !value^
		ui.dirty = true
		return true
	}

	return false
}

toolbar_separator :: proc(ui: ^UI, loc := #caller_location) {
	open := ui.toolbar
	vertical := open != nil && toolbar_root(open).options.vertical
	separator_width := fixed(1)
	separator_height := fixed(16)
	if vertical {
		separator_width = fixed(16)
		separator_height = fixed(1)
	}

	box := Box {
		width  = separator_width,
		height = separator_height,
		fill   = ui.styles.divider.color,
	}
	add_node(ui, make_id(ui, loc), .Box, box, {.Hidden_A11y})
}

@(private)
measure_text :: proc(ui: ^UI, content: string, style: Text_Style) -> f32 {
	return layout_text(ui, content, merge_style(ui.styles.text, style), 0, ui.temp).width
}
