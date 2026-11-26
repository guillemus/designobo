package designobo

import "../vendor/doui"
import "core:math"
import "db"
import "look"
import "platform"
import "render"
import "theme"

// The projects page, laid out like the web app's: a sidebar with the logo and New project; the
// title with search and sort; favorites (starred, dragged into order) above all projects; cards
// that draw each project's largest first-page frame live.

TOP_BAR_H :: 2 * TRAFFIC_LIGHTS_Y
TOP_BAR_SEARCH_W :: f32(440)
CARD_MIN :: f32(220)
GAP :: f32(20)
SEARCH_ID :: "project-search"

Dashboard :: struct {
	sort:            db.Project_Sort,
	favorites:       [dynamic]db.Project, // starred, in order
	favorites_mem:   Swap,
	projects_mem:    Swap,
	dragged_project: i64,
	lifted_at:       f64,
	card_size:       [3]f32,
	fav_grid:        doui.Id,
}

REORDER_MS :: 0.2
LIFT_MS :: 0.15

dashboard_state: Dashboard

@(private = "file")
DASHBOARD_MAX_CONTENT_W :: f32(1360)

@(private = "file")
DASHBOARD_SIDE_MARGIN :: 40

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
	main_w := platform.state.w
	content_w := min(DASHBOARD_MAX_CONTENT_W, main_w - DASHBOARD_SIDE_MARGIN * 2)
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

	ctx := &doui_host.ctx
	screen := doui.Box {
		width  = doui.fixed(platform.state.w),
		height = doui.fixed(platform.state.h),
	}
	if doui.column(ctx, screen) {
		dashboard_top_bar()
		scroll_box := doui.Box {
			width = doui.grow(),
			height = doui.grow(),
			fill = theme.SURFACE,
			align = .Center,
			padding = {top = 32, bottom = 80},
		}
		if doui.scroll(ctx, scroll_box, smooth = doui_host.smooth) {
			if doui.column(ctx, {width = doui.fixed(content_w), gap = 24}) {
				dashboard_header()
				work_banner()
				if has_favorites {
					if doui.column(ctx, {width = doui.grow(), gap = 12}) {
						section_title("Favorites")
						favorites_grid()
					}
				}

				if doui.column(ctx, {width = doui.grow(), gap = 12, padding = {top = all_projects_top_padding}}) {
					if has_favorites {
						section_title("All projects")
					}

					if doui.row(ctx, {width = doui.grow(), wrap = true, gap = GAP, row_gap = GAP}) {
						new_project_card()
						for project in app.projects {
							project_card(project)
						}
					}
				}
			}
		}
	}

	favorite_ghost()

	if dialog_state.kind == .None && !license_ui.settings {
		if doui.key_pressed(ctx, .N, {.Cmd}) {
			new_project()
		}
		if doui.key_pressed(ctx, .F, {.Cmd}) {
			palette_open()
		}
	}
}

@(private = "file")
dashboard_top_bar :: proc() {
	ctx := &doui_host.ctx
	dk_drag_window({0, 0, platform.state.w, TOP_BAR_H})
	top_bar := doui.Box {
		width = doui.grow(),
		height = doui.fixed(TOP_BAR_H),
		padding = {bottom = hairline()},
		fill = theme.CANVAS,
		border = theme.LINE_SUBTLE,
		border_sides = {bottom = hairline()},
	}
	if doui.column(ctx, top_bar) {
		bar := doui.Box {
			width = doui.grow(),
			height = doui.grow(),
			padding = {left = logo_x(), right = 16},
			align = .Center,
		}
		if doui.row(ctx, bar) {
			side_w := max((platform.state.w - logo_x() - 16 - TOP_BAR_SEARCH_W) / 2, 0)
			if doui.row(ctx, {width = doui.fixed(side_w), gap = 17, align = .Center}) {
				dk_icon(.Logo, theme.WHITE, LOGO_SIZE)
				_ = dk_label("designobo", {weight = .Heading})
			}

			search_button(TOP_BAR_SEARCH_W)

			if doui.row(ctx, {width = doui.fixed(side_w), gap = 10, align = .Center, justify = .End}) {
				license_pill()
			}
		}
	}
}

@(private = "file")
section_title :: proc(title: string) {
	if doui.column(&doui_host.ctx, {height = doui.fixed(24), justify = .Center}) {
		_ = dk_text(title, {weight = .Semibold})
	}
}

@(private = "file")
dashboard_header :: proc() {
	ctx := &doui_host.ctx
	if doui.row(ctx, {width = doui.grow(), align = .Center, gap = 8}) {
		if doui.column(ctx, {width = doui.grow()}) {
			_ = dk_text("Projects", {variant = .Heading, weight = .Heading})
		}

		sort_label := "Last edited"
		if dashboard_state.sort == .Name {
			sort_label = "Name"
		}
		pressed := dk_button(sort_label, chevron = true, press = true)
		sort_button := ctx.last_id
		sort_menu := doui.sub_id(sort_button, 1)
		if pressed {
			doui.toggle_menu(ctx, sort_menu)
		}
		if doui.menu(ctx, {}, {id = sort_menu, anchor = sort_button, width = 176, align = .End}) {
			sort_menu_items()
		}
	}
}

// Opens the ⌘K palette (palette.odin), which finds projects, pages and frames alike.
search_button :: proc(width: f32 = 240) {
	ctx := &doui_host.ctx
	id := doui.make_id(ctx, #location())
	result := doui.interact(ctx, id)
	if result.pressed && ctx.pointer.pressed[.Left] {
		palette_open()
	}

	box := doui.Box {
		dir = .Row,
		width = doui.fixed(width),
		height = doui.fixed(36),
		padding = {left = 12, right = 8},
		gap = 8,
		align = .Center,
		radius = 6,
		fill = theme.CANVAS,
		border = theme.LINE,
		border_width = 1,
		hover = {fill = theme.SURFACE_RAISED, border = theme.LINE_STRONG},
		clickable = true,
		cursor = .Pointer,
		role = .Button,
		label = "Search",
	}
	doui.enter_node(ctx, id, box)
	dk_icon(.Search)
	_ = dk_label("Search projects", {tone = .Muted, width = doui.grow()})
	dk_kbd("⌘K")
	doui.leave(ctx)
}

favorites_grid :: proc() {
	ctx := &doui_host.ctx
	grid := doui.Box {
		dir     = .Row,
		wrap    = true,
		width   = doui.grow(),
		gap     = GAP,
		row_gap = GAP,
	}
	order: doui.Reorder
	if doui.reorder(ctx, &order, grid, {threshold = 6, free = true, cancel_outside = true}) {
		grid_node := doui.current_node(ctx)
		dashboard_state.fav_grid = grid_node.id
		grid_node.draw = favorite_slot_draw
		for project, index in dashboard_state.favorites {
			project_card(project, index)
		}
	}
	if order.moved {
		db.move_favorite(dashboard_state.favorites[order.from].id, order.to)
		dashboard_reload()
	}
}

@(private = "file")
favorite_slot_draw :: proc(ctx: ^doui.Context, grid: ^doui.Node) {
	if !ctx.drag.active {
		return
	}
	for node in ctx.nodes {
		if node.id == ctx.drag.source && node.parent >= 0 && ctx.nodes[node.parent].id == grid.id {
			host := new(Doui_Host_Draw, tick_alloc())
			host.draw = proc(area: Rect, _: rawptr) {
				look.paint_rect(area, theme.FILL, 8)
				look.paint_dashed(look.inset(area, -2), theme.LINE_STRONG, 10, 2)
			}
			doui.draw_host(ctx, {node.x, node.y, node.w, node.h}, host)
		}
	}
}

favorite_ghost :: proc() {
	ctx := &doui_host.ctx
	drag, dragging := doui.dragging(ctx, doui.Reorder_Drag)
	if !dragging || drag.list != dashboard_state.fav_grid || drag.index >= len(dashboard_state.favorites) {
		dashboard_state.dragged_project = 0
		return
	}

	project := dashboard_state.favorites[drag.index]
	if dashboard_state.dragged_project != project.id {
		dashboard_state.dragged_project = project.id
		dashboard_state.lifted_at = clock.time
	}

	clock.busy = true
	if doui.drag_preview(ctx, {lift = {radius = 8}}) {
		ghost := new(db.Project, tick_alloc())
		ghost^ = project
		dk_host({width = doui.grow(), height = doui.grow()}, proc(area: Rect, data: rawptr) {
				draw_favorite_ghost((^db.Project)(data)^, area)
			}, ghost)
	}
}

draw_favorite_ghost :: proc(project: db.Project, area: Rect) {
	lift_progress := min((clock.time - dashboard_state.lifted_at) / LIFT_MS, 1)
	lift := ease_standard(f32(lift_progress))
	position := [2]f32{area.x, area.y}
	tilt_degrees := GHOST_TILT_DEGREES * lift
	scale := 1 + GHOST_LIFT_SCALE * lift
	if lift < 1 {
		clock.busy = true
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
		color  = look.shade(theme.BLACK, 89),
	}
	look.paint_shadow(thumb, shadow, corner_radius)
	look.paint_rect(thumb, theme.CANVAS, corner_radius)
	draw_cover(project, thumb, rotation, inverse, corner_radius)
	render.state.batch.space = space
	look.paint_stroke(thumb, theme.LINE, corner_radius, 1 * scale)

	if project.favorite {
		star := Rect{thumb.x + 8 * scale, thumb.y + 8 * scale, 32 * scale, 32 * scale}
		look.paint_rect(star, theme.SURFACE_RAISED, 6 * scale)
		look.paint_icon_in(.Star_Filled, star, theme.WARNING, 16 * scale)
	}

	text_y := thumb.y + thumb.h + 20.5 * scale
	name := project.name
	if project.name == "" {
		name = "Untitled project"
	}

	body := look.Text {
		weight = .Semibold,
		size   = theme.TYPE_BODY.size * scale,
	}
	if _, ready := look.paint_text(x, text_y, look.fit_text(name, thumb.w, body), body); !ready {
		clock.busy = true
	}

	meta := tprintf("Design · edited %s", relative_date(project.updated_at))
	meta_style := look.Text {
		variant = .Label,
		tone    = .Muted,
		size    = theme.TYPE_LABEL.size * scale,
	}
	if _, ready := look.paint_text(x, text_y + 19.5 * scale, meta, meta_style); !ready {
		clock.busy = true
	}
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

// The traffic lights' vertical centre, fixed by the window's title bar. Top bars centre on it.
TRAFFIC_LIGHTS_Y :: f32(26)

LOGO_SIZE :: f32(32)

// Where the logo sits on every screen, so it stays put when going between them.
logo_x :: proc() -> f32 {
	return platform.state.traffic_lights_x + 16
}

new_project_card :: proc() {
	ctx := &doui_host.ctx
	id := doui.make_id(ctx, #location())
	result := doui.interact(ctx, id)
	if result.clicked {
		new_project()
	}

	card := doui.Box {
		width     = doui.fixed(dashboard_state.card_size[0]),
		height    = doui.fixed(dashboard_state.card_size[1]),
		clickable = true,
		cursor    = .Pointer,
		role      = .Group,
		label     = "New project",
		role_name = "card",
	}
	doui.enter_node(ctx, id, card)

	line_color := theme.LINE
	icon_color := theme.MUTED
	if result.hovered {
		line_color = theme.LINE_STRONG
		icon_color = theme.INK
	}

	thumb := doui.Box {
		width        = doui.grow(),
		height       = doui.fixed(dashboard_state.card_size[2]),
		align        = .Center,
		justify      = .Center,
		radius       = 8,
		fill         = theme.CANVAS,
		border       = line_color,
		border_width = 1.5,
		border_style = .Dashed,
	}
	if doui.column(ctx, thumb) {
		dk_icon(.Plus, icon_color, 24)
	}

	card_caption("New project", "A blank design")
	doui.leave(ctx)
}

@(private = "file")
card_caption :: proc(name, meta: string) {
	if doui.column(&doui_host.ctx, {width = doui.grow(), padding = {top = 10}}) {
		_ = dk_label(name, {weight = .Semibold, width = doui.grow()})
		_ = dk_label(meta, {variant = .Label, tone = .Muted, width = doui.grow()})
	}
}

@(private = "file")
Card_Cover :: struct {
	project: db.Project,
	line:    Color,
}

// One project's card; fav_index places it among favorites, where it drags into order.
project_card :: proc(project: db.Project, fav_index := -1) {
	ctx := &doui_host.ctx
	name := project.name
	if project.name == "" {
		name = "Untitled project"
	}

	_, dragging := doui.dragging(ctx, doui.Reorder_Drag)
	card := doui.Box {
		width     = doui.fixed(dashboard_state.card_size[0]),
		height    = doui.fixed(dashboard_state.card_size[1]),
		clickable = true,
		cursor    = dragging ? .Default : .Pointer,
		role      = .Group,
		label     = name,
		role_name = "project",
		key       = u64(project.id),
	}

	card_idx: i32 = -1
	if fav_index >= 0 {
		card.transition = {
			duration   = REORDER_MS,
			ease       = doui.Ease_Proc(ease_standard),
			properties = {.Position},
		}
		if doui.reorder_item(ctx, fav_index, card) {
			card_idx = card_body(project, name, dragging)
		}
	} else if doui.column(ctx, card) {
		card_idx = card_body(project, name, dragging)
	}

	ctx.last_id = ctx.nodes[card_idx].id
	ctx.last_node = card_idx
	if doui.context_menu(ctx, {id = doui.sub_id(ctx.last_id, 2), width = 176}) {
		project_menu_items(project)
	}
}

@(private = "file")
card_body :: proc(project: db.Project, name: string, dragging: bool) -> i32 {
	ctx := &doui_host.ctx
	card_idx := ctx.stack[len(ctx.stack) - 1]
	id := ctx.nodes[card_idx].id
	result := doui.interact(ctx, id)
	if result.clicked {
		open_project(project.id)
	}

	hot := result.hovered && !dragging
	options_menu := doui.sub_id(id, 1)
	menu_open := doui.menu_open(ctx, options_menu) || doui.menu_open(ctx, doui.sub_id(id, 2))

	line_color := theme.LINE
	if hot {
		line_color = theme.LINE_STRONG
	}

	thumb := doui.Box {
		dir     = .Row,
		width   = doui.grow(),
		height  = doui.fixed(dashboard_state.card_size[2]),
		padding = doui.all(8),
		radius  = 8,
		fill    = theme.CANVAS,
	}
	if doui.row(ctx, thumb) {
		cover := new(Card_Cover, tick_alloc())
		cover^ = {project, line_color}
		dk_background(doui.current_node(ctx), proc(area: Rect, data: rawptr) {
				cover := (^Card_Cover)(data)
				draw_cover(cover.project, area)
				look.paint_stroke(area, cover.line, 8)
			}, cover)

		if hot || project.favorite || menu_open {
			star_button(project)
		}

		doui.spacer(ctx)

		if hot || menu_open {
			options_label := tprintf("Options %s", project.name)
			if card_button(.More, options_label, menu_open, press = true) {
				doui.toggle_menu(ctx, options_menu)
			}
			if doui.menu(ctx, {}, {id = options_menu, anchor = ctx.last_id, width = 176, align = .End}) {
				project_menu_items(project)
			}
		}
	}

	meta := tprintf("Design · edited %s", relative_date(project.updated_at))
	card_caption(name, meta)
	return card_idx
}

@(private = "file")
star_button :: proc(project: db.Project) {
	ctx := &doui_host.ctx
	action := "Star"
	if project.favorite {
		action = "Unstar"
	}

	id := doui.make_id(ctx, #location())
	result := doui.interact(ctx, id)
	if result.clicked {
		db.set_favorite(project.id, !project.favorite)
		for &listed in app.projects {
			if listed.id == project.id {
				listed.favorite = !project.favorite
			}
		}
		dashboard_reload()
	}

	fill_color := look.shade(theme.CANVAS, 217)
	if project.favorite || result.hovered {
		fill_color = theme.SURFACE_RAISED
	}
	box := doui.Box {
		width     = doui.fixed(32),
		height    = doui.fixed(32),
		radius    = 6,
		align     = .Center,
		justify   = .Center,
		fill      = fill_color,
		clickable = true,
		cursor    = .Pointer,
		role      = .Button,
		label     = tprintf("%s %s", action, project.name),
	}
	doui.enter_node(ctx, id, box)
	if project.favorite {
		dk_icon(.Star_Filled, theme.WARNING)
	} else {
		icon_color := theme.MUTED
		if result.hovered {
			icon_color = theme.INK
		}
		dk_icon(.Star, icon_color)
	}
	doui.leave(ctx)

	tooltip := "Add to favorites"
	if project.favorite {
		tooltip = "Remove from favorites"
	}
	dk_tooltip(tooltip, id)
}

@(private = "file")
card_button :: proc(icon: look.Icon, label: string, on: bool, press := false) -> bool {
	ctx := &doui_host.ctx
	id := doui.make_id(ctx, #location())
	result := doui.interact(ctx, id)
	hit := result.clicked
	if press {
		hit = result.pressed && ctx.pointer.pressed[.Left]
	}

	hot := result.hovered || on
	fill_color := look.shade(theme.CANVAS, 217)
	icon_color := theme.MUTED
	if hot {
		fill_color = theme.SURFACE_RAISED
		icon_color = theme.INK
	}

	box := doui.Box {
		width     = doui.fixed(32),
		height    = doui.fixed(32),
		radius    = 6,
		align     = .Center,
		justify   = .Center,
		fill      = fill_color,
		clickable = true,
		cursor    = .Pointer,
		role      = .Button,
		label     = label,
	}
	doui.enter_node(ctx, id, box)
	dk_icon(icon, icon_color)
	doui.leave(ctx)
	ctx.last_id = id
	return hit
}

@(private = "file")
project_menu_items :: proc(project: db.Project) {
	ctx := &doui_host.ctx
	if doui.menu_item(ctx, "Rename project") {
		open_dialog(.Rename, project.id, project.name)
	}

	if doui.menu_item(ctx, "Duplicate project") {
		duplicate_project(project.id)
		open_dashboard()
	}

	if doui.menu_item(ctx, "Delete project", {danger = true}) {
		open_dialog(.Delete, project.id, project.name)
	}
}

@(private = "file")
sort_menu_items :: proc() {
	for label, i in ([2]string{"Last edited", "Name"}) {
		if doui.menu_item(&doui_host.ctx, label, {checked = int(dashboard_state.sort) == i, key = u64(i)}) {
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
		look.paint_icon_in(.Image, icon_rect, theme.MUTED)

		message := "No preview yet"
		meta := look.Text {
			variant = .Label,
			tone    = .Muted,
		}
		message_x := box.x + (box.w - look.measure(message, meta)) / 2
		if _, ready := look.paint_text(message_x, box.y + box.h / 2 + 8, message, meta); !ready {
			clock.busy = true
		}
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
	pixel_ratio := look.pixel_ratio()
	offset_x := (box.x + (box.w - drawn_w) / 2) * pixel_ratio - root_box.x * scale * pixel_ratio
	offset_y := box.y * pixel_ratio - root_box.y * scale * pixel_ratio

	transform := render.Xform {
		offset_x = offset_x,
		offset_y = offset_y,
		scale    = scale * pixel_ratio,
		scale_y  = scale * pixel_ratio,
	}

	view := render.Rect{box.x * pixel_ratio, box.y * pixel_ratio, box.w * pixel_ratio, box.h * pixel_ratio}
	outer := look.device_clip()
	bounds := render.rect_intersect(view, {outer.x, outer.y, outer.z, outer.w})
	clip := [4]f32{bounds.x, bounds.y, bounds.w, bounds.h}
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
