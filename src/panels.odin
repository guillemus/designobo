package designobo

import "app:db"
import "app:look"
import "app:platform"
import "app:render"
import "app:theme"
import "core:math"
import "core:mem/virtual"
import "core:strconv"
import "core:strings"
import "libs:dui"

// The editor's chrome, floating over the canvas: the top bar with the window's buttons, the
// project and Focus/Full; the sidebar with its Pages and Layers tabs and the export card under it;
// the tool rail beside the sidebar; the inspector on the right; the zoom in the bottom-right
// corner. Hiding the sidebar moves the rail to the window's edge, and Focus leaves the top bar and
// the zoom.

PANEL_W :: f32(280)
TITLE_H :: 2 * TRAFFIC_LIGHTS_Y
INSET :: (TITLE_H - ROW_H) / 2
ROW_H :: f32(28)

@(private = "file")
HEAD_H :: f32(48)

@(private = "file")
EXPORT_H :: f32(82)

@(private = "file")
RAIL_W :: f32(40)

@(private = "file")
RAIL_H :: f32(107)

@(private = "file")
TOGGLE_W :: f32(100)

@(private = "file")
PAGE_ROW_H :: ROW_H

@(private = "file")
PAGE_LIFT :: 0.125

@(private = "file")
PAGE_SETTLE :: 0.25

@(private = "file")
LAYER_ROW_STEP :: f32(30)

@(private = "file")
FRAME_ROW_STEP :: f32(30)

@(private = "file")
LIST_PAD :: f32(8)

LAYER_SELECTED :: Color{0x0d, 0x99, 0xff, 41}

Layer_Row :: struct {
	id, name, icon: string,
	depth:          int,
	has_children:   bool,
}

Row_Ref :: struct {
	frame:  int,
	slot:   int,
	node:   int,
	depth:  int,
	y:      f32,
	// placed is a frame row's frame placed by another frame.
	placed: bool,
}

Rows_Key :: struct {
	generation, expanded: u64,
	frames:               int,
	data:                 rawptr,
}

Sidebar_Tab :: enum u8 {
	Pages,
	Layers,
	Rules,
}

Panels :: struct {
	rows:                [dynamic]Row_Ref,
	rows_height:         f32,
	rows_key:            Rows_Key,
	expanded_version:    u64,
	expanded:            map[string]bool,
	expanded_arena:      virtual.Arena,
	selection_seen:      string,
	selection_seen_mem:  Swap,
	tab:                 Sidebar_Tab,
	renaming:            bool, // the project name in the top bar is a field
	page_press:          i64,
	export_scale:        int,
	rename_field:        strings.Builder,
	rename_started:      bool,
	page_renaming:       i64,
	page_field:          strings.Builder,
	page_rename_started: bool,
}

panels: Panels

sidebar_shown :: proc() -> bool {
	return !app.focus && !app.sidebar_hidden
}

inspector_shown :: proc() -> bool {
	return !app.focus
}

hairline :: proc() -> f32 {
	return 1 / look.pixel_ratio()
}

sidebar_rect :: proc() -> Rect {
	return {INSET, TITLE_H, PANEL_W, max(platform.state.h - TITLE_H - EXPORT_H - 2 * INSET, 120)}
}

inspector_rect :: proc() -> Rect {
	return {
		platform.state.w - INSET - PANEL_W,
		TITLE_H,
		PANEL_W,
		max(platform.state.h - TITLE_H - ROW_H - 2 * INSET, 120),
	}
}

rail_rect :: proc() -> Rect {
	x := INSET
	if sidebar_shown() {
		x = INSET + PANEL_W + INSET
	}
	return {x, math.round((platform.state.h - RAIL_H) / 2), RAIL_W, RAIL_H}
}

canvas_rect :: proc() -> Rect {
	left: f32 = 0
	right := platform.state.w
	if !app.focus {
		rail := rail_rect()
		left = rail.x + rail.w
		right = inspector_rect().x
	}
	return {left, TITLE_H, max(right - left, 1), max(platform.state.h - TITLE_H, 1)}
}

editor_chrome :: proc() {
	empty_canvas()
	video_controls()

	top_bar()
	view_toggle()

	if sidebar_shown() {
		left_panel()
		export_card()
	}

	tool_rail()

	if inspector_shown() do right_panel()

	zoom_control()
}

toggle_sidebar :: proc() {
	if app.focus {
		set_focus(false)
		set_sidebar_hidden(false)
		return
	}

	set_sidebar_hidden(!app.sidebar_hidden)
}

set_sidebar_hidden :: proc(hidden: bool) {
	app.sidebar_hidden = hidden

	pref_value := ""
	if hidden do pref_value = "1"
	db_saved(db.pref_set("sidebar_hidden", pref_value), "Can't save the sidebar")
}

// --- The top bar: the window's buttons, the logo, the sidebar toggle and the project.

home_button :: proc(size: f32) {
	ui := dui_host.ui
	id := dui.make_id(ui, #location())
	result := dui.interact(ui, id)
	if dk_press(result) do open_dashboard()

	box := dui.Box {
		width     = dui.fixed(size),
		height    = dui.fixed(size),
		clickable = true,
		cursor    = .Pointer,
		role      = .Button,
		label     = "All projects",
	}
	dui.enter_node(ui, id, box)
	dk_icon(.Logo, theme.WHITE, size)
	dui.leave(ui)
	dk_tooltip("All projects", id)
}

top_bar :: proc() {
	ui := dui_host.ui
	dui.window_drag_area(ui, {0, 0, platform.state.w, TITLE_H})

	bar := dui.Box {
		dir = .Row,
		position = .Absolute,
		height = dui.fixed(TITLE_H),
		padding = {left = logo_x()},
		align = .Center,
	}
	if dui.row(ui, bar) {
		home_button(LOGO_SIZE)
		dui.gap(dui_host.ui, 8, 0)

		icon := look.Icon.Panel_Close
		tooltip := shortcut_tip("Hide sidebar", .Sidebar)
		if !sidebar_shown() {
			icon = .Panel_Open
			tooltip = shortcut_tip("Show sidebar", .Sidebar)
		}
		if dk_icon_button(icon, tooltip, size = ROW_H) {
			toggle_sidebar()
		}

		dui.gap(dui_host.ui, 4, 0)
		project_name(360)
	}
}

// Focus/Full, at the top bar's right end.
view_toggle :: proc() {
	ui := dui_host.ui
	toggle_x := platform.state.w - INSET - TOGGLE_W
	toggle_y := (TITLE_H - ROW_H) / 2
	track := dui.Box {
		dir          = .Row,
		position     = .Absolute,
		offset       = {toggle_x, toggle_y},
		width        = dui.fixed(TOGGLE_W),
		height       = dui.fixed(ROW_H),
		padding      = dui.all(2),
		align        = .Center,
		radius       = theme.RADIUS_MD,
		fill         = theme.SURFACE,
		border       = theme.LINE,
		border_width = hairline(),
	}
	if dui.row(ui, track) {
		for mode, i in ([2]string{"Focus", "Full"}) {
			is_focus_mode := i == 0
			id := dui.make_id(ui, #location(), u64(i))
			result := dui.interact(ui, id)
			if dk_press(result) do set_focus(is_focus_mode)

			active := app.focus == is_focus_mode
			segment := dui.Box {
				width     = dui.fixed(48),
				height    = dui.grow(),
				radius    = theme.RADIUS_SM,
				align     = .Center,
				justify   = .Center,
				clickable = true,
				cursor    = .Pointer,
				role      = .Button,
				label     = mode,
			}
			if active do segment.fill = theme.SELECTED

			tone := look.Tone.Muted
			weight := look.Weight.Medium
			if active {
				tone = .Ink
				weight = .Semibold
			} else if result.hovered {
				tone = .Secondary
			}
			dui.enter_node(ui, id, segment)
			_ = dk_label(mode, {variant = .Label, weight = weight, tone = tone})
			dui.leave(ui)

			tooltip := shortcut_tip("Show the panels", .Focus)
			if is_focus_mode do tooltip = shortcut_tip("Hide the panels", .Focus)
			dk_tooltip(tooltip, id)
		}
	}
}

set_focus :: proc(on: bool) {
	app.focus = on

	pref_value := ""
	if on do pref_value = "1"
	db_saved(db.pref_set("focus", pref_value), "Can't save focus mode")
}

// The project's name, a button that opens the project's menu, and turns into a field in place
// to rename it.
project_name :: proc(max_w: f32) {
	ui := dui_host.ui
	name := app.project.name
	if name == "" do name = "Untitled project"

	if panels.renaming {
		if !panels.rename_started {
			strings.builder_reset(&panels.rename_field)
			strings.write_string(&panels.rename_field, app.project.name)
		}

		style := look.resolve({variant = .Compact, weight = .Semibold})
		width := max(
			look.measure(app.project.name, {variant = .Compact, weight = .Semibold}) + 40,
			160,
		)
		holder := dui.Box {
			text = {
				font = dui_font(style.weight),
				size = style.size,
				line_height = style.line,
				color = style.color,
			},
		}
		cancel := dui.key_pressed(ui, .Escape)
		// autofocus won't take focus from the canvas, so ask for it until the field has it.
		field_id := dui.make_id(ui, #location())
		if !panels.rename_started do dui.focus(ui, field_id, prevent_scroll = true)

		result: dui.Result
		if dui.column(ui, holder) {
			field := dui.Field {
				id    = field_id,
				width = dui.fixed(width),
				style = dk_field_style(ROW_H, 8, theme.SURFACE_RAISED),
				label = "Project name",
			}
			result = dui.field(ui, &panels.rename_field, field)
		}

		blurred := panels.rename_started && !result.focused
		if result.focused do panels.rename_started = true
		if result.submitted || blurred || cancel {
			typed_name := strings.trim_space(strings.to_string(panels.rename_field))
			if !cancel && typed_name != "" && typed_name != app.project.name {
				if db_saved(
					db.project_rename(app.project.id, typed_name),
					"Can't rename the project",
				) {
					app.project.name = swap_clone(&app.project_name, typed_name)
				}
			}

			panels.renaming = false
			panels.rename_started = false
		}
		return
	}

	id := dui.make_id(ui, #location())
	project_menu := dui.sub_id(id, 1)
	menu_open := dui.menu_open(ui, project_menu)
	result := dui.interact(ui, id)

	hot := result.hovered || menu_open
	button := dui.Box {
		dir       = .Row,
		width     = dui.fit(0, max_w),
		height    = dui.fixed(ROW_H),
		padding   = dui.pad(8, 0),
		gap       = 4,
		radius    = theme.RADIUS_MD,
		align     = .Center,
		clickable = true,
		cursor    = .Pointer,
		role      = .Button,
		label     = "Project options",
	}
	if hot do button.fill = theme.SURFACE_RAISED
	dui.enter_node(ui, id, button)
	_ = dk_label(name, {variant = .Compact, weight = .Semibold})

	chevron_ink := theme.MUTED
	if hot do chevron_ink = theme.INK

	dk_icon(.Chevron_Down, chevron_ink, 14)
	dui.leave(ui)

	if dk_press(result) do dui.toggle_menu(ui, project_menu)
	if dui.menu(ui, {}, {id = project_menu, anchor = id, width = 240}) {
		if dui.menu_item(dui_host.ui, "Rename project", {icon_svg = look.ICON_SVG[.Pencil]}) {
			panels.renaming = true
		}

		if dui.menu_item(dui_host.ui, "Duplicate project", {icon_svg = look.ICON_SVG[.Copy]}) {
			duplicate_project(app.project.id)
			toast("Duplicated: it's on the projects page")
		}

		dui.menu_separator(dui_host.ui)
		if dui.menu_item(
			dui_host.ui,
			"Delete project",
			{icon_svg = look.ICON_SVG[.Trash], danger = true},
		) {
			open_dialog(.Delete, app.project.id, app.project.name)
		}
	}
}

left_panel :: proc() {
	ui := dui_host.ui
	panel := floating_box(sidebar_rect())
	panel.dir = .Column
	panel.block_pointer = true
	if page_dragging() do panel.cursor = .Grabbing
	dui.enter_node(ui, dui.make_id(ui, #location()), panel)
	sidebar_head()

	// Rules opens a modal; the sidebar keeps showing Pages or Layers under it.
	#partial switch panels.tab {
	case .Layers:
		if len(app.frames) == 0 {
			if dui.column(
				ui,
				{width = dui.grow(), height = dui.grow(), padding = dui.all(LIST_PAD)},
			) {
				if dui.column(
					ui,
					{height = dui.fixed(ROW_H), padding = dui.pad(8, 0), align = .Center},
				) {
					_ = dk_label("No layers yet", {variant = .Compact, tone = .Muted})
				}
			}
		} else {
			layers_list()
		}
	case .Pages:
		pages_list()
	}
	dui.leave(ui)
	page_ghost()
}

@(private = "file")
sidebar_head :: proc() {
	ui := dui_host.ui
	head := dui.Box {
		dir = .Row,
		width = dui.grow(),
		height = dui.fixed(HEAD_H),
		padding = dui.pad(8, 0),
		gap = 2,
		align = .Center,
		border = theme.LINE_SUBTLE,
		border_sides = {bottom = hairline()},
	}
	if dui.row(ui, head) {
		for tab in Sidebar_Tab {
			sidebar_tab(tab)
		}
		_ = dui.leaf(ui, {width = dui.grow()})

		if panels.tab == .Pages do new_page_button()
	}
}

@(private = "file")
sidebar_tab :: proc(tab: Sidebar_Tab) {
	ui := dui_host.ui
	name: string
	switch tab {
	case .Pages:
		name = "Pages"
	case .Layers:
		name = "Layers"
	case .Rules:
		name = "Rules"
	}

	id := dui.make_id(ui, #location(), u64(tab))
	result := dui.interact(ui, id)
	if dk_press(result) {
		if tab == .Rules {
			rules_open(rules.tab)
		} else {
			panels.tab = tab
		}
	}

	active := panels.tab == tab && !rules.editing
	if tab == .Rules do active = rules.editing
	box := dui.Box {
		height    = dui.fixed(ROW_H),
		padding   = dui.pad(10, 0),
		align     = .Center,
		justify   = .Center,
		radius    = theme.RADIUS_MD,
		clickable = true,
		cursor    = .Pointer,
		role      = .Tab,
		label     = name,
	}
	tone := look.Tone.Muted
	if active {
		box.fill = theme.SELECTED
		tone = .Ink
	} else if result.hovered {
		tone = .Secondary
	}
	dui.enter_node(ui, id, box)
	_ = dk_label(name, {variant = .Compact, weight = .Semibold, tone = tone})
	dui.leave(ui)
}

@(private = "file")
new_page_button :: proc() {
	if dk_icon_button(.Plus, "New page", size = ROW_H) {
		new_page_name := tprintf("Page %d", len(app.pages) + 1)
		new_page_id, _ := db.page_create(app.project.id, new_page_name)
		reload_pages(app.project.id)
		open_page(new_page_id)
	}
}

EXPORT_SCALES :: [3]int{1, 2, 3}

export_card :: proc() {
	ui := dui_host.ui
	if panels.export_scale == 0 do panels.export_scale = 2

	summary := export_summary()
	what := "Page"
	if summary.selected do what = "Selection"
	noun := "frame"
	if summary.components do noun = "component"
	if summary.layers do noun = "layer"
	if summary.count != 1 do noun = tprintf("%ss", noun)

	sidebar := sidebar_rect()
	card := floating_box({INSET, sidebar.y + sidebar.h + INSET, PANEL_W, EXPORT_H})
	card.dir = .Column
	card.padding = dui.all(12)
	card.gap = 10
	card.block_pointer = true
	dui.enter_node(ui, dui.make_id(ui, #location()), card)
	if dui.row(ui, {width = dui.grow(), height = dui.fixed(20), align = .Center}) {
		_ = dk_label(
			"Export",
			{variant = .Label, weight = .Semibold, tone = .Secondary, width = dui.grow()},
		)
		_ = dk_label(
			tprintf("%s · %d %s", what, summary.count, noun),
			{variant = .Label, tone = .Muted},
		)
	}

	format_bar := dui.make_id(ui, #location())
	dui.enter_node(ui, format_bar, {dir = .Row, width = dui.grow(), gap = 8, align = .Center})
	format_pressed := export_select("PNG", "Format")
	scale_pressed := export_select(tprintf("%dx", panels.export_scale), "Scale", 1)
	format_menu := dui.sub_id(format_bar, 1)
	scale_menu := dui.sub_id(format_bar, 2)
	if format_pressed {
		dui.close_menu(ui, scale_menu)
		dui.toggle_menu(ui, format_menu)
	}
	if scale_pressed {
		dui.close_menu(ui, format_menu)
		dui.toggle_menu(ui, scale_menu)
	}
	if dui.menu(ui, {}, {id = format_menu, anchor = format_bar, width = 120}) {
		_ = dui.menu_item(ui, "PNG", {checked = true})
	}

	if dui.menu(ui, {}, {id = scale_menu, anchor = format_bar, width = 120}) {
		for scale in EXPORT_SCALES {
			if dui.menu_item(
				ui,
				tprintf("%dx", scale),
				{checked = scale == panels.export_scale, key = u64(scale)},
			) {
				panels.export_scale = scale
			}
		}
	}

	busy := export_running()
	enabled := summary.count > 0 && !busy
	button_text := "Export"
	if busy do button_text = "Exporting…"

	id := dui.make_id(ui, #location())
	result := dui.interact(ui, id)
	button := dui.Box {
		dir       = .Row,
		width     = dui.grow(),
		height    = dui.fixed(ROW_H),
		gap       = 6,
		align     = .Center,
		justify   = .Center,
		radius    = theme.RADIUS_MD,
		fill      = theme.SURFACE_RAISED,
		clickable = enabled,
		cursor    = .Pointer,
		role      = .Button,
		label     = "Export",
	}
	foreground := theme.FAINT
	if enabled {
		foreground = theme.CANVAS
		button.fill = theme.INK
		if result.hovered {
			button.fill = theme.WHITE
		}
		if result.clicked {
			items, _ := export_items()
			export_start(items[:], panels.export_scale)
		}
	}
	dui.enter_node(ui, id, button)
	dk_icon(.Download, foreground, 14)
	_ = dk_label(button_text, {variant = .Compact, weight = .Semibold, color = foreground})
	dui.leave(ui)

	dui.leave(ui)
	dui.leave(ui)
}

@(private = "file")
export_select :: proc(text, label: string, key := 0) -> bool {
	ui := dui_host.ui
	id := dui.make_id(ui, #location(), u64(key))
	result := dui.interact(ui, id)
	box := dui.Box {
		dir = .Row,
		height = dui.fixed(ROW_H),
		padding = {left = 8, right = 6},
		gap = 4,
		align = .Center,
		radius = theme.RADIUS_MD,
		fill = theme.SURFACE_RAISED,
		clickable = true,
		cursor = .Pointer,
		role = .Button,
		label = label,
	}
	if result.hovered do box.fill = theme.SURFACE_PRESSED
	dui.enter_node(ui, id, box)
	_ = dk_label(text, {variant = .Label, weight = .Medium, tone = .Secondary})
	dk_icon(.Chevron_Down, theme.MUTED, 14)
	dui.leave(ui)
	return dk_press(result)
}

@(private = "file")
move_page :: proc(project, page: i64, to: int) -> (err: db.Error) {
	db.begin() or_return
	defer if err != nil do db.rollback()

	db.page_move(project, page, to) or_return
	db.project_touch(project) or_return
	return db.commit()
}

pages_list :: proc() {
	ui := dui_host.ui
	if dui.scroll(ui, {width = dui.grow(), height = dui.grow()}, keys = .None) {
		list := dui.Box {
			width   = dui.grow(),
			height  = dui.grow(),
			padding = dui.all(LIST_PAD),
			gap     = 2,
		}
		order: dui.Reorder
		if dui.reorder(ui, &order, list) {
			for listed_page, index in app.pages {
				page_item(listed_page, index)
			}
		}
		if order.moved {
			db_saved(
				move_page(app.project.id, app.pages[order.from].id, order.to),
				"Can't move the page",
			)
			reload_pages(app.project.id)
		}
	}
}

@(private = "file")
page_dragging :: proc() -> bool {
	_, dragging := dui.dragging(dui_host.ui, dui.Reorder_Drag)
	return dragging
}

@(private = "file")
page_item :: proc(listed_page: db.Page, index: int) {
	ui := dui_host.ui
	dui.scope(ui, int(listed_page.id))

	if panels.page_renaming == listed_page.id {
		if dui.reorder_item(ui, index, {width = dui.grow()}) {
			page_rename_field(listed_page)
		}
		return
	}

	dragging := page_dragging()
	cursor := dui.Cursor.Pointer
	if dragging do cursor = .Grabbing

	row := dui.Box {
		dir = .Row,
		width = dui.grow(),
		height = dui.fixed(PAGE_ROW_H),
		padding = {left = 8, right = 2},
		gap = 4,
		align = .Center,
		radius = theme.RADIUS_MD,
		clickable = true,
		cursor = cursor,
		role = .Group,
		label = listed_page.name,
		role_name = "page",
		transition = {
			duration = PAGE_SETTLE,
			ease = dui.Ease_Proc(page_settle_ease),
			properties = {.Position},
		},
	}
	if listed_page.id == app.page {
		row.fill = theme.SELECTED
	} else if !dragging {
		row.hover = {
			fill = theme.SURFACE_RAISED,
		}
	}
	row_idx: i32 = -1
	if dui.reorder_item(ui, index, row) {
		row_idx = page_row(listed_page, dragging)
	}

	ui.last_id = ui.nodes[row_idx].id
	ui.last_node = row_idx
	if dui.context_menu(ui, {id = dui.sub_id(ui.last_id, 2), width = 200}) {
		page_menu_items(listed_page)
	}
}

@(private = "file")
page_row :: proc(listed_page: db.Page, dragging: bool) -> i32 {
	ui := dui_host.ui
	row_idx := ui.stack[len(ui.stack) - 1]
	id := ui.nodes[row_idx].id
	result := dui.interact(ui, id)
	if result.pressed && ui.pointer.pressed[.Left] {
		if platform.state.clicks >= 2 && panels.page_press == listed_page.id {
			panels.page_renaming = listed_page.id
			panels.page_rename_started = false
		}
		panels.page_press = listed_page.id
	}
	if result.clicked && listed_page.id != app.page {
		open_page(listed_page.id)
	}
	options_menu := dui.sub_id(id, 1)
	context_menu := dui.sub_id(id, 2)
	menu_open := dui.menu_open(ui, options_menu) || dui.menu_open(ui, context_menu)
	hot := result.hovered && !dragging
	_ = dk_label(listed_page.name, {variant = .Compact, width = dui.grow()})

	if hot || menu_open {
		options_id := dui.make_id(ui, #location())
		options := dui.interact(ui, options_id)
		if dk_press(options) do dui.toggle_menu(ui, options_menu)

		options_box := dui.Box {
			width     = dui.fixed(24),
			height    = dui.fixed(24),
			radius    = 4,
			align     = .Center,
			justify   = .Center,
			clickable = true,
			cursor    = .Pointer,
			role      = .Button,
			label     = tprintf("Options %s", listed_page.name),
		}
		if options.hovered || menu_open {
			options_box.fill = theme.FILL_STRONG
		}
		dui.enter_node(ui, options_id, options_box)

		more_ink := theme.INK_SECONDARY
		if options.hovered do more_ink = theme.INK

		dk_icon(.More, more_ink)
		dui.leave(ui)
		if dui.menu(ui, {}, {id = options_menu, anchor = options_id, width = 200}) {
			page_menu_items(listed_page)
		}
	} else {
		dui.gap(dui_host.ui, 24, 0)
	}
	return row_idx
}

@(private = "file")
page_frame_ids :: proc(page_id: i64) -> []i64 {
	ids := make([dynamic]i64, tick_alloc())
	if app.designs == nil do return ids[:]

	for frame in app.designs.frames {
		if frame.page == page_id do append(&ids, frame.id)
	}

	return ids[:]
}

// delete_page deletes a page and its frames, detached in the frames on other pages that place
// them. It can't be undone.
delete_page :: proc(page_id: i64) {
	end_text_edit()
	outside_refresh()

	gone := page_frame_ids(page_id)
	detaching: Detaching
	{
		context.allocator = design_alloc()
		if err := detach_users(app.designs, gone, &detaching); err != "" {
			toast(tprintf("Can't delete the page: %s", err))
			return
		}
	}

	if !db_saved(db.begin(), "Can't delete the page") do return

	save_err: string
	{
		context.allocator = design_alloc()
		save_err = move_detached_arrows(detaching)
		if save_err == "" do save_err = save_designs(app.designs, detached_frames(detaching), gone)
	}
	if save_err == "" {
		if err := db.page_delete(page_id); err != nil do save_err = cli_db_error(err)
	}
	if save_err == "" {
		if err := db.project_touch(app.project.id); err != nil do save_err = cli_db_error(err)
	}
	if save_err == "" {
		if err := db.commit(); err != nil do save_err = cli_db_error(err)
	}
	if save_err != "" {
		db.rollback()
		toast(tprintf("Can't delete the page: %s", save_err))
		load_project_designs(app.project.id)
		return
	}

	reload_pages(app.project.id)
	clear_history()
	load_project_designs(app.project.id)
	open_page(app.pages[0].id)
}

page_menu_items :: proc(listed_page: db.Page) {
	// ⌘C copies only the open page.
	shortcut := ""
	if listed_page.id == app.page do shortcut = "⌘C"

	copy_options := dui.Menu_Item {
		icon_svg = look.ICON_SVG[.Copy],
		shortcut = shortcut,
	}
	if dui.menu_item(dui_host.ui, "Copy reference", copy_options) {
		copy_page_reference(listed_page.id)
		show_copied_at(platform.state.mouse)
	}

	if dui.menu_item(dui_host.ui, "Rename page", {icon_svg = look.ICON_SVG[.Pencil]}) {
		panels.page_renaming = listed_page.id
		panels.page_rename_started = false
	}

	dui.menu_separator(dui_host.ui)
	if dui.menu_item(
		dui_host.ui,
		"Delete page",
		{icon_svg = look.ICON_SVG[.Trash], danger = true},
	) {
		if len(app.pages) <= 1 {
			toast("A project keeps at least one page")
		} else {
			users, users_err := users_of(app.designs, page_frame_ids(listed_page.id))
			if users_err != "" {
				toast(tprintf("Can't delete the page: %s", users_err))
			} else {
				open_dialog(.Delete_Page, listed_page.id, listed_page.name, len(users))
			}
		}
	}
}

@(private = "file")
page_rename_field :: proc(listed_page: db.Page) {
	ui := dui_host.ui
	if !panels.page_rename_started {
		strings.builder_reset(&panels.page_field)
		strings.write_string(&panels.page_field, listed_page.name)
	}

	style := look.resolve({variant = .Compact})
	holder := dui.Box {
		width = dui.grow(),
		text = {
			font = dui_font(style.weight),
			size = style.size,
			line_height = style.line,
			color = style.color,
		},
	}
	cancel := dui.key_pressed(ui, .Escape)
	field_id := dui.make_id(ui, #location())
	if !panels.page_rename_started do dui.focus(ui, field_id, prevent_scroll = true)

	result: dui.Result
	if dui.column(ui, holder) {
		field := dui.Field {
			id    = field_id,
			width = dui.grow(),
			style = dk_field_style(PAGE_ROW_H, 8, theme.SURFACE_RAISED),
			label = listed_page.name,
		}
		result = dui.field(ui, &panels.page_field, field)
	}

	blurred := panels.page_rename_started && !result.focused
	if result.focused {
		panels.page_rename_started = true
	}
	if !result.submitted && !blurred && !cancel {
		return
	}

	panels.page_renaming = 0
	panels.page_rename_started = false
	new_name := strings.trim_space(strings.to_string(panels.page_field))
	if cancel || new_name == "" do return

	if !db_saved(db.page_rename(listed_page.id, new_name), "Can't rename the page") do return
	for &stored_page in app.pages {
		if stored_page.id == listed_page.id {
			stored_page.name = strings.clone(new_name, swap_alloc(&app.pages_mem))
		}
	}
}

@(private = "file")
page_ghost :: proc() {
	ui := dui_host.ui
	drag, dragging := dui.dragging(ui, dui.Reorder_Drag)
	if !dragging || drag.index >= len(app.pages) {
		return
	}

	ghost := dui.Drag_Preview {
		lift = {shadow = {offset = {0, 10}, blur = 24, color = look.shade(theme.BLACK, 120)}},
		timing = {duration = PAGE_LIFT, ease = dui.Ease_Proc(page_lift_ease)},
		box = {
			dir = .Row,
			padding = {left = 8, right = 28},
			align = .Center,
			radius = theme.RADIUS_MD,
			fill = theme.SURFACE_RAISED,
			shadow = {offset = {0, 4}, blur = 10, color = look.shade(theme.BLACK, 50)},
		},
	}
	if dui.drag_preview(ui, ghost) {
		_ = dk_label(app.pages[drag.index].name, {variant = .Compact, width = dui.grow()})
	}
	set_cursor(.Grabbing)
}

@(private = "file")
page_settle_ease :: proc(progress: f32) -> f32 {
	return (1 - math.exp(-4 * progress)) / (1 - math.exp(f32(-4)))
}

@(private = "file")
page_lift_ease :: proc(progress: f32) -> f32 {
	return 1 - (1 - progress) * (1 - progress)
}

editor_menus :: proc() {
	ui := dui_host.ui
	// A context menu on the canvas, so macOS shows it as a native one.
	ui.last_id = canvas.id
	ui.last_node = canvas_node_idx
	menu := dui.Menu {
		id       = dui.id(ui, CANVAS_MENU),
		width    = 176,
		disabled = app.tool != .Move,
	}
	if dui.context_menu(ui, menu) {
		if dui.menu_item(
			ui,
			"Copy reference",
			{icon_svg = look.ICON_SVG[.Copy], shortcut = "⌘C"},
		) {
			copy_selection()
			show_copied_at(menu_point)
		}

		if menu_frame != 0 {
			if dui.menu_item(ui, "Make preview", {icon_svg = look.ICON_SVG[.Image]}) {
				make_preview()
			}
		}
	}
}

// Rows of every frame on the page, the ones holding the selection unfolded to it.
frame_has_children :: proc(frame: ^Design, key: string) -> bool {
	if frame.read == .Read {
		return len(frame.doc.root.children) > 0
	}

	slot := render.frame_slot(key)
	return render.frame_has_kids(slot)
}

frame_key_buf :: proc(buf: []u8, id: i64) -> string {
	digit_count := len(strconv.write_int(buf, id, 10))
	buf[digit_count] = '-'
	buf[digit_count + 1] = '0'
	return string(buf[:digit_count + 2])
}

layers_list :: proc() {
	ui := dui_host.ui
	selection_key := strings.join(app.selection[:], "\n", tick_alloc())
	if selection_key != panels.selection_seen {
		all_expanded := true
		for id in app.selection {
			all_expanded = expand_to(id) && all_expanded
		}

		if all_expanded {
			panels.selection_seen = swap_clone(&panels.selection_seen_mem, selection_key)
		}
	}

	rows_key := Rows_Key {
		generation = render.state.scene_gen,
		expanded   = panels.expanded_version,
		frames     = len(app.frames),
		data       = raw_data(app.frames),
	}
	if rows_key != panels.rows_key {
		panels.rows_key = rows_key
		build_layer_rows()
	}

	hovered_id := ""
	list := dui.Box {
		width   = dui.grow(),
		height  = dui.grow(),
		padding = dui.all(LIST_PAD),
	}
	if dui.scroll(ui, list, keys = .None) {
		_, scroll_y, view := dk_scroll_at()
		view_h := view.h
		if view_h == 0 do view_h = platform.state.h

		first_visible := 0
		search_end := len(panels.rows)
		for first_visible < search_end {
			middle := (first_visible + search_end) / 2
			if panels.rows[middle].y + LAYER_ROW_STEP < scroll_y {
				first_visible = middle + 1
			} else {
				search_end = middle
			}
		}

		rows_top := panels.rows_height
		if first_visible < len(panels.rows) {
			rows_top = panels.rows[first_visible].y
		}

		if rows_top > 0 {
			_ = dui.leaf(ui, {height = dui.fixed(rows_top)})
		}

		rows_bottom := rows_top
		for row_ref, i in panels.rows[first_visible:] {
			if row_ref.y > scroll_y + view_h {
				break
			}

			row, ok := layer_row_of(row_ref)
			if !ok {
				panels.rows_key = {}
				break
			}

			next_index := first_visible + i + 1
			next_y := panels.rows_height
			if next_index < len(panels.rows) {
				next_y = panels.rows[next_index].y
			}

			layer_row(row, next_y - row_ref.y, &hovered_id)
			rows_bottom = next_y
		}

		if panels.rows_height > rows_bottom {
			_ = dui.leaf(ui, {height = dui.fixed(panels.rows_height - rows_bottom)})
		}
	}

	if hovered_id != "" do render.set_highlight_ids(0, hovered_id)
}

build_layer_rows :: proc() {
	clear(&panels.rows)
	placed := designs_placed(app.designs)

	y: f32 = 0
	key_buffer: [32]u8

	walk :: proc(frame_idx, slot, parent, depth: int, y: ^f32) {
		drawn_frame := &render.state.frames[slot]
		#reverse for child in render.children_of(drawn_frame, parent) {
			child_ref := Row_Ref {
				frame = frame_idx,
				slot  = slot,
				node  = child,
				depth = depth,
				y     = y^,
			}
			append(&panels.rows, child_ref)
			y^ += LAYER_ROW_STEP

			child_node := &drawn_frame.nodes[child]
			has_children := child_node.end > u32(child) + 1
			if !has_children do continue

			child_id := render.str_get(drawn_frame, child_node.id)
			if panels.expanded[child_id] {
				walk(frame_idx, slot, child, depth + 1, y)
			}
		}
	}

	#reverse for frame, frame_idx in app.frames {
		frame_placed := false
		if placed != nil {
			frame_placed = placed[frame.id]
		}
		frame_ref := Row_Ref {
			frame  = frame_idx,
			slot   = -1,
			node   = -1,
			depth  = 0,
			y      = y,
			placed = frame_placed,
		}
		append(&panels.rows, frame_ref)
		y += FRAME_ROW_STEP

		frame_key := frame_key_buf(key_buffer[:], frame.id)
		if !panels.expanded[frame_key] do continue

		ref, ok := render.node_ref(frame_key)
		if !ok || ref.node != 0 {
			continue
		}

		walk(frame_idx, int(ref.frame), 0, 1, &y)
	}

	panels.rows_height = y
}

layer_row_of :: proc(ref: Row_Ref) -> (Layer_Row, bool) {
	if ref.frame >= len(app.frames) {
		return {}, false
	}

	frame := app.frames[ref.frame]
	if ref.node < 0 {
		key_buffer: [32]u8
		frame_id := strings.clone(frame_key_buf(key_buffer[:], frame.id), tick_alloc())
		frame_icon := "frame"
		if ref.placed do frame_icon = "component"
		frame_row := Layer_Row {
			id           = frame_id,
			name         = frame.name,
			icon         = frame_icon,
			depth        = 0,
			has_children = frame_has_children(frame, frame_id),
		}
		return frame_row, true
	}

	if ref.slot >= len(render.state.frames) {
		return {}, false
	}

	drawn_frame := &render.state.frames[ref.slot]
	if ref.node >= len(drawn_frame.nodes) {
		return {}, false
	}

	node := &drawn_frame.nodes[ref.node]
	layer := Layer_Row {
		id           = render.str_get(drawn_frame, node.id),
		name         = render.layer_name(drawn_frame, node),
		icon         = render.layer_icon(drawn_frame, ref.node),
		depth        = ref.depth,
		has_children = node.end > u32(ref.node) + 1,
	}
	return layer, true
}

layer_row :: proc(row: Layer_Row, step: f32, hovered: ^string) {
	ui := dui_host.ui
	dui.scope(ui, row.id)
	if dui.column(ui, {width = dui.grow(), height = dui.fixed(step)}) {
		layer_row_body(row, hovered)
	}
}

@(private = "file")
layer_row_body :: proc(row: Layer_Row, hovered: ^string) {
	ui := dui_host.ui
	id := dui.make_id(ui, #location())
	result := dui.interact(ui, id)
	if dk_press(result) {
		if .Shift in platform.state.mods {
			toggle_selected(row.id)
		} else {
			select_only(row.id)
			center_frame(frame_of_node(row.id))
		}

		if render.state.text_edit.active do end_text_edit()
	}

	box := dui.Box {
		dir = .Row,
		width = dui.grow(),
		height = dui.fixed(ROW_H),
		padding = {left = 6 + f32(row.depth) * 16, right = 8},
		gap = 4,
		align = .Center,
		radius = theme.RADIUS_MD,
		clickable = true,
		cursor = .Pointer,
		role = .Group,
		label = row.name,
		role_name = "layer",
	}
	selected := is_selected(row.id)
	if selected {
		box.fill = LAYER_SELECTED
	} else if result.hovered {
		box.fill = theme.SURFACE_RAISED
		hovered^ = strings.clone(row.id, tick_alloc())
	}
	dui.enter_node(ui, id, box)
	row_node_idx := ui.stack[len(ui.stack) - 1]

	if row.has_children {
		expanded := panels.expanded[row.id]

		toggle_verb := "Expand"
		chevron := look.Icon.Chevron_Right
		chevron_color := theme.FAINT
		if expanded {
			toggle_verb = "Collapse"
			chevron = .Chevron_Down
			chevron_color = theme.MUTED
		}

		toggle_id := dui.make_id(ui, #location())
		toggle := dui.interact(ui, toggle_id)
		if dk_press(toggle) do set_expanded(row.id, !expanded)

		toggle_box := dui.Box {
			width     = dui.fixed(14),
			height    = dui.fixed(16),
			align     = .Center,
			justify   = .Center,
			clickable = true,
			cursor    = .Pointer,
			role      = .Button,
			label     = tprintf("%s %s", toggle_verb, row.name),
		}
		dui.enter_node(ui, toggle_id, toggle_box)
		dk_icon(chevron, chevron_color, 14)
		dui.leave(ui)
	} else {
		dui.gap(dui_host.ui, 14, 0)
	}

	icon, icon_color := layer_icon(row)
	dk_icon(icon, icon_color, 16)
	dui.gap(dui_host.ui, 2, 0)

	tone := look.Tone.Ink
	if strings.contains_rune(row.id, '/') && !selected {
		tone = .Secondary
	}
	_ = dk_label(row.name, {variant = .Compact, tone = tone, width = dui.grow()})
	dui.leave(ui)

	ui.last_id = id
	ui.last_node = row_node_idx
	if dui.context_menu(ui, {id = dui.sub_id(id, 1), width = 200}) {
		if !is_selected(row.id) do select_only(row.id)

		copy_options := dui.Menu_Item {
			icon_svg = look.ICON_SVG[.Copy],
			shortcut = "⌘C",
		}
		if dui.menu_item(ui, "Copy reference", copy_options) {
			copy_selection()
			show_copied_at(platform.state.mouse)
		}
	}
}

// The web app's layer icons.
layer_icon :: proc(row: Layer_Row) -> (look.Icon, Color) {
	switch row.icon {
	case "frame":
		return .Frame, theme.MUTED
	case "text":
		return .Text, theme.MUTED
	case "image":
		return .Image, theme.MUTED
	case "video":
		return .Video, theme.MUTED
	case "svg":
		return .Shapes, theme.MUTED
	case "row":
		return .Row, theme.MUTED
	case "column":
		return .Column, theme.MUTED
	case "instance", "component":
		return .Component, theme.COMPONENT
	}

	return .Rect, theme.MUTED
}

set_expanded :: proc(id: string, expanded: bool) {
	panels.expanded_version += 1
	if expanded {
		if id not_in panels.expanded {
			owned_id := strings.clone(id, virtual.arena_allocator(&panels.expanded_arena))
			panels.expanded[owned_id] = true
		} else {
			panels.expanded[id] = true
		}
	} else if id in panels.expanded {
		panels.expanded[id] = false
	}
}

expand_to :: proc(id: string) -> bool {
	ref := render.node_ref(id) or_return

	drawn_frame := &render.state.frames[ref.frame]
	ancestor := int(drawn_frame.nodes[ref.node].parent)
	for {
		ancestor_node := &drawn_frame.nodes[ancestor]
		set_expanded(render.str_get(drawn_frame, ancestor_node.id), true)
		if ancestor == 0 do break

		ancestor = int(ancestor_node.parent)
	}

	return true
}

// --- Over the canvas.

Tool_Button :: struct {
	tool:    Tool,
	icon:    look.Icon,
	tooltip: string,
}

// Select, Hand and Note in a rail beside the sidebar.
tool_rail :: proc() {
	tools := [?]Tool_Button {
		{.Move, .Move, shortcut_tip("Select", .Move_Tool)},
		{.Hand, .Hand, shortcut_tip("Hand", .Hand_Tool)},
		{.Note, .Text, shortcut_tip("Note", .Note_Tool)},
	}

	rect := rail_rect()
	rail := floating_box(rect)
	rail.padding = dui.all(3.5)
	rail.align = .Center
	rail.justify = .Center
	rail.clip = false
	if dui.column(dui_host.ui, rail) {
		if dui.column(dui_host.ui, {gap = 2}) {
			for button, i in tools {
				pressed := dk_icon_button(
					button.icon,
					button.tooltip,
					app.tool == button.tool,
					raised = true,
					press = true,
					radius = theme.RADIUS_XL - 4,
					key = i,
				)
				if pressed {
					app.tool = button.tool
				}
			}
		}
	}
}

// A panel floating over the canvas at rect, on dui.
floating_box :: proc(rect: Rect) -> dui.Box {
	return {
		position = .Absolute,
		offset = {rect.x, rect.y},
		width = dui.fixed(rect.w),
		height = dui.fixed(rect.h),
		fill = theme.SURFACE,
		border = theme.LINE,
		border_width = hairline(),
		radius = theme.RADIUS_XL,
		clip = true,
	}
}

DEFAULT_CANVAS :: u32(0x191a1d)

ZOOM_W :: 2 * (ROW_H - 4) + 44 + 4

zoom_control :: proc() {
	ui := dui_host.ui
	bar := dui.Box {
		dir          = .Row,
		position     = .Absolute,
		offset       = {platform.state.w - INSET - ZOOM_W, platform.state.h - INSET - ROW_H},
		width        = dui.fixed(ZOOM_W),
		height       = dui.fixed(ROW_H),
		padding      = dui.all(2),
		align        = .Center,
		radius       = theme.RADIUS_MD,
		fill         = theme.SURFACE,
		border       = theme.LINE,
		border_width = hairline(),
	}
	zoom_bar := dui.make_id(ui, #location())
	dui.enter_node(ui, zoom_bar, bar)
	if dk_icon_button(
		.Minus,
		shortcut_tip("Zoom out", .Zoom_Out),
		tip_above = true,
		press = true,
		size = ROW_H - 4,
	) {
		zoom_center(1 / ZOOM_STEP)
	}

	id := dui.make_id(ui, #location())
	result := dui.interact(ui, id)
	zoom_box := dui.Box {
		width     = dui.fixed(44),
		height    = dui.fixed(ROW_H - 4),
		radius    = theme.RADIUS_SM,
		align     = .Center,
		justify   = .Center,
		clickable = true,
		cursor    = .Pointer,
		role      = .Button,
		label     = "Zoom",
	}
	zoom_menu := dui.sub_id(zoom_bar, 1)
	if result.hovered || dui.menu_open(ui, zoom_menu) {
		zoom_box.fill = theme.SURFACE_RAISED
	}
	dui.enter_node(ui, id, zoom_box)
	zoom_percent := int(render.state.camera.zoom * 100 + 0.5)
	_ = dk_label(
		tprintf("%d%%", zoom_percent),
		{variant = .Label, weight = .Medium, tone = .Secondary},
	)
	dui.leave(ui)
	dk_tooltip("Zoom", id, true)

	if dk_icon_button(
		.Plus,
		shortcut_tip("Zoom in", .Zoom_In),
		tip_above = true,
		press = true,
		size = ROW_H - 4,
	) {
		zoom_center(ZOOM_STEP)
	}
	dui.leave(ui)

	if dk_press(result) do dui.toggle_menu(ui, zoom_menu)
	if dui.menu(
		ui,
		{},
		{id = zoom_menu, anchor = zoom_bar, width = 180, side = .Top, align = .End},
	) {
		if dui.menu_item(ui, "Zoom to fit") do fit_view()
		if dui.menu_item(ui, "Zoom to selection") do zoom_to_selection()

		dui.menu_separator(dui_host.ui)
		if dui.menu_item(ui, "50%") {
			zoom_center(0.5 / render.state.camera.zoom)
		}
		if dui.menu_item(ui, "100%") {
			zoom_center(1 / render.state.camera.zoom)
		}
		if dui.menu_item(ui, "200%") {
			zoom_center(2 / render.state.camera.zoom)
		}
	}
}

menu_frame: i64
menu_point: [2]f32

CANVAS_MENU :: "canvas menu"

canvas_menu :: proc(point: [2]f32) {
	end_text_edit()

	// Selects what a left click would, so the menu acts on it.
	zone, _, picked_id := render.pick(f64(point.x), f64(point.y), first_selected(), {})
	menu_frame = 0
	if zone == .None {
		clear_selection()
	} else {
		menu_frame = frame_of_node(picked_id)
		if !is_selected(picked_id) do select_only(picked_id)
	}

	menu_point = point
}

make_preview :: proc() {
	if !db_saved(db.project_set_cover(app.project.id, menu_frame), "Can't set the preview") do return
	toast("This is now the project's preview")
}
