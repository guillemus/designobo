package designobo

import "core:math"
import "core:mem/virtual"
import "core:strconv"
import "core:strings"
import "db"
import "platform"
import "render"
import "theme"
import "ui"
import sdl "vendor:sdl3"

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
RAIL_H :: f32(150)

@(private = "file")
TRAFFIC_LIGHTS_W :: f32(52)

@(private = "file")
TOP_BAR_X :: f32(20)

@(private = "file")
TOGGLE_W :: f32(100)

@(private = "file")
PAGE_ROW_H :: ROW_H

@(private = "file")
PAGE_ROW_STEP :: f32(30)

@(private = "file")
PAGE_DRAG_THRESHOLD :: 4

@(private = "file")
PAGE_LIFT_SPEED :: 8

@(private = "file")
PAGE_SETTLE_RATE :: 16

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
	rows:               [dynamic]Row_Ref,
	rows_height:        f32,
	rows_key:           Rows_Key,
	placed:             map[i64]bool,
	expanded_version:   u64,
	expanded:           map[string]bool,
	expanded_arena:     virtual.Arena,
	selection_seen:     string,
	selection_seen_mem: Swap,
	tab:                Sidebar_Tab,
	page_menu:          i64,
	renaming:           bool, // the project name in the top bar is a field
	page_drag:          i64,
	page_press:         i64,
	page_dragging:      bool,
	page_grab:          f32,
	page_drop:          int,
	page_lift:          f32,
	page_ghost:         f32,
	page_anim:          map[i64]f32,
	page_anim_until:    f64,
	page_anim_time:     f64,
	page_search:        bool,
	page_query:         string,
	page_query_mem:     Swap,
	export_scale:       int,
}

panels: Panels

sidebar_shown :: proc() -> bool {
	return !app.focus && !app.sidebar_hidden
}

inspector_shown :: proc() -> bool {
	return !app.focus
}

hairline :: proc() -> f32 {
	return 1 / ui.pixel_ratio()
}

sidebar_rect :: proc() -> Rect {
	return {INSET, TITLE_H, PANEL_W, max(platform.state.h - TITLE_H - EXPORT_H - 2 * INSET, 120)}
}

inspector_rect :: proc() -> Rect {
	return {platform.state.w - INSET - PANEL_W, TITLE_H, PANEL_W, max(platform.state.h - TITLE_H - INSET, 120)}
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

floating_panel :: proc(name: string, rect: Rect) -> ui.Element {
	return {
		name = name,
		float = {to = .Rect, rect = rect},
		width = ui.fixed(rect.w),
		height = ui.fixed(rect.h),
		fill = theme.SURFACE,
		line = theme.LINE,
		line_w = hairline(),
		radius = theme.RADIUS_XL,
		clip = true,
	}
}

editor_chrome :: proc() {
	if ui.open({name = "canvas-area", width = ui.grow(), height = ui.grow()}) {
		empty_canvas()
	}

	top_bar()
	view_toggle()

	if sidebar_shown() {
		left_panel()
		export_card()
	}

	if !app.focus {
		tool_rail()
	}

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

// --- The top bar: the window's buttons, the sidebar toggle, the logo and the project.

home_button :: proc(size: f32) {
	if ui.open({width = ui.fixed(size), height = ui.fixed(size), role = "button", label = "All projects"}) {
		if ui.pressed() {
			open_dashboard()
		}

		ui.clickable()
		ui.icon(.Logo, theme.WHITE, size)
		ui.tooltip("All projects")
	}
}

top_bar :: proc() {
	ui.box(
		{
			float = {to = .Rect, rect = {0, 0, platform.state.w, TITLE_H}},
			width = ui.fixed(platform.state.w),
			height = ui.fixed(TITLE_H),
			drag_window = true,
			passive = true,
		},
	)

	if ui.open(
		{
			name = "top-bar",
			dir = .Row,
			float = {to = .Rect, rect = {0, 0, 0, TITLE_H}},
			height = ui.fixed(TITLE_H),
			padding = {left = TOP_BAR_X + TRAFFIC_LIGHTS_W + 8},
			align = .Center,
		},
	) {
		icon := ui.Icon.Sidebar_Hide
		tooltip := "Hide sidebar  ⌘\\"
		if !sidebar_shown() {
			icon = .Sidebar_Show
			tooltip = "Show sidebar  ⌘\\"
		}
		if ui.icon_button(icon, tooltip, size = ROW_H) {
			toggle_sidebar()
		}

		ui.gap(8)
		home_button(ROW_H)
		project_name(360)
	}
}

// Focus/Full, at the top bar's right end.
view_toggle :: proc() {
	toggle_x := platform.state.w - INSET - TOGGLE_W
	toggle_y := (TITLE_H - ROW_H) / 2
	if ui.open(
		{
			dir = .Row,
			float = {to = .Rect, rect = {toggle_x, toggle_y, TOGGLE_W, ROW_H}, z = 2},
			width = ui.fixed(TOGGLE_W),
			height = ui.fixed(ROW_H),
			padding = ui.all(2),
			align = .Center,
			radius = theme.RADIUS_MD,
			line = theme.LINE,
			line_w = hairline(),
		},
	) {
		for mode, i in ([2]string{"Focus", "Full"}) {
			is_focus_mode := i == 0
			if ui.open(
				{
					width = ui.fixed(48),
					height = ui.grow(),
					radius = theme.RADIUS_SM,
					align = .Center,
					justify = .Center,
					key = i,
					role = "button",
					label = mode,
				},
			) {
				if ui.pressed() {
					set_focus(is_focus_mode)
				}

				active := app.focus == is_focus_mode
				if active {
					ui.fill(theme.SURFACE_RAISED)
				}

				tone := ui.Tone.Muted
				weight := ui.Weight.Medium
				if active {
					tone = .Ink
					weight = .Semibold
				} else if ui.is_hot() {
					tone = .Secondary
				}
				ui.label(mode, {variant = .Label, weight = weight, tone = tone})

				tooltip := "Show the panels  F"
				if is_focus_mode {
					tooltip = "Hide the panels  F"
				}
				ui.tooltip(tooltip)
			}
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
	name := app.project.name
	if name == "" {
		name = "Untitled project"
	}

	if panels.renaming {
		if !ui.focused("project-name") {
			ui.focus_field("project-name", app.project.name)
		}

		field := ui.Field {
			name    = "project-name",
			variant = .Compact,
			weight  = .Semibold,
			style   = .Boxed,
			fill    = theme.SURFACE_RAISED,
			width   = ui.fixed(max(ui.measure(app.project.name, {variant = .Compact, weight = .Semibold}) + 40, 160)),
			height  = ui.fixed(ROW_H),
		}
		typed_name, done := ui.field(app.project.name, field)
		if done {
			new_name := strings.trim_space(typed_name)
			if new_name != "" && new_name != app.project.name {
				db.rename_project(app.project.id, new_name)
				app.project.name = swap_clone(&app.project_name, new_name)
			}

			panels.renaming = false
		}

		if !ui.focused("project-name") {
			panels.renaming = false
		}

		return
	}

	menu_open := ui.menu_open("project-menu-editor")
	if ui.open(
		{
			dir = .Row,
			width = ui.fit(0, max_w),
			height = ui.fixed(ROW_H),
			padding = {left = 4, right = 6},
			gap = 4,
			radius = theme.RADIUS_MD,
			align = .Center,
			role = "button",
			label = "Project options",
		},
	) {
		if ui.pressed() {
			ui.toggle_menu("project-menu-editor", anchor = ui.current())
		}

		ui.clickable()
		hot := ui.is_hot() || menu_open
		if hot {
			ui.fill(theme.SURFACE_RAISED)
		}

		ui.label(name, {variant = .Compact, weight = .Semibold})
		chevron_color := theme.MUTED
		if hot {
			chevron_color = theme.INK
		}
		ui.icon(.Chevron_Down, chevron_color, 14)
		ui.tooltip("Project options")
	}
}

left_panel :: proc() {
	if ui.open(floating_panel("sidebar", sidebar_rect())) {
		sidebar_head()

		switch panels.tab {
		case .Layers:
			if len(app.frames) == 0 {
				if ui.open({width = ui.grow(), height = ui.grow(), padding = ui.all(LIST_PAD)}) {
					if ui.open({height = ui.fixed(ROW_H), padding = {x = 8}, align = .Center}) {
						ui.label("No layers yet", {variant = .Compact, tone = .Muted})
					}
				}
			} else {
				layers_list()
			}
		case .Pages:
			pages_list()
		}
	}
}

@(private = "file")
sidebar_head :: proc() {
	if ui.open(
		{
			dir = .Row,
			width = ui.grow(),
			height = ui.fixed(HEAD_H),
			padding = {x = 8},
			gap = 2,
			align = .Center,
			line = theme.LINE_SUBTLE,
			line_w = hairline(),
			edges = {.Bottom},
		},
	) {
		if panels.tab == .Pages && panels.page_search {
			page_search_field()
			return
		}

		for tab in Sidebar_Tab {
			sidebar_tab(tab)
		}
		ui.spacer()

		switch panels.tab {
		case .Layers:
			current_page_button()
		case .Pages:
			if ui.icon_button(.Search, "Search pages", size = ROW_H) {
				panels.page_search = true
				panels.page_query = ""
			}
			new_page_button()
		}
	}
}

@(private = "file")
sidebar_tab :: proc(tab: Sidebar_Tab) {
	name := "Layers"
	if tab == .Pages {
		name = "Pages"
	}

	if ui.open(
		{
			height = ui.fixed(ROW_H),
			padding = {x = 10},
			align = .Center,
			justify = .Center,
			radius = theme.RADIUS_MD,
			key = int(tab),
			role = "tab",
			label = name,
		},
	) {
		if ui.pressed() {
			panels.tab = tab
			if tab == .Layers {
				close_page_search()
			}
		}
		ui.clickable()

		active := panels.tab == tab
		tone := ui.Tone.Muted
		if active {
			ui.fill(theme.SURFACE_RAISED)
			tone = .Ink
		} else if ui.is_hot() {
			tone = .Secondary
		}
		ui.label(name, {variant = .Label, weight = .Semibold, tone = tone})
	}
}

@(private = "file")
current_page_button :: proc() {
	page_name := ""
	for listed_page in app.pages {
		if listed_page.id == app.page {
			page_name = listed_page.name
		}
	}

	if ui.open(
		{
			dir = .Row,
			width = ui.fit(0, 150),
			height = ui.fixed(ROW_H),
			padding = {left = 6, right = 6},
			gap = 6,
			align = .Center,
			radius = theme.RADIUS_MD,
			role = "button",
			label = "Pages",
		},
	) {
		if ui.pressed() {
			panels.tab = .Pages
		}
		ui.clickable()

		color := theme.MUTED
		if ui.is_hot() {
			ui.fill(theme.SURFACE_RAISED)
			color = theme.INK_SECONDARY
		}
		ui.icon(.Folder, color, 14)
		ui.label(page_name, {variant = .Label, color = color})
		ui.tooltip("Pages")
	}
}

@(private = "file")
new_page_button :: proc() {
	if ui.icon_button(.Plus, "New page", size = ROW_H) {
		close_page_search()
		new_page_name := tprintf("Page %d", len(app.pages) + 1)
		new_page_id := db.create_page(app.project.id, new_page_name)
		reload_pages(app.project.id)
		open_page(new_page_id)
	}
}

@(private = "file")
page_search_field :: proc() {
	if !ui.focused("page-search") {
		ui.focus_field("page-search", panels.page_query)
	}

	search_field := ui.Field {
		name         = "page-search",
		style        = .Filled,
		variant      = .Compact,
		prefix_icon  = .Search,
		placeholder  = "Search pages",
		keep_on_blur = true,
		height       = ui.fixed(ROW_H),
	}
	typed, done := ui.field(panels.page_query, search_field)
	if ui.focused("page-search") {
		typed = ui.field_text()
	}
	if typed != panels.page_query {
		panels.page_query = swap_clone(&panels.page_query_mem, typed)
	}

	closing := done && panels.page_query == ""
	if closing || ui.key(sdl.K_ESCAPE) {
		close_page_search()
	}

	if ui.icon_button(.Close, "Close search", size = ROW_H) {
		close_page_search()
	}
	new_page_button()
}

close_page_search :: proc() {
	if ui.focused("page-search") {
		ui.blur()
	}
	panels.page_search = false
	panels.page_query = ""
}

page_matches :: proc(listed_page: db.Page) -> bool {
	if !panels.page_search || panels.page_query == "" {
		return true
	}

	name := strings.to_lower(listed_page.name, tick_alloc())
	query := strings.to_lower(strings.trim_space(panels.page_query), tick_alloc())
	return strings.contains(name, query)
}

EXPORT_SCALES :: [3]int{1, 2, 3}

export_card :: proc() {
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
	card := floating_panel("export", {INSET, sidebar.y + sidebar.h + INSET, PANEL_W, EXPORT_H})
	card.padding = ui.all(12)
	card.gap = 10
	if ui.open(card) {
		if ui.open({dir = .Row, width = ui.grow(), height = ui.fixed(20), align = .Center}) {
			ui.label("Export", {variant = .Label, weight = .Semibold, tone = .Secondary, width = ui.grow()})
			ui.label(tprintf("%s · %d %s", what, len(frames), noun), {variant = .Label, tone = .Muted})
		}

		if ui.open({dir = .Row, width = ui.grow(), gap = 8, align = .Center}) {
			format_bar := ui.current()
			if export_select("PNG", "Format") {
				ui.toggle_menu("export-format", anchor = format_bar)
			}
			if export_select(tprintf("%dx", panels.export_scale), "Scale") {
				ui.toggle_menu("export-scale", anchor = format_bar)
			}

			busy := export_running()
			enabled := len(frames) > 0 && !busy
			button_text := "Export"
			if busy {
				button_text = "Exporting…"
			}
			if ui.open(
				{
					dir = .Row,
					width = ui.grow(),
					height = ui.fixed(ROW_H),
					gap = 6,
					align = .Center,
					justify = .Center,
					radius = theme.RADIUS_MD,
					role = "button",
					label = "Export",
				},
			) {
				foreground := theme.FAINT
				background := theme.SURFACE_RAISED
				if enabled {
					foreground = theme.CANVAS
					background = theme.INK
					if ui.is_hot() {
						background = theme.WHITE
					}
					if ui.clicked() {
						export_start(frames[:], panels.export_scale)
					}
					ui.clickable()
				}
				ui.fill(background)
				ui.icon(.Download, foreground, 14)
				ui.label(button_text, {variant = .Compact, weight = .Semibold, color = foreground})
			}
		}
	}

	if ui.menu("export-format", 120) {
		ui.item("PNG", checked = true)
	}

	if ui.menu("export-scale", 120) {
		for scale in EXPORT_SCALES {
			if ui.item(tprintf("%dx", scale), checked = scale == panels.export_scale) {
				panels.export_scale = scale
			}
		}
	}
}

@(private = "file")
export_select :: proc(text, label: string) -> bool {
	hit := false
	if ui.open(
		{
			dir = .Row,
			height = ui.fixed(ROW_H),
			padding = {left = 8, right = 6},
			gap = 4,
			align = .Center,
			radius = theme.RADIUS_MD,
			fill = theme.SURFACE_RAISED,
			role = "button",
			label = label,
		},
	) {
		hit = ui.pressed()
		if ui.is_hot() {
			ui.fill(theme.SURFACE_PRESSED)
		}
		ui.label(text, {variant = .Label, weight = .Medium, tone = .Secondary})
		ui.icon(.Chevron_Down, theme.MUTED, 14)
	}
	return hit
}

PAGES_SCROLL :: "pages"

pages_list :: proc() {
	delta_time := f32(clamp(ui.time - panels.page_anim_time, 0, 0.05))
	panels.page_anim_time = ui.time
	view := ui.scroll_view(ui.id(PAGES_SCROLL))
	top := view.y - ui.scroll_y(ui.id(PAGES_SCROLL))

	drag_dropped := panels.page_drag != 0 && !platform.state.down && !platform.state.released
	if drag_dropped {
		panels.page_drag = 0
		panels.page_dragging = false
	}

	if panels.page_search && panels.page_query != "" {
		panels.page_drag = 0
	}

	if panels.page_drag != 0 && !panels.page_dragging && platform.state.down {
		drag := platform.state.mouse - ui.press_at
		drag_distance_squared := drag.x * drag.x + drag.y * drag.y
		if drag_distance_squared > PAGE_DRAG_THRESHOLD * PAGE_DRAG_THRESHOLD {
			panels.page_dragging = true
			panels.page_lift = 0
			ui.close_menu()
		}
	}

	page_count := len(app.pages)
	if panels.page_dragging {
		panels.page_lift = min(panels.page_lift + delta_time * PAGE_LIFT_SPEED, 1)
		if panels.page_lift < 1 {
			ui.busy = true
		}

		panels.page_ghost = clamp(platform.state.mouse.y - panels.page_grab, view.y, view.y + view.h - PAGE_ROW_H)
		drop_slot := int(math.round((panels.page_ghost - top) / PAGE_ROW_STEP))
		panels.page_drop = clamp(drop_slot, 0, page_count - 1)
	}

	if ui.open(
		{
			name = PAGES_SCROLL,
			width = ui.grow(),
			height = ui.grow(),
			scroll = true,
			padding = ui.all(LIST_PAD),
			gap = 2,
		},
	) {
		next_slot := 0
		laid_out_count := 0
		for listed_page in app.pages {
			if !page_matches(listed_page) {
				continue
			}

			dragged := panels.page_dragging && listed_page.id == panels.page_drag

			opens_drop_gap := !dragged && panels.page_dragging && next_slot == panels.page_drop
			if opens_drop_gap {
				next_slot += 1
			}

			slot := next_slot
			if dragged {
				slot = panels.page_drop
			} else {
				next_slot += 1
			}

			place_y := page_place(listed_page.id, f32(slot) * PAGE_ROW_STEP, delta_time)
			if dragged {
				continue
			}

			page_item(listed_page, place_y - f32(laid_out_count) * PAGE_ROW_STEP)
			laid_out_count += 1
		}

		if panels.page_dragging {
			ui.box({width = ui.grow(), height = ui.fixed(PAGE_ROW_H)})
		}
	}

	if panels.page_dragging {
		page_drag_end(top)
	}
}

@(private = "file")
page_item :: proc(listed_page: db.Page, offset_y: f32) {
	is_current := listed_page.id == app.page
	weight: ui.Weight = .Regular
	tone: ui.Tone = .Ink

	field_name := tprintf("page-%d", listed_page.id)

	if ui.focused(field_name) {
		field := ui.Field {
			name    = field_name,
			variant = .Compact,
			weight  = weight,
			pad     = 8,
			style   = .Boxed,
			fill    = theme.SURFACE_RAISED,
			label   = listed_page.name,
			height  = ui.fixed(PAGE_ROW_H),
		}
		typed_name, done := ui.field(listed_page.name, field)
		if done && strings.trim_space(typed_name) != "" {
			new_name := strings.trim_space(typed_name)
			db.rename_page(listed_page.id, new_name)
			for &stored_page in app.pages {
				if stored_page.id == listed_page.id {
					stored_page.name = strings.clone(new_name, swap_alloc(&app.pages_mem))
				}
			}
		}

		return
	}

	menu_open := ui.menu_open("page-menu") && panels.page_menu == listed_page.id
	if ui.open(
		{
			dir = .Row,
			width = ui.grow(),
			height = ui.fixed(PAGE_ROW_H),
			padding = {left = 8, right = 2},
			gap = 4,
			align = .Center,
			radius = theme.RADIUS_MD,
			offset = {0, offset_y},
			key = int(listed_page.id),
			role = "page",
			label = listed_page.name,
		},
	) {
		clicked := ui.clicked()
		if ui.pressed() {
			if platform.state.clicks >= 2 && panels.page_press == listed_page.id {
				ui.focus_field(field_name, listed_page.name)
			} else {
				panels.page_drag = listed_page.id
				panels.page_grab = platform.state.mouse.y - ui.rect().y
			}

			panels.page_press = listed_page.id
		}

		if clicked && !panels.page_dragging && listed_page.id != app.page {
			open_page(listed_page.id)
		}

		hot := ui.hovered() && !panels.page_dragging
		if platform.state.right_pressed && hot {
			panels.page_menu = listed_page.id
			ui.open_menu_at("page-menu", platform.state.mouse)
		}

		row_fill: Color
		if is_current || hot {
			row_fill = theme.SURFACE_RAISED
		}
		ui.fill(row_fill)
		ui.label(listed_page.name, {variant = .Compact, weight = weight, tone = tone, width = ui.grow()})

		if hot || menu_open {
			if ui.open(
				{
					width = ui.fixed(24),
					height = ui.fixed(24),
					radius = 4,
					align = .Center,
					justify = .Center,
					role = "button",
					label = tprintf("Options %s", listed_page.name),
				},
			) {
				if ui.pressed() {
					panels.page_menu = listed_page.id
					ui.open_menu("page-menu")
				}

				options_hot := ui.is_hot()
				if options_hot || menu_open {
					ui.fill(theme.FILL_STRONG)
				}

				more_color := theme.INK_SECONDARY
				if options_hot {
					more_color = theme.INK
				}
				ui.icon(.More, more_color)
			}
		} else {
			ui.gap(24)
		}
	}
}

@(private = "file")
page_place :: proc(id: i64, target_y, delta_time: f32) -> f32 {
	current_y, ok := panels.page_anim[id]
	settled := !panels.page_dragging && ui.time >= panels.page_anim_until
	if !ok || settled {
		panels.page_anim[id] = target_y
		return target_y
	}

	current_y += (target_y - current_y) * (1 - math.exp(-delta_time * PAGE_SETTLE_RATE))
	if abs(current_y - target_y) < 0.5 {
		current_y = target_y
	} else {
		ui.busy = true
	}

	panels.page_anim[id] = current_y
	return current_y
}

@(private = "file")
page_drag_end :: proc(top: f32) {
	dragged_page: db.Page
	for listed_page in app.pages {
		if listed_page.id == panels.page_drag {
			dragged_page = listed_page
		}
	}

	lift := 1 - (1 - panels.page_lift) * (1 - panels.page_lift)
	ghost_w := PANEL_W - 2 * LIST_PAD

	ghost_shadow := theme.Shadow {
		offset = {0, 4 + 6 * lift},
		blur   = 10 + 14 * lift,
		color  = ui.shade(theme.BLACK, u8(50 + 70 * lift)),
	}
	if ui.open(
		{
			float = {to = .Rect, rect = {INSET + LIST_PAD, panels.page_ghost, ghost_w, PAGE_ROW_H}, z = 10},
			dir = .Row,
			width = ui.fixed(ghost_w),
			height = ui.fixed(PAGE_ROW_H),
			padding = {left = 8, right = 28},
			align = .Center,
			radius = theme.RADIUS_MD,
			fill = theme.SURFACE_RAISED,
			shadow = ghost_shadow,
		},
	) {
		ui.label(dragged_page.name, {variant = .Compact, width = ui.grow()})
	}
	platform.state.cursor_want = .Grabbing

	cancel := ui.key(sdl.K_ESCAPE)
	if !platform.state.released && !cancel {
		return
	}

	panels.page_anim[dragged_page.id] = panels.page_ghost - top
	if !cancel {
		db.begin()
		db.move_page(app.project.id, dragged_page.id, panels.page_drop)
		db.project_touch(app.project.id)
		db.commit()
		reload_pages(app.project.id)
	}

	panels.page_anim_until = ui.time + 0.7
	panels.page_drag = 0
	panels.page_dragging = false
	ui.busy = true
}

editor_menus :: proc() {
	if ui.menu("canvas-menu", 176) {
		if ui.item("Make preview", .Image) {
			make_preview()
		}
	}

	if ui.menu("project-menu-editor", 240) {
		if ui.item("Rename project", .Pencil) {
			panels.renaming = true
		}

		if ui.item("Duplicate project", .Copy) {
			duplicate_project(app.project.id)
			toast("Duplicated: it's on the projects page")
		}

		ui.separator()
		if ui.item("Delete project", .Trash, danger = true) {
			open_dialog(.Delete, app.project.id, app.project.name)
		}
	}

	if ui.menu("page-menu") {
		if ui.item("Rename page", .Pencil) {
			for listed_page in app.pages {
				if listed_page.id == panels.page_menu {
					ui.focus_field(tprintf("page-%d", listed_page.id), listed_page.name)
				}
			}
		}

		ui.separator()
		if ui.item("Delete page", .Trash, danger = true) {
			if len(app.pages) <= 1 {
				toast("A project keeps at least one page")
			} else {
				db.begin()
				db.delete_page(panels.page_menu)
				db.project_touch(app.project.id)
				db.commit()
				reload_pages(app.project.id)
				clear_history()
				load_project_designs(app.project.id)
				open_page(app.pages[0].id)
			}
		}
	}

	if ui.menu("zoom", 180) {
		if ui.item("Zoom to fit") {
			fit_view()
		}
		if ui.item("Zoom to selection") {
			zoom_to_selection()
		}

		ui.separator()
		if ui.item("50%") {
			zoom_center(0.5 / render.state.camera.zoom)
		}
		if ui.item("100%") {
			zoom_center(1 / render.state.camera.zoom)
		}
		if ui.item("200%") {
			zoom_center(2 / render.state.camera.zoom)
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

LAYERS_SCROLL :: "layers"

layers_list :: proc() {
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

	scroll_id := ui.id(LAYERS_SCROLL)
	scroll_y := ui.scroll_y(scroll_id)
	view := ui.scroll_view(scroll_id)
	if view.h == 0 {
		view.h = platform.state.h
	}

	hovered_id := ""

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

	if ui.open(
		{
			name = LAYERS_SCROLL,
			width = ui.grow(),
			height = ui.grow(),
			scroll = true,
			padding = {x = LIST_PAD, y = LIST_PAD},
		},
	) {
		rows_top := panels.rows_height
		if first_visible < len(panels.rows) {
			rows_top = panels.rows[first_visible].y
		}

		if rows_top > 0 {
			ui.box({height = ui.fixed(rows_top)})
		}

		rows_bottom := rows_top
		for row_ref, i in panels.rows[first_visible:] {
			if row_ref.y > scroll_y + view.h {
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
			ui.box({height = ui.fixed(panels.rows_height - rows_bottom)})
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
	row_key := int(ui.id(row.id))
	if ui.open({width = ui.grow(), height = ui.fixed(step), key = row_key}) {
		if ui.open(
			{
				dir = .Row,
				width = ui.grow(),
				height = ui.fixed(ROW_H),
				padding = {left = 6 + f32(row.depth) * 16, right = 8},
				gap = 4,
				align = .Center,
				radius = theme.RADIUS_MD,
				role = "layer",
				label = row.name,
			},
		) {
			if ui.pressed() {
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

			selected := is_selected(row.id)
			if selected {
				ui.fill(LAYER_SELECTED)
			} else if ui.hovered() {
				ui.fill(theme.SURFACE_RAISED)
				hovered^ = strings.clone(row.id, tick_alloc())
			}

			if row.has_children {
				expanded := panels.expanded[row.id]

				toggle_verb := "Expand"
				chevron := ui.Icon.Chevron_Right
				chevron_color := theme.FAINT
				if expanded {
					toggle_verb = "Collapse"
					chevron = .Chevron_Down
					chevron_color = theme.MUTED
				}

				if ui.open(
					{
						width = ui.fixed(14),
						height = ui.fixed(16),
						align = .Center,
						justify = .Center,
						role = "button",
						label = tprintf("%s %s", toggle_verb, row.name),
					},
				) {
					if ui.pressed() {
						set_expanded(row.id, !expanded)
					}

					ui.icon(chevron, chevron_color, 14)
				}
			} else {
				ui.gap(14)
			}

			icon, icon_color := layer_icon(row)
			ui.icon(icon, icon_color, 16)
			ui.gap(2)

			tone := ui.Tone.Ink
			if strings.contains_rune(row.id, '/') && !selected {
				tone = .Secondary
			}
			ui.label(row.name, {variant = .Compact, tone = tone, width = ui.grow()})
		}
	}
}

// The web app's layer icons.
layer_icon :: proc(row: Layer_Row) -> (ui.Icon, Color) {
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
	icon:    ui.Icon,
	tooltip: string,
}

// Select and Hand, then undo and redo, in a rail beside the sidebar.
tool_rail :: proc() {
	tools := [?]Tool_Button{{.Move, .Move, "Select  V"}, {.Hand, .Hand, "Hand  H"}}

	rail := floating_panel("tool-rail", rail_rect())
	rail.padding = ui.all(3.5)
	rail.align = .Center
	rail.justify = .Center
	rail.clip = false
	if ui.open(rail) {
		if ui.open({gap = 2}) {
			for button in tools {
				if ui.icon_button(button.icon, button.tooltip, app.tool == button.tool, press = true) {
					app.tool = button.tool
				}
			}
		}

		if ui.open({width = ui.fixed(32), height = ui.fixed(9), align = .Center, justify = .Center}) {
			ui.box({width = ui.fixed(20), height = ui.fixed(1), fill = theme.LINE_SUBTLE})
		}

		if ui.open({gap = 2}) {
			if ui.icon_button(.Undo, "Undo  ⌘Z", enabled = len(app.undo) > 0) {
				undo()
			}

			if ui.icon_button(.Redo, "Redo  ⇧⌘Z", enabled = len(app.redo) > 0) {
				redo()
			}
		}
	}
}

DEFAULT_CANVAS :: u32(0x191a1d)

zoom_control :: proc() {
	if ui.open(
		{
			dir = .Row,
			float = {to = .Window, on = .Bottom_Right, self = .Bottom_Right, offset = {-2, -20}},
			height = ui.fixed(ROW_H),
			align = .Center,
		},
	) {
		zoom_bar := ui.current()
		if ui.icon_button(.Minus, "Zoom out  ⌘-", tip_above = true, press = true, size = ROW_H) {
			zoom_center(1 / ZOOM_STEP)
		}

		if ui.open(
			{
				width = ui.fixed(44),
				height = ui.fixed(ROW_H),
				radius = theme.RADIUS_MD,
				align = .Center,
				justify = .Center,
				role = "button",
				label = "Zoom",
			},
		) {
			if ui.pressed() {
				ui.toggle_menu("zoom", right = true, up = true, anchor = zoom_bar)
			}
			if ui.is_hot() || ui.menu_open("zoom") {
				ui.fill(theme.SURFACE_RAISED)
			}

			zoom_percent := int(render.state.camera.zoom * 100 + 0.5)
			ui.label(tprintf("%d%%", zoom_percent), {variant = .Label, weight = .Medium, tone = .Secondary})
			ui.tooltip("Zoom", true)
		}

		if ui.icon_button(.Plus, "Zoom in  ⌘+", tip_above = true, press = true, size = ROW_H) {
			zoom_center(ZOOM_STEP)
		}
	}
}

menu_frame: i64

canvas_menu :: proc(point: [2]f32) {
	menu_frame = 0
	if ui.over {
		return
	}

	zone, _, picked_id := render.pick(f64(point.x), f64(point.y), "", {})
	if zone == .Node || zone == .Label {
		menu_frame = frame_of_node(picked_id)
	}

	if menu_frame != 0 {
		ui.open_menu_at("canvas-menu", point)
	}
}

make_preview :: proc() {
	db.set_cover(app.project.id, menu_frame)
	toast("This is now the project's preview")
}
