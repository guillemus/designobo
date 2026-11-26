package designobo

import "../vendor/doui"
import "core:math"
import "core:mem/virtual"
import "core:strconv"
import "core:strings"
import "db"
import "look"
import "platform"
import "render"
import "theme"

// The editor's chrome, floating over the canvas: the top bar with the window's buttons, the
// project and Focus/Full; the sidebar with its Layers and Pages tabs and the export card under it;
// the tool rail beside the sidebar; the inspector on the right; the zoom in the bottom-right
// corner. Hiding the sidebar moves the rail to the window's edge, and Focus leaves the top bar and
// the zoom.

PANEL_W :: f32(280)
TITLE_H :: 2 * TRAFFIC_LIGHTS_Y
INSET :: f32(8)
ROW_H :: f32(28)

@(private = "file")
HEAD_H :: f32(48)

@(private = "file")
EXPORT_H :: f32(82)

@(private = "file")
RAIL_W :: f32(40)

@(private = "file")
RAIL_H :: f32(73)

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
	frame: int,
	slot:  int,
	node:  int,
	depth: int,
	y:     f32,
}

Rows_Key :: struct {
	generation, expanded: u64,
	frames:               int,
	data:                 rawptr,
}

Sidebar_Tab :: enum u8 {
	Layers,
	Pages,
}

Panels :: struct {
	rows:                [dynamic]Row_Ref,
	rows_height:         f32,
	rows_key:            Rows_Key,
	placed:              map[i64]bool,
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

	top_bar()
	view_toggle()

	if sidebar_shown() {
		left_panel()
		export_card()
	}

	tool_rail()

	if inspector_shown() {
		right_panel()
	}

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
	if hidden {
		pref_value = "1"
	}
	pref_set("sidebar_hidden", pref_value)
}

// --- The top bar: the window's buttons, the logo, the sidebar toggle and the project.

home_button :: proc(size: f32) {
	ctx := &doui_host.ctx
	id := doui.make_id(ctx, #location())
	result := doui.interact(ctx, id)
	if result.pressed && ctx.pointer.pressed[.Left] {
		open_dashboard()
	}

	box := doui.Box {
		width     = doui.fixed(size),
		height    = doui.fixed(size),
		clickable = true,
		cursor    = .Pointer,
		role      = .Button,
		label     = "All projects",
	}
	doui.enter_node(ctx, id, box)
	dk_icon(.Logo, theme.WHITE, size)
	doui.leave(ctx)
	dk_tooltip("All projects", id)
}

top_bar :: proc() {
	ctx := &doui_host.ctx
	dk_drag_window({0, 0, platform.state.w, TITLE_H})

	bar := doui.Box {
		dir = .Row,
		position = .Absolute,
		height = doui.fixed(TITLE_H),
		padding = {left = logo_x()},
		align = .Center,
	}
	if doui.row(ctx, bar) {
		home_button(LOGO_SIZE)
		doui.gap(&doui_host.ctx, 8, 0)

		icon := look.Icon.Sidebar_Hide
		tooltip := "Hide sidebar  ⌘B"
		if !sidebar_shown() {
			icon = .Sidebar_Show
			tooltip = "Show sidebar  ⌘B"
		}
		if dk_icon_button(icon, tooltip, size = ROW_H) {
			toggle_sidebar()
		}

		doui.gap(&doui_host.ctx, 4, 0)
		project_name(360)
	}
}

// Focus/Full, at the top bar's right end.
view_toggle :: proc() {
	ctx := &doui_host.ctx
	toggle_x := platform.state.w - INSET - TOGGLE_W
	toggle_y := (TITLE_H - ROW_H) / 2
	track := doui.Box {
		dir          = .Row,
		position     = .Absolute,
		offset       = {toggle_x, toggle_y},
		width        = doui.fixed(TOGGLE_W),
		height       = doui.fixed(ROW_H),
		padding      = doui.all(2),
		align        = .Center,
		radius       = theme.RADIUS_MD,
		fill         = theme.SURFACE,
		border       = theme.LINE,
		border_width = hairline(),
	}
	if doui.row(ctx, track) {
		for mode, i in ([2]string{"Focus", "Full"}) {
			is_focus_mode := i == 0
			id := doui.make_id(ctx, #location(), u64(i))
			result := doui.interact(ctx, id)
			if result.pressed && ctx.pointer.pressed[.Left] {
				set_focus(is_focus_mode)
			}

			active := app.focus == is_focus_mode
			segment := doui.Box {
				width     = doui.fixed(48),
				height    = doui.grow(),
				radius    = theme.RADIUS_SM,
				align     = .Center,
				justify   = .Center,
				clickable = true,
				cursor    = .Pointer,
				role      = .Button,
				label     = mode,
			}
			if active {
				segment.fill = theme.SELECTED
			}

			tone := look.Tone.Muted
			weight := look.Weight.Medium
			if active {
				tone = .Ink
				weight = .Semibold
			} else if result.hovered {
				tone = .Secondary
			}
			doui.enter_node(ctx, id, segment)
			_ = dk_label(mode, {variant = .Label, weight = weight, tone = tone})
			doui.leave(ctx)

			tooltip := "Show the panels  F"
			if is_focus_mode {
				tooltip = "Hide the panels  F"
			}
			dk_tooltip(tooltip, id)
		}
	}
}

set_focus :: proc(on: bool) {
	app.focus = on

	pref_value := ""
	if on {
		pref_value = "1"
	}
	pref_set("focus", pref_value)
}

// The project's name, a button that opens the project's menu, and turns into a field in place
// to rename it.
project_name :: proc(max_w: f32) {
	ctx := &doui_host.ctx
	name := app.project.name
	if name == "" {
		name = "Untitled project"
	}

	if panels.renaming {
		if !panels.rename_started {
			strings.builder_reset(&panels.rename_field)
			strings.write_string(&panels.rename_field, app.project.name)
		}

		style := look.resolve({variant = .Compact, weight = .Semibold})
		width := max(look.measure(app.project.name, {variant = .Compact, weight = .Semibold}) + 40, 160)
		holder := doui.Box {
			text = {font = doui_font(style.weight), size = style.size, line_height = style.line, color = style.color},
		}
		cancel := doui.key_pressed(ctx, .Escape)
		result: doui.Result
		if doui.column(ctx, holder) {
			field := doui.Field {
				width     = doui.fixed(width),
				autofocus = !panels.rename_started,
				style     = dk_field_style(ROW_H, 8, theme.SURFACE_RAISED),
				label     = "Project name",
			}
			result = doui.field(ctx, &panels.rename_field, field)
		}

		blurred := panels.rename_started && !result.focused
		if result.focused {
			panels.rename_started = true
		}
		if result.submitted || blurred || cancel {
			typed_name := strings.trim_space(strings.to_string(panels.rename_field))
			if !cancel && typed_name != "" && typed_name != app.project.name {
				db.rename_project(app.project.id, typed_name)
				app.project.name = swap_clone(&app.project_name, typed_name)
			}

			panels.renaming = false
			panels.rename_started = false
		}
		return
	}

	id := doui.make_id(ctx, #location())
	project_menu := doui.sub_id(id, 1)
	menu_open := doui.menu_open(ctx, project_menu)
	result := doui.interact(ctx, id)

	hot := result.hovered || menu_open
	button := doui.Box {
		dir       = .Row,
		width     = doui.fit(0, max_w),
		height    = doui.fixed(ROW_H),
		padding   = doui.pad(8, 0),
		gap       = 4,
		radius    = theme.RADIUS_MD,
		align     = .Center,
		clickable = true,
		cursor    = .Pointer,
		role      = .Button,
		label     = "Project options",
	}
	if hot {
		button.fill = theme.SURFACE_RAISED
	}
	doui.enter_node(ctx, id, button)
	_ = dk_label(name, {variant = .Compact, weight = .Semibold})
	dk_icon(.Chevron_Down, hot ? theme.INK : theme.MUTED, 14)
	doui.leave(ctx)

	if result.pressed && ctx.pointer.pressed[.Left] {
		doui.toggle_menu(ctx, project_menu)
	}
	if doui.menu(ctx, {}, {id = project_menu, anchor = id, width = 240}) {
		if doui.menu_item(&doui_host.ctx, "Rename project", {icon_svg = look.ICON_SVG[.Pencil]}) {
			panels.renaming = true
		}

		if doui.menu_item(&doui_host.ctx, "Duplicate project", {icon_svg = look.ICON_SVG[.Copy]}) {
			duplicate_project(app.project.id)
			toast("Duplicated: it's on the projects page")
		}

		doui.menu_separator(&doui_host.ctx)
		if doui.menu_item(&doui_host.ctx, "Delete project", {icon_svg = look.ICON_SVG[.Trash], danger = true}) {
			open_dialog(.Delete, app.project.id, app.project.name)
		}
	}
}

left_panel :: proc() {
	ctx := &doui_host.ctx
	panel := floating_box(sidebar_rect())
	panel.dir = .Column
	panel.block_pointer = true
	if page_dragging() {
		panel.cursor = .Grabbing
	}
	doui.enter_node(ctx, doui.make_id(ctx, #location()), panel)
	sidebar_head()

	switch panels.tab {
	case .Layers:
		if len(app.frames) == 0 {
			if doui.column(ctx, {width = doui.grow(), height = doui.grow(), padding = doui.all(LIST_PAD)}) {
				if doui.column(ctx, {height = doui.fixed(ROW_H), padding = doui.pad(8, 0), align = .Center}) {
					_ = dk_label("No layers yet", {variant = .Compact, tone = .Muted})
				}
			}
		} else {
			layers_list()
		}
	case .Pages:
		pages_list()
	}
	doui.leave(ctx)
	page_ghost()
}

@(private = "file")
sidebar_head :: proc() {
	ctx := &doui_host.ctx
	head := doui.Box {
		dir = .Row,
		width = doui.grow(),
		height = doui.fixed(HEAD_H),
		padding = doui.pad(8, 0),
		gap = 2,
		align = .Center,
		border = theme.LINE_SUBTLE,
		border_sides = {bottom = hairline()},
	}
	if doui.row(ctx, head) {
		for tab in Sidebar_Tab {
			sidebar_tab(tab)
		}
		_ = doui.leaf(ctx, {width = doui.grow()})

		if panels.tab == .Pages {
			new_page_button()
		}
	}
}

@(private = "file")
sidebar_tab :: proc(tab: Sidebar_Tab) {
	ctx := &doui_host.ctx
	name := "Layers"
	if tab == .Pages {
		name = "Pages"
	}

	id := doui.make_id(ctx, #location(), u64(tab))
	result := doui.interact(ctx, id)
	if result.pressed && ctx.pointer.pressed[.Left] {
		panels.tab = tab
	}

	active := panels.tab == tab
	box := doui.Box {
		height    = doui.fixed(ROW_H),
		padding   = doui.pad(10, 0),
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
	doui.enter_node(ctx, id, box)
	_ = dk_label(name, {variant = .Compact, weight = .Semibold, tone = tone})
	doui.leave(ctx)
}

@(private = "file")
new_page_button :: proc() {
	if dk_icon_button(.Plus, "New page", size = ROW_H) {
		new_page_name := tprintf("Page %d", len(app.pages) + 1)
		new_page_id := db.create_page(app.project.id, new_page_name)
		reload_pages(app.project.id)
		open_page(new_page_id)
	}
}

EXPORT_SCALES :: [3]int{1, 2, 3}

export_card :: proc() {
	ctx := &doui_host.ctx
	if panels.export_scale == 0 {
		panels.export_scale = 2
	}

	frames, selected := export_frames()
	what := "Page"
	if selected {
		what = "Selection"
	}
	components := len(frames) > 0
	for frame in frames {
		components &&= panels.placed[frame.id]
	}
	noun := "frame"
	if components {
		noun = "component"
	}
	if len(frames) != 1 {
		noun = tprintf("%ss", noun)
	}

	sidebar := sidebar_rect()
	card := floating_box({INSET, sidebar.y + sidebar.h + INSET, PANEL_W, EXPORT_H})
	card.dir = .Column
	card.padding = doui.all(12)
	card.gap = 10
	card.block_pointer = true
	doui.enter_node(ctx, doui.make_id(ctx, #location()), card)
	if doui.row(ctx, {width = doui.grow(), height = doui.fixed(20), align = .Center}) {
		_ = dk_label("Export", {variant = .Label, weight = .Semibold, tone = .Secondary, width = doui.grow()})
		_ = dk_label(tprintf("%s · %d %s", what, len(frames), noun), {variant = .Label, tone = .Muted})
	}

	format_bar := doui.make_id(ctx, #location())
	doui.enter_node(ctx, format_bar, {dir = .Row, width = doui.grow(), gap = 8, align = .Center})
	format_pressed := export_select("PNG", "Format")
	scale_pressed := export_select(tprintf("%dx", panels.export_scale), "Scale", 1)
	format_menu := doui.sub_id(format_bar, 1)
	scale_menu := doui.sub_id(format_bar, 2)
	if format_pressed {
		doui.close_menu(ctx, scale_menu)
		doui.toggle_menu(ctx, format_menu)
	}
	if scale_pressed {
		doui.close_menu(ctx, format_menu)
		doui.toggle_menu(ctx, scale_menu)
	}
	if doui.menu(ctx, {}, {id = format_menu, anchor = format_bar, width = 120}) {
		_ = doui.menu_item(ctx, "PNG", {checked = true})
	}

	if doui.menu(ctx, {}, {id = scale_menu, anchor = format_bar, width = 120}) {
		for scale in EXPORT_SCALES {
			if doui.menu_item(ctx, tprintf("%dx", scale), {checked = scale == panels.export_scale, key = u64(scale)}) {
				panels.export_scale = scale
			}
		}
	}

	busy := export_running()
	enabled := len(frames) > 0 && !busy
	button_text := "Export"
	if busy {
		button_text = "Exporting…"
	}

	id := doui.make_id(ctx, #location())
	result := doui.interact(ctx, id)
	button := doui.Box {
		dir       = .Row,
		width     = doui.grow(),
		height    = doui.fixed(ROW_H),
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
			export_start(frames[:], panels.export_scale)
		}
	}
	doui.enter_node(ctx, id, button)
	dk_icon(.Download, foreground, 14)
	_ = dk_label(button_text, {variant = .Compact, weight = .Semibold, color = foreground})
	doui.leave(ctx)

	doui.leave(ctx)
	doui.leave(ctx)
}

@(private = "file")
export_select :: proc(text, label: string, key := 0) -> bool {
	ctx := &doui_host.ctx
	id := doui.make_id(ctx, #location(), u64(key))
	result := doui.interact(ctx, id)
	box := doui.Box {
		dir = .Row,
		height = doui.fixed(ROW_H),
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
	if result.hovered {
		box.fill = theme.SURFACE_PRESSED
	}
	doui.enter_node(ctx, id, box)
	_ = dk_label(text, {variant = .Label, weight = .Medium, tone = .Secondary})
	dk_icon(.Chevron_Down, theme.MUTED, 14)
	doui.leave(ctx)
	return result.pressed && ctx.pointer.pressed[.Left]
}

pages_list :: proc() {
	ctx := &doui_host.ctx
	if doui.scroll(ctx, {width = doui.grow(), height = doui.grow()}, keys = .None, smooth = doui_host.smooth) {
		list := doui.Box {
			width   = doui.grow(),
			height  = doui.grow(),
			padding = doui.all(LIST_PAD),
			gap     = 2,
		}
		order: doui.Reorder
		if doui.reorder(ctx, &order, list) {
			for listed_page, index in app.pages {
				page_item(listed_page, index)
			}
		}
		if order.moved {
			db.begin()
			db.move_page(app.project.id, app.pages[order.from].id, order.to)
			db.project_touch(app.project.id)
			db.commit()
			reload_pages(app.project.id)
		}
	}
}

@(private = "file")
page_dragging :: proc() -> bool {
	_, dragging := doui.dragging(&doui_host.ctx, doui.Reorder_Drag)
	return dragging
}

@(private = "file")
page_item :: proc(listed_page: db.Page, index: int) {
	ctx := &doui_host.ctx
	doui.scope(ctx, int(listed_page.id))

	if panels.page_renaming == listed_page.id {
		if doui.reorder_item(ctx, index, {width = doui.grow()}) {
			page_rename_field(listed_page)
		}
		return
	}

	dragging := page_dragging()
	row := doui.Box {
		dir = .Row,
		width = doui.grow(),
		height = doui.fixed(PAGE_ROW_H),
		padding = {left = 8, right = 2},
		gap = 4,
		align = .Center,
		radius = theme.RADIUS_MD,
		clickable = true,
		cursor = dragging ? .Grabbing : .Pointer,
		role = .Group,
		label = listed_page.name,
		role_name = "page",
		transition = {duration = PAGE_SETTLE, ease = doui.Ease_Proc(page_settle_ease), properties = {.Position}},
	}
	if listed_page.id == app.page {
		row.fill = theme.SELECTED
	} else if !dragging {
		row.hover = {
			fill = theme.SURFACE_RAISED,
		}
	}
	row_idx: i32 = -1
	if doui.reorder_item(ctx, index, row) {
		row_idx = page_row(listed_page, dragging)
	}

	ctx.last_id = ctx.nodes[row_idx].id
	ctx.last_node = row_idx
	if doui.context_menu(ctx, {id = doui.sub_id(ctx.last_id, 2), width = 200}) {
		page_menu_items(listed_page)
	}
}

@(private = "file")
page_row :: proc(listed_page: db.Page, dragging: bool) -> i32 {
	ctx := &doui_host.ctx
	row_idx := ctx.stack[len(ctx.stack) - 1]
	id := ctx.nodes[row_idx].id
	result := doui.interact(ctx, id)
	if result.pressed && ctx.pointer.pressed[.Left] {
		if platform.state.clicks >= 2 && panels.page_press == listed_page.id {
			panels.page_renaming = listed_page.id
			panels.page_rename_started = false
		}
		panels.page_press = listed_page.id
	}
	if result.clicked && listed_page.id != app.page {
		open_page(listed_page.id)
	}
	options_menu := doui.sub_id(id, 1)
	menu_open := doui.menu_open(ctx, options_menu) || doui.menu_open(ctx, doui.sub_id(id, 2))
	hot := result.hovered && !dragging
	_ = dk_label(listed_page.name, {variant = .Compact, width = doui.grow()})

	if hot || menu_open {
		options_id := doui.make_id(ctx, #location())
		options := doui.interact(ctx, options_id)
		if options.pressed && ctx.pointer.pressed[.Left] {
			doui.toggle_menu(ctx, options_menu)
		}

		options_box := doui.Box {
			width     = doui.fixed(24),
			height    = doui.fixed(24),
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
		doui.enter_node(ctx, options_id, options_box)
		dk_icon(.More, options.hovered ? theme.INK : theme.INK_SECONDARY)
		doui.leave(ctx)
		if doui.menu(ctx, {}, {id = options_menu, anchor = options_id, width = 200}) {
			page_menu_items(listed_page)
		}
	} else {
		doui.gap(&doui_host.ctx, 24, 0)
	}
	return row_idx
}

@(private = "file")
page_menu_items :: proc(listed_page: db.Page) {
	if doui.menu_item(&doui_host.ctx, "Rename page", {icon_svg = look.ICON_SVG[.Pencil]}) {
		panels.page_renaming = listed_page.id
		panels.page_rename_started = false
	}

	doui.menu_separator(&doui_host.ctx)
	if doui.menu_item(&doui_host.ctx, "Delete page", {icon_svg = look.ICON_SVG[.Trash], danger = true}) {
		if len(app.pages) <= 1 {
			toast("A project keeps at least one page")
		} else {
			db.begin()
			db.delete_page(listed_page.id)
			db.project_touch(app.project.id)
			db.commit()
			reload_pages(app.project.id)
			clear_history()
			load_project_designs(app.project.id)
			open_page(app.pages[0].id)
		}
	}
}

@(private = "file")
page_rename_field :: proc(listed_page: db.Page) {
	ctx := &doui_host.ctx
	if !panels.page_rename_started {
		strings.builder_reset(&panels.page_field)
		strings.write_string(&panels.page_field, listed_page.name)
	}

	style := look.resolve({variant = .Compact})
	holder := doui.Box {
		width = doui.grow(),
		text = {font = doui_font(style.weight), size = style.size, line_height = style.line, color = style.color},
	}
	cancel := doui.key_pressed(ctx, .Escape)
	result: doui.Result
	if doui.column(ctx, holder) {
		field := doui.Field {
			width     = doui.grow(),
			autofocus = !panels.page_rename_started,
			style     = dk_field_style(PAGE_ROW_H, 8, theme.SURFACE_RAISED),
			label     = listed_page.name,
		}
		result = doui.field(ctx, &panels.page_field, field)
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
	if cancel || new_name == "" {
		return
	}

	db.rename_page(listed_page.id, new_name)
	for &stored_page in app.pages {
		if stored_page.id == listed_page.id {
			stored_page.name = strings.clone(new_name, swap_alloc(&app.pages_mem))
		}
	}
}

@(private = "file")
page_ghost :: proc() {
	ctx := &doui_host.ctx
	drag, dragging := doui.dragging(ctx, doui.Reorder_Drag)
	if !dragging || drag.index >= len(app.pages) {
		return
	}
	ghost := doui.Drag_Preview {
		lift = {shadow = {offset = {0, 10}, blur = 24, color = look.shade(theme.BLACK, 120)}},
		timing = {duration = PAGE_LIFT, ease = doui.Ease_Proc(page_lift_ease)},
		box = {
			dir = .Row,
			padding = {left = 8, right = 28},
			align = .Center,
			radius = theme.RADIUS_MD,
			fill = theme.SURFACE_RAISED,
			shadow = {offset = {0, 4}, blur = 10, color = look.shade(theme.BLACK, 50)},
		},
	}
	if doui.drag_preview(ctx, ghost) {
		_ = dk_label(app.pages[drag.index].name, {variant = .Compact, width = doui.grow()})
	}
	platform.state.cursor_want = .Grabbing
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
	ctx := &doui_host.ctx
	if doui.menu(ctx, {}, {id = doui.id(ctx, CANVAS_MENU), width = 176}) {
		if doui.menu_item(ctx, "Make preview", {icon_svg = look.ICON_SVG[.Image]}) {
			make_preview()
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
	ctx := &doui_host.ctx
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
	list := doui.Box {
		width   = doui.grow(),
		height  = doui.grow(),
		padding = doui.all(LIST_PAD),
	}
	if doui.scroll(ctx, list, keys = .None, smooth = doui_host.smooth) {
		_, scroll_y, view := dk_scroll_at()
		view_h := view.h
		if view_h == 0 {
			view_h = platform.state.h
		}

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
			_ = doui.leaf(ctx, {height = doui.fixed(rows_top)})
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
			_ = doui.leaf(ctx, {height = doui.fixed(panels.rows_height - rows_bottom)})
		}
	}

	if hovered_id != "" {
		render.set_highlight_ids(0, hovered_id)
	}
}

build_layer_rows :: proc() {
	clear(&panels.rows)
	clear(&panels.placed)
	if app.designs != nil {
		for frame in app.designs.frames {
			for used in frame.uses {
				panels.placed[used] = true
			}
		}
	}

	y: f32 = 0
	buf: [32]u8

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
			if !has_children {
				continue
			}

			child_id := render.str_get(drawn_frame, child_node.id)
			if panels.expanded[child_id] {
				walk(frame_idx, slot, child, depth + 1, y)
			}
		}
	}

	#reverse for frame, frame_idx in app.frames {
		frame_ref := Row_Ref {
			frame = frame_idx,
			slot  = -1,
			node  = -1,
			depth = 0,
			y     = y,
		}
		append(&panels.rows, frame_ref)
		y += FRAME_ROW_STEP

		frame_key := frame_key_buf(buf[:], frame.id)
		if !panels.expanded[frame_key] {
			continue
		}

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
		buf: [32]u8
		frame_id := strings.clone(frame_key_buf(buf[:], frame.id), tick_alloc())
		frame_icon := "frame"
		if panels.placed[frame.id] {
			frame_icon = "component"
		}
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
	ctx := &doui_host.ctx
	doui.scope(ctx, row.id)
	if doui.column(ctx, {width = doui.grow(), height = doui.fixed(step)}) {
		layer_row_body(row, hovered)
	}
}

@(private = "file")
layer_row_body :: proc(row: Layer_Row, hovered: ^string) {
	ctx := &doui_host.ctx
	id := doui.make_id(ctx, #location())
	result := doui.interact(ctx, id)
	if result.pressed && ctx.pointer.pressed[.Left] {
		if .Shift in platform.state.mods {
			toggle_selected(row.id)
		} else {
			select_only(row.id)
			center_frame(frame_of_node(row.id))
		}

		if render.state.text_edit.active {
			end_text_edit()
		}
	}

	box := doui.Box {
		dir = .Row,
		width = doui.grow(),
		height = doui.fixed(ROW_H),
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
	doui.enter_node(ctx, id, box)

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

		toggle_id := doui.make_id(ctx, #location())
		toggle := doui.interact(ctx, toggle_id)
		if toggle.pressed && ctx.pointer.pressed[.Left] {
			set_expanded(row.id, !expanded)
		}

		toggle_box := doui.Box {
			width     = doui.fixed(14),
			height    = doui.fixed(16),
			align     = .Center,
			justify   = .Center,
			clickable = true,
			cursor    = .Pointer,
			role      = .Button,
			label     = tprintf("%s %s", toggle_verb, row.name),
		}
		doui.enter_node(ctx, toggle_id, toggle_box)
		dk_icon(chevron, chevron_color, 14)
		doui.leave(ctx)
	} else {
		doui.gap(&doui_host.ctx, 14, 0)
	}

	icon, icon_color := layer_icon(row)
	dk_icon(icon, icon_color, 16)
	doui.gap(&doui_host.ctx, 2, 0)

	tone := look.Tone.Ink
	if strings.contains_rune(row.id, '/') && !selected {
		tone = .Secondary
	}
	_ = dk_label(row.name, {variant = .Compact, tone = tone, width = doui.grow()})
	doui.leave(ctx)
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
		if ancestor == 0 {
			break
		}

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

// Select and Hand in a rail beside the sidebar.
tool_rail :: proc() {
	tools := [?]Tool_Button{{.Move, .Move, "Select  V"}, {.Hand, .Hand, "Hand  H"}}

	rect := rail_rect()
	rail := floating_box(rect)
	rail.padding = doui.all(3.5)
	rail.align = .Center
	rail.justify = .Center
	rail.clip = false
	if doui.column(&doui_host.ctx, rail) {
		if doui.column(&doui_host.ctx, {gap = 2}) {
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

// A panel floating over the canvas at rect, on doui.
floating_box :: proc(rect: Rect) -> doui.Box {
	return {
		position = .Absolute,
		offset = {rect.x, rect.y},
		width = doui.fixed(rect.w),
		height = doui.fixed(rect.h),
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
	ctx := &doui_host.ctx
	bar := doui.Box {
		dir          = .Row,
		position     = .Absolute,
		offset       = {platform.state.w - INSET - ZOOM_W, platform.state.h - INSET - ROW_H},
		width        = doui.fixed(ZOOM_W),
		height       = doui.fixed(ROW_H),
		padding      = doui.all(2),
		align        = .Center,
		radius       = theme.RADIUS_MD,
		fill         = theme.SURFACE,
		border       = theme.LINE,
		border_width = hairline(),
	}
	zoom_bar := doui.make_id(ctx, #location())
	doui.enter_node(ctx, zoom_bar, bar)
	if dk_icon_button(.Minus, "Zoom out  ⌘-", tip_above = true, press = true, size = ROW_H - 4) {
		zoom_center(1 / ZOOM_STEP)
	}

	id := doui.make_id(ctx, #location())
	result := doui.interact(ctx, id)
	zoom_box := doui.Box {
		width     = doui.fixed(44),
		height    = doui.fixed(ROW_H - 4),
		radius    = theme.RADIUS_SM,
		align     = .Center,
		justify   = .Center,
		clickable = true,
		cursor    = .Pointer,
		role      = .Button,
		label     = "Zoom",
	}
	zoom_menu := doui.sub_id(zoom_bar, 1)
	if result.hovered || doui.menu_open(ctx, zoom_menu) {
		zoom_box.fill = theme.SURFACE_RAISED
	}
	doui.enter_node(ctx, id, zoom_box)
	zoom_percent := int(render.state.camera.zoom * 100 + 0.5)
	_ = dk_label(tprintf("%d%%", zoom_percent), {variant = .Label, weight = .Medium, tone = .Secondary})
	doui.leave(ctx)
	dk_tooltip("Zoom", id, true)

	if dk_icon_button(.Plus, "Zoom in  ⌘+", tip_above = true, press = true, size = ROW_H - 4) {
		zoom_center(ZOOM_STEP)
	}
	doui.leave(ctx)

	if result.pressed && ctx.pointer.pressed[.Left] {
		doui.toggle_menu(ctx, zoom_menu)
	}
	if doui.menu(ctx, {}, {id = zoom_menu, anchor = zoom_bar, width = 180, side = .Top, align = .End}) {
		if doui.menu_item(ctx, "Zoom to fit") {
			fit_view()
		}
		if doui.menu_item(ctx, "Zoom to selection") {
			zoom_to_selection()
		}

		doui.menu_separator(&doui_host.ctx)
		if doui.menu_item(ctx, "50%") {
			zoom_center(0.5 / render.state.camera.zoom)
		}
		if doui.menu_item(ctx, "100%") {
			zoom_center(1 / render.state.camera.zoom)
		}
		if doui.menu_item(ctx, "200%") {
			zoom_center(2 / render.state.camera.zoom)
		}
	}
}

menu_frame: i64

CANVAS_MENU :: "canvas menu"

canvas_menu :: proc(point: [2]f32) {
	menu_frame = 0
	if doui_owns_pointer() {
		return
	}

	zone, _, picked_id := render.pick(f64(point.x), f64(point.y), "", {})
	if zone == .Node || zone == .Label {
		menu_frame = frame_of_node(picked_id)
	}

	if menu_frame != 0 {
		doui.open_menu_at(&doui_host.ctx, doui.id(&doui_host.ctx, CANVAS_MENU), point)
	}
}

make_preview :: proc() {
	db.set_cover(app.project.id, menu_frame)
	toast("This is now the project's preview")
}
