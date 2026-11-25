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

// The editor's chrome, panels floating over the canvas: the sidebar with the project, pages,
// layers and export; Focus/Full, the tool bar and zoom; the inspector on the right. The sidebar
// hides to a pill with the project's name, and Focus hides both panels.

RIGHT_W :: f32(280)
PANEL_INSET :: f32(8)
TITLE_H :: f32(40)

@(private = "file")
LIGHTS_W :: f32(78)

@(private = "file")
SIDEBAR_DEFAULT_W :: f32(280)

@(private = "file")
SIDEBAR_MIN_W :: f32(240)

@(private = "file")
SIDEBAR_MAX_W :: f32(560)

@(private = "file")
CANVAS_MIN_W :: f32(360)

@(private = "file")
PAGES_DEFAULT_H :: f32(328)

@(private = "file")
LAYERS_MIN_H :: f32(200)

@(private = "file")
PAGE_ROW_H :: f32(30)

@(private = "file")
PAGE_ROW_STEP :: f32(32)

@(private = "file")
PAGE_DRAG_THRESHOLD :: 4

@(private = "file")
PAGE_LIFT_SPEED :: 8

@(private = "file")
PAGE_SETTLE_RATE :: 16

@(private = "file")
LAYER_ROW_STEP :: f32(32)

@(private = "file")
FRAME_ROW_STEP :: f32(32)

@(private = "file")
SECTION_HEAD_H :: f32(28)

@(private = "file")
SECTION_LIST_GAP :: f32(8)

@(private = "file")
RESIZING_NONE :: 0

@(private = "file")
RESIZING_SIDEBAR :: 1

@(private = "file")
RESIZING_PAGES :: 2

PANEL_SHADOW :: theme.Shadow{{0, 12}, 32, {0, 0, 0, 90}}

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
	page_menu:          i64,
	renaming:           bool, // the project name in the sidebar is a field
	sidebar_width:      f32, // dragged by its edge, like the web app's split
	pages_height:       f32,
	resizing:           int, // 1 the sidebar's width, 2 the pages' height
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

left_w :: proc() -> f32 {
	if app.focus || app.sidebar_hidden {
		return 0
	}

	return PANEL_INSET + sidebar_w()
}

sidebar_w :: proc() -> f32 {
	if panels.sidebar_width == 0 {
		panels.sidebar_width = SIDEBAR_DEFAULT_W
	}

	widest := max(SIDEBAR_MIN_W, min(SIDEBAR_MAX_W, platform.state.w - RIGHT_W - CANVAS_MIN_W))
	return clamp(panels.sidebar_width, SIDEBAR_MIN_W, widest)
}

right_w :: proc() -> f32 {
	if app.focus {
		return 0
	}

	return PANEL_INSET + RIGHT_W
}

editor_chrome :: proc() {
	if ui.open({name = "canvas-area", width = ui.grow(), height = ui.grow()}) {
		empty_canvas()
		canvas_controls()
	}

	if left_w() > 0 {
		left_panel()
	} else {
		title_pill()
	}

	if right_w() > 0 {
		right_panel()
	}
}

floating_panel :: proc(x, w: f32, name: string) -> ui.Element {
	panel_h := platform.state.h - 2 * PANEL_INSET
	return {
		name = name,
		float = {to = .Rect, rect = {x, PANEL_INSET, w, panel_h}},
		width = ui.fixed(w),
		height = ui.fixed(panel_h),
		fill = theme.CANVAS,
		line = theme.LINE,
		radius = theme.RADIUS_XL,
		shadow = PANEL_SHADOW,
		clip = true,
	}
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

// --- Left: the title bar, pages, layers and export.

home_button :: proc() {
	if ui.open(
		{
			width = ui.fixed(22),
			height = ui.fixed(22),
			radius = 4,
			align = .Center,
			justify = .Center,
			role = "button",
			label = "All projects",
		},
	) {
		if ui.pressed() {
			open_dashboard()
		}

		ui.clickable()
		ui.icon(.Logo, theme.WHITE, 18)
		ui.tooltip("All projects  ⌘W")
	}
}

title_bar :: proc(collapsed: bool) {
	ui.gap(LIGHTS_W - 2)
	home_button()
	ui.gap(4)
	name_max := sidebar_w() - LIGHTS_W - 62
	if collapsed {
		name_max = 240
	}
	project_name(name_max)

	if collapsed {
		ui.gap(12)
		ui.box({width = ui.fixed(1), height = ui.fixed(20), fill = theme.LINE})
		ui.gap(8)
		if ui.icon_button(.Sidebar_Show, "Show sidebar  ⌘\\", size = 28) {
			toggle_sidebar()
		}
		return
	}

	ui.spacer()
	if ui.icon_button(.Sidebar_Hide, "Hide sidebar  ⌘\\", size = 28) {
		toggle_sidebar()
	}
}

title_pill :: proc() {
	if ui.open(
		{
			name = "title-pill",
			float = {to = .Rect, rect = {PANEL_INSET, PANEL_INSET, 0, TITLE_H}},
			dir = .Row,
			height = ui.fixed(TITLE_H),
			padding = {right = 6},
			align = .Center,
			fill = theme.CANVAS,
			line = theme.LINE,
			radius = theme.RADIUS_XL,
			shadow = PANEL_SHADOW,
			drag_window = true,
		},
	) {
		title_bar(collapsed = true)
	}
}

left_panel :: proc() {
	panel_w := sidebar_w()
	if ui.open(floating_panel(PANEL_INSET, panel_w, "sidebar")) {
		if ui.open(
			{
				width = ui.grow(),
				padding = {bottom = 4},
				line = theme.LINE_SUBTLE,
				edges = {.Bottom},
				drag_window = true,
			},
		) {
			if ui.open(
				{
					dir = .Row,
					width = ui.grow(),
					height = ui.fixed(TITLE_H),
					padding = {right = 8},
					align = .Center,
					drag_window = true,
				},
			) {
				title_bar(collapsed = false)
			}
		}

		pages_head()

		if panels.pages_height == 0 {
			panels.pages_height = PAGES_DEFAULT_H
		}

		pages_top := PANEL_INSET + TITLE_H + 5 + 10 + SECTION_HEAD_H + SECTION_LIST_GAP
		pages_max_h := platform.state.h - LAYERS_MIN_H - pages_top - 110
		shown_pages := 0
		for listed_page in app.pages {
			if page_matches(listed_page) {
				shown_pages += 1
			}
		}
		all_pages_h := f32(max(shown_pages, 1)) * PAGE_ROW_STEP - 2 + 10
		list_h := min(all_pages_h, panels.pages_height, max(pages_max_h, 72))
		pages_list(max(list_h, 32))

		if ui.open({width = ui.grow(), height = ui.fixed(1), fill = theme.LINE_SUBTLE}) {
			if ui.open(
				{
					float = {to = .Parent, on = .Left, self = .Left},
					width = ui.fixed(panel_w),
					height = ui.fixed(9),
					cursor = .Resize_NS,
				},
			) {
				if ui.pressed() {
					panels.resizing = RESIZING_PAGES
				}
			}
		}

		if panels.resizing == RESIZING_PAGES {
			platform.state.cursor_want = .Resize_NS
			panels.pages_height = clamp(platform.state.mouse.y - pages_top, 72, max(pages_max_h, 72))

			double_clicked := platform.state.clicks >= 2 && platform.state.pressed
			if double_clicked {
				panels.pages_height = PAGES_DEFAULT_H
			}
		}

		ui.gap(10)
		if ui.open(
			{
				dir = .Row,
				width = ui.grow(),
				height = ui.fixed(SECTION_HEAD_H),
				padding = {left = 18, right = 12},
				align = .Center,
			},
		) {
			ui.label("Layers", {variant = .Compact, weight = .Semibold})
		}
		ui.gap(SECTION_LIST_GAP)

		if len(app.frames) == 0 {
			if ui.open({width = ui.grow(), height = ui.grow(), padding = {left = 18, top = 4}}) {
				ui.label("No layers yet", {variant = .Compact, tone = .Muted})
			}
		} else {
			layers_list()
		}

		export_section()
	}

	if ui.open(
		{
			float = {to = .Rect, rect = {PANEL_INSET + panel_w - 4, PANEL_INSET + 56, 8, platform.state.h - 72}},
			width = ui.fixed(8),
			height = ui.fixed(platform.state.h - 72),
			cursor = .Resize_EW,
		},
	) {
		if ui.pressed() {
			panels.resizing = RESIZING_SIDEBAR
		}
	}

	if panels.resizing == RESIZING_SIDEBAR {
		platform.state.cursor_want = .Resize_EW
		panels.sidebar_width = platform.state.mouse.x - PANEL_INSET
	}

	if platform.state.released && panels.resizing != RESIZING_NONE {
		pref_set("sidebar_w", tprintf("%d", int(sidebar_w())))
		pref_set("pages_h", tprintf("%d", int(panels.pages_height)))
		panels.resizing = RESIZING_NONE
	}
}

@(private = "file")
pages_head :: proc() {
	ui.gap(10)
	head_left: f32 = 18
	if panels.page_search {
		head_left = 10
	}
	if ui.open(
		{
			dir = .Row,
			width = ui.grow(),
			height = ui.fixed(SECTION_HEAD_H),
			padding = {left = head_left, right = 12},
			align = .Center,
		},
	) {
		if panels.page_search {
			if !ui.focused("page-search") {
				ui.focus_field("page-search", panels.page_query)
			}

			search_field := ui.Field {
				name         = "page-search",
				style        = .Bare,
				variant      = .Compact,
				placeholder  = "Search pages",
				keep_on_blur = true,
				height       = ui.fixed(SECTION_HEAD_H),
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

			if ui.icon_button(.Close, "Close search", size = 28) {
				close_page_search()
			}
		} else {
			ui.label("Pages", {variant = .Compact, weight = .Semibold, width = ui.grow()})
			if ui.icon_button(.Search, "Search pages", size = 28) {
				panels.page_search = true
				panels.page_query = ""
			}
		}

		if ui.icon_button(.Plus, "New page", size = 28) {
			close_page_search()
			new_page_name := tprintf("Page %d", len(app.pages) + 1)
			new_page_id := db.create_page(app.project.id, new_page_name)
			reload_pages(app.project.id)
			open_page(new_page_id)
		}
	}
	ui.gap(SECTION_LIST_GAP)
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
			width   = ui.fixed(max(max_w, 120)),
			height  = ui.fixed(28),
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
			width = ui.fit(0, max(max_w, 80)),
			height = ui.fixed(28),
			padding = {left = 4, right = 4},
			gap = 4,
			radius = 6,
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

EXPORT_SCALES :: [3]int{1, 2, 3}

export_section :: proc() {
	if panels.export_scale == 0 {
		panels.export_scale = 2
	}

	frames, selected := export_frames()
	what := "Page"
	if selected {
		what = "Selection"
	}
	noun := "frames"
	if len(frames) == 1 {
		noun = "frame"
	}

	if ui.open(
		{
			width = ui.grow(),
			padding = {left = 16, right = 12, top = 12, bottom = 14},
			gap = 10,
			line = theme.LINE_SUBTLE,
			edges = {.Top},
		},
	) {
		if ui.open({dir = .Row, width = ui.grow(), height = ui.fixed(20), align = .Center}) {
			ui.label("Export", {variant = .Compact, weight = .Semibold, width = ui.grow()})
			ui.label(tprintf("%s · %d %s", what, len(frames), noun), {variant = .Label, tone = .Muted})
		}

		if ui.open({dir = .Row, width = ui.grow(), gap = 6, align = .Center}) {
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
					height = ui.fixed(32),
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
			height = ui.fixed(32),
			padding = {left = 10, right = 8},
			gap = 4,
			align = .Center,
			radius = theme.RADIUS_MD,
			fill = theme.SURFACE,
			line = theme.LINE,
			role = "button",
			label = label,
		},
	) {
		hit = ui.pressed()
		if ui.is_hot() {
			ui.fill(theme.SURFACE_RAISED)
		}
		ui.label(text, {variant = .Label, weight = .Medium, tone = .Secondary})
		ui.icon(.Chevron_Down, theme.MUTED, 12)
	}
	return hit
}

PAGES_SCROLL :: "pages"

pages_list :: proc(list_h: f32) {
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
			height = ui.fixed(list_h),
			scroll = true,
			padding = {x = 8, bottom = 4},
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
	tone: ui.Tone = .Secondary
	if is_current {
		weight = .Medium
		tone = .Ink
	}

	field_name := tprintf("page-%d", listed_page.id)

	if ui.focused(field_name) {
		field := ui.Field {
			name    = field_name,
			variant = .Compact,
			weight  = weight,
			pad     = 10,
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
			padding = {left = 10, right = 4},
			gap = 4,
			align = .Center,
			radius = 6,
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
	ghost_w := sidebar_w() - 16

	weight: ui.Weight = .Regular
	tone: ui.Tone = .Secondary
	if dragged_page.id == app.page {
		weight = .Medium
		tone = .Ink
	}

	ghost_shadow := theme.Shadow {
		offset = {0, 4 + 6 * lift},
		blur   = 10 + 14 * lift,
		color  = ui.shade(theme.BLACK, u8(50 + 70 * lift)),
	}
	if ui.open(
		{
			float = {to = .Rect, rect = {PANEL_INSET + 8, panels.page_ghost, ghost_w, PAGE_ROW_H}, z = 10},
			dir = .Row,
			width = ui.fixed(ghost_w),
			height = ui.fixed(PAGE_ROW_H),
			padding = {left = 10, right = 28},
			align = .Center,
			radius = 6,
			fill = theme.SURFACE_RAISED,
			shadow = ghost_shadow,
		},
	) {
		ui.label(dragged_page.name, {variant = .Compact, weight = weight, tone = tone, width = ui.grow()})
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

	if ui.open({name = LAYERS_SCROLL, width = ui.grow(), height = ui.grow(), scroll = true, padding = {bottom = 8}}) {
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
	row_h: f32 = 30

	row_key := int(ui.id(row.id))
	if ui.open({width = ui.grow(), height = ui.fixed(step), padding = {x = 8}, key = row_key}) {
		if ui.open(
			{
				dir = .Row,
				width = ui.grow(),
				height = ui.fixed(row_h),
				padding = {left = 6 + f32(row.depth) * 16, right = 8},
				gap = 6,
				align = .Center,
				radius = 6,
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
				ui.fill(theme.ACCENT_SOFT)
			} else if ui.hovered() {
				ui.fill(theme.SURFACE_RAISED)
				hovered^ = strings.clone(row.id, tick_alloc())
			}

			if row.has_children {
				expanded := panels.expanded[row.id]

				toggle_verb := "Expand"
				chevron := ui.Icon.Chevron_Right
				if expanded {
					toggle_verb = "Collapse"
					chevron = .Chevron_Down
				}

				if ui.open(
					{
						width = ui.fixed(12),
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

					ui.icon(chevron, theme.MUTED, 12)
				}
			} else {
				ui.gap(12)
			}

			icon, icon_color := layer_icon(row)
			ui.icon(icon, icon_color, 15)

			tone := ui.Tone.Secondary
			weight := ui.Weight.Regular
			if strings.contains_rune(row.id, '/') {
				tone = .Muted
			}
			if selected {
				tone = .Ink
				weight = .Medium
			}
			ui.label(row.name, {variant = .Compact, tone = tone, weight = weight, width = ui.grow()})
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

canvas_controls :: proc() {
	canvas := canvas_rect()

	if ui.open(
		{
			dir = .Row,
			float = {to = .Rect, rect = canvas, on = .Top_Right, self = .Top_Right, offset = {-16, 16}},
			height = ui.fixed(32),
			padding = ui.all(3),
			gap = 2,
			align = .Center,
			radius = 6,
			fill = theme.CANVAS,
			line = theme.LINE,
		},
	) {
		for mode, i in ([2]string{"Focus", "Full"}) {
			is_focus_mode := i == 0
			if ui.open(
				{
					width = ui.fixed(48),
					height = ui.fixed(24),
					radius = 4,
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
				hot := ui.is_hot()
				if active {
					ui.fill(theme.SURFACE_RAISED)
				}

				tone := ui.Tone.Secondary
				if active || hot {
					tone = .Ink
				}
				ui.label(mode, {variant = .Label, tone = tone})

				tooltip := "Show the panels  F"
				if is_focus_mode {
					tooltip = "Hide the panels  F"
				}
				ui.tooltip(tooltip)
			}
		}
	}

	tool_bar(canvas)
	zoom_control(canvas)
}

set_focus :: proc(on: bool) {
	app.focus = on

	pref_value := ""
	if on {
		pref_value = "1"
	}
	pref_set("focus", pref_value)
}

Tool_Button :: struct {
	tool:    Tool,
	icon:    ui.Icon,
	tooltip: string,
}

toolbar_sep :: proc() {
	ui.box({width = ui.fixed(1), height = ui.fixed(18), fill = theme.LINE})
}

// The web app's design toolbar: Select and Hand, then undo and redo.
tool_bar :: proc(canvas: Rect) {
	tools := [?]Tool_Button{{.Move, .Move, "Select  V"}, {.Hand, .Hand, "Hand  H"}}

	if ui.open(
		{
			dir = .Row,
			float = {to = .Rect, rect = canvas, on = .Bottom, self = .Bottom, offset = {0, -16}},
			height = ui.fixed(42),
			padding = {x = 5},
			gap = 4,
			align = .Center,
			surface = .Popover,
		},
	) {
		for button in tools {
			if ui.icon_button(
				button.icon,
				button.tooltip,
				app.tool == button.tool,
				tip_above = true,
				style = .Raised,
				press = true,
			) {
				app.tool = button.tool
			}
		}

		toolbar_sep()

		can_undo := len(app.undo) > 0
		if ui.icon_button(.Undo, "Undo  ⌘Z", enabled = can_undo, tip_above = true, style = .Raised) {
			undo()
		}

		can_redo := len(app.redo) > 0
		if ui.icon_button(.Redo, "Redo  ⇧⌘Z", enabled = can_redo, tip_above = true, style = .Raised) {
			redo()
		}
	}
}

CANVAS_COLORS :: [4]struct {
	label: string,
	hex:   u32,
}{{"Default", 0x22252a}, {"Gray", 0xbdbdbd}, {"Light gray", 0xf5f5f5}, {"White", 0xffffff}}

zoom_control :: proc(canvas: Rect) {
	if ui.open(
		{
			dir = .Row,
			float = {to = .Rect, rect = canvas, on = .Bottom_Right, self = .Bottom_Right, offset = {-16, -16}},
			height = ui.fixed(42),
			padding = {x = 5},
			gap = 4,
			align = .Center,
			surface = .Popover,
		},
	) {
		zoom_bar := ui.current()
		if ui.icon_button(.Minus, "Zoom out  ⌘-", tip_above = true, style = .Raised, press = true) {
			zoom_center(1 / ZOOM_STEP)
		}

		if ui.open(
			{
				width = ui.fixed(48),
				height = ui.fixed(32),
				radius = 6,
				align = .Center,
				justify = .Center,
				role = "button",
				label = "Zoom",
			},
		) {
			if ui.pressed() {
				ui.toggle_menu("zoom", right = true, up = true, anchor = zoom_bar)
			}
			if ui.is_hot() {
				ui.fill(theme.FILL_STRONG)
			}

			zoom_percent := int(render.state.camera.zoom * 100 + 0.5)
			ui.label(tprintf("%d%%", zoom_percent), {variant = .Label, tone = .Secondary})
		}

		if ui.icon_button(.Plus, "Zoom in  ⌘+", tip_above = true, style = .Raised, press = true) {
			zoom_center(ZOOM_STEP)
		}
		toolbar_sep()

		if ui.open(
			{
				width = ui.fixed(32),
				height = ui.fixed(32),
				radius = 6,
				align = .Center,
				justify = .Center,
				role = "button",
				label = "Fit",
			},
		) {
			if ui.pressed() {
				fit_view()
			}
			if ui.is_hot() {
				ui.fill(theme.FILL_STRONG)
			}

			ui.label("FIT", {variant = .Label, tone = .Secondary})
			ui.tooltip("Fit all frames  ⇧1", true)
		}
		toolbar_sep()

		if ui.open(
			{
				width = ui.fixed(32),
				height = ui.fixed(32),
				radius = 6,
				align = .Center,
				justify = .Center,
				role = "button",
				label = "Canvas color",
			},
		) {
			if ui.pressed() {
				ui.toggle_menu("canvas-color", right = true, up = true, anchor = zoom_bar)
			}
			if ui.is_hot() || ui.menu_open("canvas-color") {
				ui.fill(theme.FILL_STRONG)
			}

			swatch := ui.Element {
				width  = ui.fixed(16),
				height = ui.fixed(16),
				radius = 8,
				fill   = render.state.background,
				line   = ui.shade(theme.WHITE, 64),
			}
			ui.box(swatch)
			ui.tooltip("Canvas color", true)
		}
	}

	canvas_color_popover()
}

// The canvas color presets, a popover over the zoom control.
canvas_color_popover :: proc() {
	if ui.popover("canvas-color", 224, gap = 10) {
		if ui.open({height = ui.fixed(18), justify = .Center}) {
			ui.label("Canvas", {variant = .Label, tone = .Secondary})
		}

		if ui.open({dir = .Row, gap = 8}) {
			for preset, i in CANVAS_COLORS {
				preset_color := ui.rgb(preset.hex)
				is_current := render.state.background == preset_color
				if ui.open(
					{
						width = ui.fixed(28),
						height = ui.fixed(28),
						padding = ui.all(2),
						radius = 8,
						key = i,
						role = "button",
						label = preset.label,
					},
				) {
					if ui.clicked() {
						render.state.background = preset_color

						pref_value := ""
						if i != 0 {
							pref_value = tprintf("%06x", preset.hex)
						}
						pref_set("canvas_color", pref_value)
						render.state.dirty = true
					}

					if is_current {
						ui.line(theme.ACCENT)
						ui.line_width(2)
					} else if ui.is_hot() {
						ui.fill(theme.FILL_STRONG)
					}

					swatch := ui.Element {
						width  = ui.grow(),
						height = ui.grow(),
						radius = 12,
						fill   = preset_color,
						line   = ui.shade(theme.WHITE, 64),
					}
					ui.box(swatch)
					ui.tooltip(preset.label)
				}
			}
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
