package designobo

import "core:math"
import "db"
import "platform"
import "render"
import "theme"
import "ui"
import sdl "vendor:sdl3"

// The projects page, laid out like the web app's: a sidebar with the logo and New project; the
// title with search and sort; favorites (starred, dragged into order) above all projects; cards
// that draw each project's largest first-page frame live.

SIDEBAR_W :: f32(248)
CARD_MIN :: f32(220)
GAP :: f32(20)
SEARCH_ID :: "project-search"

Dashboard :: struct {
	menu:              i64, // the project whose menu is open
	sort:              db.Project_Sort,
	favorites:         [dynamic]db.Project, // starred, in order
	favorites_mem:     Swap,
	projects_mem:      Swap,
	pressed_project:   i64,
	dragged_project:   i64,
	dragging:          bool,
	settling:          bool,
	order:             [dynamic]i64,
	start_order:       [dynamic]i64,
	grab_offset:       [2]f32,
	lifted_at:         f64,
	settle_started_at: f64,
	settle_from:       [2]f32,
	settle_to:         [2]f32,
	flip:              map[i64]Flip,
	card_size:         [3]f32,
}

Flip :: struct {
	offset:     [2]f32,
	start_time: f64,
}

REORDER_THRESHOLD :: f32(6)
REORDER_MS :: 0.2
LIFT_MS :: 0.15

dashboard_state: Dashboard

@(private = "file")
DASHBOARD_MAX_CONTENT_W :: f32(1080)

@(private = "file")
DASHBOARD_SIDE_MARGIN :: 48

@(private = "file")
CARD_CAPTION_H :: 49

@(private = "file")
GHOST_TILT_DEGREES :: 3

@(private = "file")
GHOST_LIFT_SCALE :: 0.04

@(private = "file")
EASE_BISECTION_STEPS :: 24

@(private = "file")
SECONDS_PER_MINUTE :: 60

@(private = "file")
SECONDS_PER_HOUR :: 3600

@(private = "file")
SECONDS_PER_DAY :: 86400

@(private = "file")
DAYS_PER_MONTH :: 30

@(private = "file")
DAYS_PER_YEAR :: 365

dashboard_reload :: proc() {
	dashboard_state.favorites = db.list_projects(
		favorites_only = true,
		allocator = swap(&dashboard_state.favorites_mem),
	)
}

dashboard :: proc() {
	main_w := platform.state.w - SIDEBAR_W
	content_w := min(DASHBOARD_MAX_CONTENT_W, main_w - DASHBOARD_SIDE_MARGIN)
	columns := max(int((content_w + GAP) / (CARD_MIN + GAP)), 1)
	card_w := (content_w - GAP * f32(columns - 1)) / f32(columns)
	thumb_h := card_w * 10 / 16
	card_h := thumb_h + CARD_CAPTION_H
	dashboard_state.card_size = {card_w, card_h, thumb_h}

	has_favorites := len(dashboard_state.favorites) > 0
	all_projects_top_padding: f32 = 0
	if has_favorites {
		all_projects_top_padding = 12
	}

	if ui.open({dir = .Row, width = ui.grow(), height = ui.grow()}) {
		dashboard_sidebar()
		if ui.open(
			{
				name = "dash-scroll",
				width = ui.grow(),
				height = ui.grow(),
				fill = theme.SURFACE,
				scroll = true,
				align = .Center,
				padding = {top = 48, bottom = 80},
			},
		) {
			if ui.open({width = ui.fixed(content_w), gap = 28}) {
				dashboard_header()
				if has_favorites {
					if ui.open({width = ui.grow(), gap = 12}) {
						section_title("Favorites")
						favorites_grid(columns)
					}
				}

				if ui.open({width = ui.grow(), gap = 12, padding = {top = all_projects_top_padding}}) {
					if has_favorites {
						section_title("All projects")
					}

					if ui.open({dir = .Row, wrap = true, width = ui.grow(), gap = GAP, line_gap = GAP}) {
						new_project_card()
						for project in app.projects {
							project_card(project, "card")
						}
					}
				}
			}
		}
	}

	ui.box(
		{
			float = {to = .Rect, rect = {SIDEBAR_W, 0, main_w, 40}},
			width = ui.fixed(main_w),
			height = ui.fixed(40),
			drag_window = true,
		},
	)
	favorite_ghost()

	if dialog_state.kind == .None {
		if ui.key(sdl.K_N, {.Cmd}) {
			new_project()
		}
		if ui.key(sdl.K_F, {.Cmd}) {
			palette_open()
		}
	}
}

@(private = "file")
section_title :: proc(title: string) {
	if ui.open({height = ui.fixed(24), align = .Start, justify = .Center}) {
		ui.text(title, {weight = .Semibold})
	}
}

@(private = "file")
dashboard_header :: proc() {
	if ui.open({dir = .Row, width = ui.grow(), align = .End, gap = 8}) {
		if ui.open({width = ui.grow(), gap = 4}) {
			ui.text("Projects", {variant = .Heading, weight = .Heading})

			project_count := len(app.projects)
			plural := "s"
			if project_count == 1 {
				plural = ""
			}
			ui.text(tprintf("%d project%s", project_count, plural), {tone = .Muted})
		}

		search_button()

		sort_label := "Last edited"
		if dashboard_state.sort == .Name {
			sort_label = "Name"
		}
		if ui.button(sort_label, chevron = true, press = true) {
			ui.toggle_menu("sort-menu", right = true)
		}
	}
}

// Opens the ⌘K palette (palette.odin), which finds projects, pages and frames alike.
search_button :: proc() {
	if ui.open(
		{
			dir = .Row,
			width = ui.fixed(240),
			height = ui.fixed(36),
			padding = {left = 12, right = 8},
			gap = 8,
			align = .Center,
			radius = 6,
			role = "button",
			label = "Search",
		},
	) {
		if ui.pressed() {
			palette_open()
		}

		fill_color := theme.CANVAS
		line_color := theme.LINE
		if ui.is_hot() {
			fill_color = theme.SURFACE_RAISED
			line_color = theme.LINE_STRONG
		}

		ui.fill(fill_color)
		ui.line(line_color)
		ui.icon(.Search)
		ui.label("Search", {tone = .Muted, width = ui.grow()})
		ui.kbd("⌘K")
	}
}

@(private = "file")
fav_slot :: proc(i: int) -> Rect {
	grid, _ := ui.rect_of(ui.id("fav-grid"))
	card_w := dashboard_state.card_size[0]
	card_h := dashboard_state.card_size[1]
	columns := max(int((grid.w + GAP) / (card_w + GAP)), 1)

	column := f32(i % columns)
	row := f32(i / columns)
	slot := Rect{grid.x + column * (card_w + GAP), grid.y + row * (card_h + GAP), card_w, card_h}
	return slot
}

favorites_grid :: proc(cols: int) {
	settle_done := ui.time - dashboard_state.settle_started_at >= REORDER_MS
	if dashboard_state.settling && settle_done {
		dashboard_state.dragged_project = 0
		dashboard_state.settling = false
	}

	if dashboard_state.dragged_project == 0 {
		clear(&dashboard_state.order)
		for project in dashboard_state.favorites {
			append(&dashboard_state.order, project.id)
		}
	}

	if dashboard_state.pressed_project != 0 && !platform.state.down {
		dashboard_state.pressed_project = 0
	}

	if dashboard_state.pressed_project != 0 && !dashboard_state.dragging {
		drag := platform.state.mouse - ui.press_at
		drag_distance_squared := drag.x * drag.x + drag.y * drag.y
		if drag_distance_squared >= REORDER_THRESHOLD * REORDER_THRESHOLD {
			for id, i in dashboard_state.order {
				if id != dashboard_state.pressed_project {
					continue
				}

				slot := fav_slot(i)
				dashboard_state.dragged_project = dashboard_state.pressed_project
				dashboard_state.dragging = true
				dashboard_state.settling = false
				dashboard_state.grab_offset = ui.press_at - {slot.x, slot.y}
				dashboard_state.lifted_at = ui.time
				clear(&dashboard_state.start_order)
				append(&dashboard_state.start_order, ..dashboard_state.order[:])
				ui.close_menu()
			}

			dashboard_state.pressed_project = 0
		}
	}

	if dashboard_state.dragging {
		from := -1
		to := -1
		for id, i in dashboard_state.order {
			if id == dashboard_state.dragged_project {
				from = i
			} else if contains(fav_slot(i), platform.state.mouse) {
				to = i
			}
		}

		if from >= 0 && to >= 0 {
			new_order := make([dynamic]i64, tick_alloc())
			append(&new_order, ..dashboard_state.order[:])
			ordered_remove(&new_order, from)
			inject_at(&new_order, to, dashboard_state.dragged_project)
			reorder_favorites(new_order[:], cols)
		}
	}

	if ui.open({name = "fav-grid", dir = .Row, wrap = true, width = ui.grow(), gap = GAP, line_gap = GAP}) {
		for id in dashboard_state.order {
			if id == dashboard_state.dragged_project {
				placeholder := ui.Element {
					width  = ui.fixed(dashboard_state.card_size[0]),
					height = ui.fixed(dashboard_state.card_size[1]),
					key    = int(id),
				}
				ui.paint(placeholder, 0, proc(area: Rect, _: ^int) {
					ui.paint_rect(area, theme.FILL, 8)
					ui.paint_dashed(ui.inset(area, -2), theme.LINE_STRONG, 10, 2)
				})

				if dashboard_state.settling {
					placeholder_rect := ui.last_rect()
					dashboard_state.settle_to = {placeholder_rect.x, placeholder_rect.y}
				}

				continue
			}

			offset: [2]f32
			if flip, ok := dashboard_state.flip[id]; ok {
				progress := (ui.time - flip.start_time) / REORDER_MS
				if progress >= 1 {
					delete_key(&dashboard_state.flip, id)
				} else {
					offset = flip.offset * (1 - ease_standard(f32(progress)))
					ui.busy = true
				}
			}

			for project in dashboard_state.favorites {
				if project.id == id {
					project_card(project, "fav", offset)
				}
			}
		}
	}

	if dashboard_state.dragging && platform.state.released {
		finish_favorite_drag(true, cols)
	} else if dashboard_state.dragging && ui.key(sdl.K_ESCAPE) {
		finish_favorite_drag(false, cols)
	}
}

reorder_favorites :: proc(next: []i64, cols: int) {
	slot_offset :: proc(i, cols: int) -> [2]f32 {
		card_w := dashboard_state.card_size[0]
		card_h := dashboard_state.card_size[1]
		column := f32(i % cols)
		row := f32(i / cols)
		return {column * (card_w + GAP), row * (card_h + GAP)}
	}

	for id, i in dashboard_state.order {
		if id == dashboard_state.dragged_project {
			continue
		}

		visual := slot_offset(i, cols)
		flip, has_flip := dashboard_state.flip[id]
		if has_flip && ui.time - flip.start_time < REORDER_MS {
			progress := f32((ui.time - flip.start_time) / REORDER_MS)
			visual += flip.offset * (1 - ease_standard(progress))
		}

		for next_id, j in next {
			if next_id != id {
				continue
			}

			shift := visual - slot_offset(j, cols)
			if shift != {} {
				dashboard_state.flip[id] = {shift, ui.time}
			}
		}
	}

	clear(&dashboard_state.order)
	append(&dashboard_state.order, ..next)
	ui.busy = true
}

finish_favorite_drag :: proc(commit: bool, cols: int) {
	if !commit {
		reorder_favorites(dashboard_state.start_order[:], cols)
	}

	dashboard_state.settle_from = platform.state.mouse - dashboard_state.grab_offset
	dashboard_state.settle_started_at = ui.time
	dashboard_state.dragging = false
	dashboard_state.settling = true
	ui.busy = true

	changed := false
	index := 0
	for id, i in dashboard_state.order {
		if id == dashboard_state.dragged_project {
			index = i
		}
	}
	for id, i in dashboard_state.start_order {
		if id == dashboard_state.dragged_project {
			changed = i != index
		}
	}

	if commit && changed {
		db.move_favorite(dashboard_state.dragged_project, index)
		dashboard_reload()
	}

	if commit {
		slot := fav_slot(index)
		dashboard_state.settle_to = {slot.x, slot.y}
	}
}

favorite_ghost :: proc() {
	if dashboard_state.dragged_project == 0 {
		return
	}

	project: db.Project
	for candidate in app.projects {
		if candidate.id == dashboard_state.dragged_project {
			project = candidate
		}
	}

	position: [2]f32
	tilt_degrees: f32
	scale: f32
	if dashboard_state.dragging {
		lift_progress := min((ui.time - dashboard_state.lifted_at) / LIFT_MS, 1)
		lift := ease_standard(f32(lift_progress))
		position = platform.state.mouse - dashboard_state.grab_offset
		tilt_degrees = GHOST_TILT_DEGREES * lift
		scale = 1 + GHOST_LIFT_SCALE * lift
		if lift < 1 {
			ui.busy = true
		}
	} else {
		settle_progress := min((ui.time - dashboard_state.settle_started_at) / REORDER_MS, 1)
		settle := ease_standard(f32(settle_progress))
		position = dashboard_state.settle_from + (dashboard_state.settle_to - dashboard_state.settle_from) * settle
		tilt_degrees = GHOST_TILT_DEGREES * (1 - settle)
		scale = 1 + GHOST_LIFT_SCALE * (1 - settle)
		ui.busy = true
	}

	card_w := dashboard_state.card_size[0]
	card_h := dashboard_state.card_size[1]
	thumb_h := dashboard_state.card_size[2]
	center := position + {card_w, card_h} / 2

	tilt_radians := tilt_degrees * math.PI / 180
	cosine := math.cos(tilt_radians)
	sine := math.sin(tilt_radians)
	rotation := render.Mat2{cosine, sine, -sine, cosine}
	inverse := render.Mat2{cosine, -sine, sine, cosine}
	rotated_center := [2]f32 {
		inverse[0] * center.x + inverse[2] * center.y,
		inverse[1] * center.x + inverse[3] * center.y,
	}
	pivot_shift := rotated_center - center

	x := center.x - card_w * scale / 2 + pivot_shift.x
	y := center.y - card_h * scale / 2 + pivot_shift.y
	thumb := Rect{x, y, card_w * scale, thumb_h * scale}
	space := render.Space{rotation, inverse, render.NO_CLIP}
	corner_radius := 8 * scale

	render.state.batch.space = space
	shadow := theme.Shadow {
		offset = {0, 16 * scale},
		blur   = 24 * scale,
		color  = ui.shade(theme.BLACK, 89),
	}
	ui.paint_shadow(thumb, shadow, corner_radius)
	ui.paint_rect(thumb, theme.CANVAS, corner_radius)
	draw_cover(project, thumb, rotation, inverse, corner_radius)
	render.state.batch.space = space
	ui.paint_stroke(thumb, theme.LINE, corner_radius, 1 * scale)

	if project.favorite {
		star := Rect{thumb.x + 8 * scale, thumb.y + 8 * scale, 32 * scale, 32 * scale}
		ui.paint_rect(star, theme.SURFACE_RAISED, 6 * scale)
		ui.paint_icon_in(.Star_Filled, star, theme.WARNING, 16 * scale)
	}

	text_y := thumb.y + thumb.h + 20.5 * scale
	name := project.name
	if project.name == "" {
		name = "Untitled project"
	}

	body := ui.Text {
		weight = .Semibold,
		size   = theme.TYPE_BODY.size * scale,
	}
	ui.paint_text(x, text_y, ui.fit_text(name, thumb.w, body), body)

	meta := tprintf("Design · edited %s", relative_date(project.updated_at))
	meta_style := ui.Text {
		variant = .Label,
		tone    = .Muted,
		size    = theme.TYPE_LABEL.size * scale,
	}
	ui.paint_text(x, text_y + 19.5 * scale, meta, meta_style)
	render.state.batch.space = render.DEVICE_SPACE
}

ease_standard :: proc(t: f32) -> f32 {
	if t <= 0 {
		return 0
	}
	if t >= 1 {
		return 1
	}

	low := f32(0)
	high := f32(1)
	s := t
	for _ in 0 ..< EASE_BISECTION_STEPS {
		s = (low + high) / 2
		u := 1 - s
		x := 3 * u * u * s * 0.2 + s * s * s
		if x < t {
			low = s
		} else {
			high = s
		}
	}

	u := 1 - s
	return 3 * u * s * s + s * s * s
}

dashboard_sidebar :: proc() {
	if ui.open(
		{width = ui.fixed(SIDEBAR_W), height = ui.grow(), fill = theme.CANVAS, line = theme.LINE, edges = {.Right}},
	) {
		if ui.open(
			{
				dir = .Row,
				width = ui.grow(),
				height = ui.fixed(56),
				padding = {left = LOGO.x},
				gap = 17,
				align = .Center,
				drag_window = true,
			},
		) {
			logo_mark()
			ui.label("designobo", {weight = .Heading})
		}

		if ui.open({width = ui.grow(), padding = {left = 12, right = 13, top = 3}, gap = 14}) {
			if ui.button("New project", .Inverse, .Plus, width = ui.grow(), tip = "New project  ⌘N") {
				new_project()
			}

			if ui.open(
				{
					dir = .Row,
					width = ui.grow(),
					height = ui.fixed(32),
					padding = {left = 10},
					gap = 10,
					align = .Center,
					radius = 6,
					fill = theme.SURFACE_RAISED,
				},
			) {
				ui.icon(.Grid, theme.INK)
				ui.label("Projects", {weight = .Medium})
			}
		}
	}
}

// Where the logo sits on every screen, so it stays put when going between them.
LOGO :: Rect{80, 12, 32, 32}

// The logo mark, as the web app's sidebar shows it.
logo_mark :: proc() {
	ui.icon(.Logo, theme.WHITE, LOGO.w)
}

new_project_card :: proc() {
	if ui.open(
		{
			width = ui.fixed(dashboard_state.card_size[0]),
			height = ui.fixed(dashboard_state.card_size[1]),
			role = "card",
			label = "New project",
		},
	) {
		if ui.clicked() {
			new_project()
		}

		line_color := theme.LINE
		icon_color := theme.MUTED
		if ui.is_hot() {
			line_color = theme.LINE_STRONG
			icon_color = theme.INK
		}

		if ui.open(
			{
				width = ui.grow(),
				height = ui.fixed(dashboard_state.card_size[2]),
				radius = 8,
				fill = theme.CANVAS,
				line = line_color,
				dashed = true,
				line_w = 1.5,
				align = .Center,
				justify = .Center,
			},
		) {
			ui.icon(.Plus, icon_color, 24)
		}

		card_caption("New project", "A blank design")
	}
}

@(private = "file")
card_caption :: proc(name, meta: string) {
	if ui.open({width = ui.grow(), padding = {top = 10}}) {
		ui.label(name, {weight = .Semibold, width = ui.grow()})
		ui.label(meta, {variant = .Label, tone = .Muted, width = ui.grow()})
	}
}

// One project's card; kind keeps its copy among favorites apart from the one in all projects.
project_card :: proc(project: db.Project, kind: string, offset := [2]f32{}) {
	name := project.name
	if project.name == "" {
		name = "Untitled project"
	}

	cursor := ui.Cursor.Pointer
	if dashboard_state.dragging {
		cursor = .Default
	}

	if ui.open(
		{
			width = ui.fixed(dashboard_state.card_size[0]),
			height = ui.fixed(dashboard_state.card_size[1]),
			offset = offset,
			key = int(project.id),
			role = "project",
			label = name,
			cursor = cursor,
		},
	) {
		if ui.clicked() && !dashboard_state.dragging {
			open_project(project.id)
		}

		if kind == "fav" && ui.pressed() {
			if dashboard_state.settling {
				dashboard_state.dragged_project = 0
				dashboard_state.settling = false
			}
			dashboard_state.pressed_project = project.id
		}

		hot := ui.hovered() && !dashboard_state.dragging
		if platform.state.right_pressed && ui.hovered() {
			dashboard_state.menu = project.id
			ui.open_menu_at("project-menu", platform.state.mouse)
		}

		menu_open := ui.menu_open("project-menu") && dashboard_state.menu == project.id

		line_color := theme.LINE
		if hot {
			line_color = theme.LINE_STRONG
		}

		if ui.open(
			{
				dir = .Row,
				width = ui.grow(),
				height = ui.fixed(dashboard_state.card_size[2]),
				padding = ui.all(8),
				radius = 8,
				fill = theme.CANVAS,
				line = line_color,
			},
		) {
			ui.background(project, proc(area: Rect, project: ^db.Project) {
				draw_cover(project^, area)
			})

			if hot || project.favorite || menu_open {
				star_button(project)
			}

			ui.spacer()

			if hot || menu_open {
				options_label := tprintf("Options %s", project.name)
				if card_button(.More, options_label, menu_open, press = true) {
					dashboard_state.menu = project.id
					ui.open_menu("project-menu", right = true)
				}
			}
		}

		meta := tprintf("Design · edited %s", relative_date(project.updated_at))
		card_caption(name, meta)
	}
}

@(private = "file")
star_button :: proc(project: db.Project) {
	action := "Star"
	if project.favorite {
		action = "Unstar"
	}

	if ui.open(
		{
			width = ui.fixed(32),
			height = ui.fixed(32),
			radius = 6,
			align = .Center,
			justify = .Center,
			role = "button",
			label = tprintf("%s %s", action, project.name),
		},
	) {
		if ui.clicked() {
			db.set_favorite(project.id, !project.favorite)
			for &listed in app.projects {
				if listed.id == project.id {
					listed.favorite = !project.favorite
				}
			}
			dashboard_reload()
		}

		hot := ui.is_hot()

		fill_color := ui.shade(theme.CANVAS, 217)
		if project.favorite || hot {
			fill_color = theme.SURFACE_RAISED
		}
		ui.fill(fill_color)

		if project.favorite {
			ui.icon(.Star_Filled, theme.WARNING)
		} else {
			icon_color := theme.MUTED
			if hot {
				icon_color = theme.INK
			}
			ui.icon(.Star, icon_color)
		}

		tooltip := "Add to favorites"
		if project.favorite {
			tooltip = "Remove from favorites"
		}
		ui.tooltip(tooltip)
	}
}

@(private = "file")
card_button :: proc(icon: ui.Icon, label: string, on: bool, press := false) -> bool {
	hit := false
	if ui.open(
		{
			width = ui.fixed(32),
			height = ui.fixed(32),
			radius = 6,
			align = .Center,
			justify = .Center,
			role = "button",
			label = label,
		},
	) {
		if press {
			hit = ui.pressed()
		} else {
			hit = ui.clicked()
		}

		hot := ui.is_hot() || on

		fill_color := ui.shade(theme.CANVAS, 217)
		icon_color := theme.MUTED
		if hot {
			fill_color = theme.SURFACE_RAISED
			icon_color = theme.INK
		}

		ui.fill(fill_color)
		ui.icon(icon, icon_color)
	}

	return hit
}

dashboard_menus :: proc() {
	if ui.menu("project-menu", 176) {
		if ui.item("Rename project") {
			for project in app.projects {
				if project.id == dashboard_state.menu {
					open_dialog(.Rename, project.id, project.name)
				}
			}
		}

		if ui.item("Duplicate project") {
			duplicate_project(dashboard_state.menu)
			open_dashboard()
		}

		if ui.item("Delete project", danger = true) {
			for project in app.projects {
				if project.id == dashboard_state.menu {
					open_dialog(.Delete, project.id, project.name)
				}
			}
		}
	}

	if ui.menu("sort-menu", 176) {
		for label, i in ([2]string{"Last edited", "Name"}) {
			if ui.item(label, checked = int(dashboard_state.sort) == i) {
				dashboard_state.sort = db.Project_Sort(i)

				sort_pref := ""
				if i == 1 {
					sort_pref = "name"
				}
				pref_set("sort", sort_pref)

				open_dashboard()
			}
		}
	}
}

// The project's largest first-page frame, filling the card's width from its top like the web
// app's thumbnails.
draw_cover :: proc(
	project: db.Project,
	box: Rect,
	rotation := render.MAT2_IDENTITY,
	inverse := render.MAT2_IDENTITY,
	radius: f32 = 8,
) {
	slot := render.frame_slot(tprintf("cover%d", project.id))
	if slot < 0 {
		icon_rect := Rect{box.x, box.y + box.h / 2 - 22, box.w, 16}
		ui.paint_icon_in(.Image, icon_rect, theme.MUTED)

		message := "No preview yet"
		meta := ui.Text {
			variant = .Label,
			tone    = .Muted,
		}
		message_x := box.x + (box.w - ui.measure(message, meta)) / 2
		ui.paint_text(message_x, box.y + box.h / 2 + 8, message, meta)
		return
	}

	drawn_frame := &render.state.frames[slot]
	if len(drawn_frame.nodes) == 0 {
		return
	}

	root_box := drawn_frame.nodes[0].box
	if root_box.w <= 0 || root_box.h <= 0 {
		return
	}

	scale := box.w / root_box.w
	if root_box.h * scale < box.h {
		scale = min(box.h / root_box.h, box.w / root_box.w)
	}

	drawn_w := root_box.w * scale
	pixel_ratio := ui.pixel_ratio()
	offset_x := (box.x + (box.w - drawn_w) / 2) * pixel_ratio - root_box.x * scale * pixel_ratio
	offset_y := box.y * pixel_ratio - root_box.y * scale * pixel_ratio

	transform := render.Xform {
		offset_x = offset_x,
		offset_y = offset_y,
		scale    = scale * pixel_ratio,
		scale_y  = scale * pixel_ratio,
	}

	view := render.Rect{box.x * pixel_ratio, box.y * pixel_ratio, box.w * pixel_ratio, box.h * pixel_ratio}
	clip := [4]f32{view.x, view.y, view.w, view.h}
	corner_radius := radius * pixel_ratio
	if rotation != render.MAT2_IDENTITY {
		transform = render.xform_mul(render.mat2_xform(rotation), transform)
		view = {0, 0, platform.state.w * pixel_ratio, platform.state.h * pixel_ratio}
	}

	radii := [4]f32{corner_radius, corner_radius, corner_radius, corner_radius}
	render.draw_frame(drawn_frame, transform, view, clip = clip, radii = radii, clip_xf = inverse)
}

time_ago :: proc(unix_time: i64) -> string {
	elapsed := db.now_unix() - unix_time
	switch {
	case elapsed < SECONDS_PER_MINUTE:
		return "just now"
	case elapsed < SECONDS_PER_HOUR:
		return tprintf("%dm ago", elapsed / SECONDS_PER_MINUTE)
	case elapsed < SECONDS_PER_DAY:
		return tprintf("%dh ago", elapsed / SECONDS_PER_HOUR)
	case elapsed < SECONDS_PER_DAY * DAYS_PER_MONTH:
		return tprintf("%dd ago", elapsed / SECONDS_PER_DAY)
	}

	return tprintf("%dmo ago", elapsed / (SECONDS_PER_DAY * DAYS_PER_MONTH))
}

// "today", "yesterday", "3 weeks ago": calendar days, as the web app's cards count them.
relative_date :: proc(unix_time: i64) -> string {
	days := int(db.now_unix() / SECONDS_PER_DAY - unix_time / SECONDS_PER_DAY)
	if days <= 0 {
		return "today"
	}
	if days == 1 {
		return "yesterday"
	}

	count := days
	unit := "day"

	switch {
	case days >= DAYS_PER_YEAR:
		count = days / DAYS_PER_YEAR
		unit = "year"
	case days >= DAYS_PER_MONTH:
		count = days / DAYS_PER_MONTH
		unit = "month"
	case days >= 7:
		count = days / 7
		unit = "week"
	}

	plural := "s"
	if count == 1 {
		plural = ""
	}

	return tprintf("%d %s%s ago", count, unit, plural)
}

new_project :: proc() {
	id, _ := db.create_project("Untitled project")
	app.projects = db.list_projects(sort = dashboard_state.sort, allocator = swap(&dashboard_state.projects_mem))
	open_project(id)
}

duplicate_project :: proc(id: i64) {
	context.allocator = tick_alloc()
	db.begin()
	new_project_id, pages := db.copy_project(id)

	if err := copy_designs(id, new_project_id, pages); err != "" {
		db.rollback()
		toast(tprintf("Can't duplicate: %s", err))
		return
	}

	db.commit()
}
