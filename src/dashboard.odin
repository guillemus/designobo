package designobo

import "app:db"
import "app:design"
import "app:look"
import "app:platform"
import "app:render"
import "app:theme"
import "core:math"
import "core:slice"
import "libs:dui"

// The home page, laid out like the web app's: the top bar with the logo and search; Projects and
// Themes tabs with sort; favorites (starred, dragged into order) above all projects; cards that
// draw each project's largest first-page frame live, or a theme's own colors, font and corners.

TOP_BAR_H :: 2 * TRAFFIC_LIGHTS_Y
TOP_BAR_SEARCH_W :: f32(440)
CARD_MIN :: f32(220)
GAP :: f32(20)
SEARCH_ID :: "project-search"

Dashboard_View :: enum u8 {
	Projects,
	Themes,
}

Theme_Item :: struct {
	id:         i64,
	preset:     int,
	name:       string,
	vars:       design.Theme,
	uses:       int,
	updated_at: i64,
	favorite:   bool,
}

Card_Item :: union {
	db.Project,
	Theme_Item,
}

Dashboard :: struct {
	view:            Dashboard_View,
	sort:            db.Project_Sort,
	themes:          [dynamic]Theme_Item,
	themes_mem:      Swap,
	favorites:       [dynamic]db.Project, // starred, in order
	favorites_mem:   Swap,
	theme_favorites: [dynamic]Theme_Item,
	theme_fav_mem:   Swap,
	projects_mem:    Swap,
	dragged:         u64,
	lifted_at:       f64,
	card_size:       [3]f32,
	fav_grid:        dui.Id,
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
	dashboard_state.favorites, _ = db.project_list(
		favorites_only = true,
		allocator = swap(&dashboard_state.favorites_mem),
	)
	dashboard_themes_load()
}

@(private = "file")
dashboard_themes_load :: proc() {
	allocator := swap(&dashboard_state.themes_mem)
	dashboard_state.themes = make([dynamic]Theme_Item, allocator)

	for row in db.theme_list(dashboard_state.sort, allocator = allocator) or_else nil {
		append(&dashboard_state.themes, theme_item(row, allocator))
	}

	fav_allocator := swap(&dashboard_state.theme_fav_mem)
	dashboard_state.theme_favorites = make([dynamic]Theme_Item, fav_allocator)
	for row in db.theme_list(favorites_only = true, allocator = fav_allocator) or_else nil {
		append(&dashboard_state.theme_favorites, theme_item(row, fav_allocator))
	}

	first_preset := len(dashboard_state.themes)
	for preset, preset_idx in PRESETS {
		parsed, _ := design.theme_from_css(preset.css, allocator)
		item := Theme_Item {
			preset = preset_idx,
			name = preset.name,
			vars = {name = preset.name, vars = parsed},
		}
		append(&dashboard_state.themes, item)
	}

	if dashboard_state.sort == .Name {
		slice.sort_by(dashboard_state.themes[first_preset:], proc(a, b: Theme_Item) -> bool {
			return a.name < b.name
		})
	}
}

@(private = "file")
theme_item :: proc(row: db.Theme, allocator := context.allocator) -> Theme_Item {
	return {
		id = row.id,
		preset = -1,
		name = row.name,
		vars = stored_theme(row, allocator),
		uses = row.projects,
		updated_at = row.updated_at,
		favorite = row.favorite,
	}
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
	if has_favorites do all_projects_top_padding = 12

	ui := dui_host.ui
	screen := dui.Box {
		width  = dui.fixed(platform.state.w),
		height = dui.fixed(platform.state.h),
	}
	if dui.column(ui, screen) {
		dashboard_top_bar()
		scroll_box := dui.Box {
			width = dui.grow(),
			height = dui.grow(),
			fill = theme.SURFACE,
			align = .Center,
			padding = {top = 32, bottom = 80},
		}
		if dui.scroll(ui, scroll_box) {
			if dui.column(ui, {width = dui.fixed(content_w), gap = 24}) {
				dashboard_header()
				work_banner()
				if dashboard_state.view == .Themes {
					themes_view()
				} else if has_favorites {
					if dui.column(ui, {width = dui.grow(), gap = 12}) {
						section_title("Favorites")
						favorites_grid()
					}
				}

				if dashboard_state.view == .Projects {
					all_projects := dui.Box {
						width = dui.grow(),
						gap = 12,
						padding = {top = all_projects_top_padding},
					}
					if dui.column(ui, all_projects) {
						if has_favorites do section_title("All projects")

						if dui.row(ui, card_grid_box()) {
							if new_card("New project", "A blank design") {
								new_project()
							}
							for project in app.projects {
								dashboard_card(project)
							}
						}
					}
				}
			}
		}
	}

	favorite_ghost()
	theme_editor_ui()

	if dialog_state.kind == .None && !license_ui.settings && !theme_editor.open {
		if dui.key_pressed(ui, .N, {.Cmd}) {
			if dashboard_state.view == .Themes {
				new_theme()
			} else {
				new_project()
			}
		}
		if dui.key_pressed(ui, .F, {.Cmd}) {
			palette_open()
		}
	}
}

@(private = "file")
dashboard_top_bar :: proc() {
	ui := dui_host.ui
	dui.window_drag_area(dui_host.ui, {0, 0, platform.state.w, TOP_BAR_H})
	top_bar := dui.Box {
		width = dui.grow(),
		height = dui.fixed(TOP_BAR_H),
		padding = {bottom = hairline()},
		fill = theme.CANVAS,
		border = theme.LINE_SUBTLE,
		border_sides = {bottom = hairline()},
	}
	if dui.column(ui, top_bar) {
		bar := dui.Box {
			width = dui.grow(),
			height = dui.grow(),
			padding = {left = logo_x(), right = 16},
			align = .Center,
		}
		if dui.row(ui, bar) {
			side_w := max((platform.state.w - logo_x() - 16 - TOP_BAR_SEARCH_W) / 2, 0)
			if dui.row(ui, {width = dui.fixed(side_w), gap = 17, align = .Center}) {
				dk_icon(.Logo, theme.WHITE, LOGO_SIZE)
				_ = dk_label("designobo", {weight = .Heading})
			}

			search_button(TOP_BAR_SEARCH_W)

			if dui.row(
				ui,
				{width = dui.fixed(side_w), gap = 10, align = .Center, justify = .End},
			) {
				update_button()
				license_pill()
				settings_button()
			}
		}
	}
}

@(private = "file")
settings_button :: proc() {
	ui := dui_host.ui
	id := dui.make_id(ui, #location())
	result := dui.interact(ui, id)
	if result.clicked do open_settings()

	icon_color := theme.INK_SECONDARY
	if result.hovered do icon_color = theme.INK

	dui.enter_node(ui, id, top_bar_button_box("Settings", result.hovered))
	dk_icon(.Settings, icon_color, 16)
	dui.leave(ui)
	dk_tooltip("Settings (⌘,)", id, false)
}

@(private = "file")
section_title :: proc(title: string) {
	if dui.column(dui_host.ui, {height = dui.fixed(24), justify = .Center}) {
		_ = dk_text(title, {weight = .Semibold})
	}
}

@(private = "file")
card_grid_box :: proc() -> dui.Box {
	return {width = dui.grow(), wrap = true, gap = GAP, row_gap = GAP}
}

@(private = "file")
themes_view :: proc() {
	ui := dui_host.ui
	has_favorites := len(dashboard_state.theme_favorites) > 0
	your_themes := dui.Box {
		width = dui.grow(),
		gap   = 12,
	}
	if has_favorites {
		if dui.column(ui, {width = dui.grow(), gap = 12}) {
			section_title("Favorites")
			favorites_grid()
		}
		your_themes.padding.top = 12
	}

	if dui.column(ui, your_themes) {
		section_title("Your themes")
		if dui.row(ui, card_grid_box()) {
			if new_card("New theme", "Start from Neutral") do new_theme()
			for item in dashboard_state.themes {
				if item.preset < 0 {
					dashboard_card(item)
				}
			}
		}
	}

	if dui.column(ui, {width = dui.grow(), gap = 12, padding = {top = 12}}) {
		section_title("Presets")
		if dui.row(ui, card_grid_box()) {
			for item in dashboard_state.themes {
				if item.preset >= 0 {
					dashboard_card(item)
				}
			}
		}
	}
}

new_theme :: proc() {
	neutral, _ := design.theme_from_css(PRESETS[0].css, tick_alloc())
	vars := design.Theme {
		vars = neutral,
	}
	theme_editor_new(&vars, free_theme_name("New theme"), PRESET_GUIDELINES)
}

@(private = "file")
view_tab :: proc(view: Dashboard_View, text: string) {
	ui := dui_host.ui
	id := dui.make_id(ui, #location(), u64(view))
	result := dui.interact(ui, id)
	selected := dashboard_state.view == view
	if dk_press(result) && !selected do dashboard_state.view = view

	text_color := theme.MUTED
	if selected {
		text_color = theme.WHITE
	} else if result.hovered {
		text_color = theme.INK_SECONDARY
	}

	underline: Color
	if selected do underline = theme.INK

	cursor := dui.Cursor.Pointer
	if selected do cursor = .Default

	tab := dui.Box {
		gap       = 6,
		clickable = true,
		cursor    = cursor,
		role      = .Tab,
		label     = text,
	}
	dui.enter_node(ui, id, tab)
	_ = dk_label(text, {size = 15, weight = .Semibold, color = text_color})
	_ = dui.leaf(ui, {width = dui.grow(), height = dui.fixed(2), radius = 1, fill = underline})
	dui.leave(ui)
}

@(private = "file")
dashboard_header :: proc() {
	ui := dui_host.ui
	if dui.row(ui, {width = dui.grow(), align = .Center, gap = 8}) {
		if dui.row(ui, {width = dui.grow(), gap = 24}) {
			view_tab(.Projects, "Projects")
			view_tab(.Themes, "Themes")
		}

		sort_label := "Last edited"
		if dashboard_state.sort == .Name do sort_label = "Name"
		pressed := dk_button(sort_label, chevron = true, press = true)
		sort_button := ui.last_id
		sort_menu := dui.sub_id(sort_button, 1)
		if pressed {
			dui.toggle_menu(ui, sort_menu)
		}
		if dui.menu(ui, {}, {id = sort_menu, anchor = sort_button, width = 176, align = .End}) {
			sort_menu_items()
		}
	}
}

// Opens the ⌘K palette (palette.odin), which finds projects, pages and frames alike.
search_button :: proc(width: f32 = 240) {
	ui := dui_host.ui
	id := dui.make_id(ui, #location())
	result := dui.interact(ui, id)
	if dk_press(result) do palette_open()

	box := dui.Box {
		dir = .Row,
		width = dui.fixed(width),
		height = dui.fixed(36),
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
	dui.enter_node(ui, id, box)
	dk_icon(.Search)
	_ = dk_label("Search projects", {tone = .Muted, width = dui.grow()})
	dk_kbd("⌘K")
	dui.leave(ui)
}

favorites_grid :: proc() {
	ui := dui_host.ui
	grid := dui.Box {
		dir     = .Row,
		wrap    = true,
		width   = dui.grow(),
		gap     = GAP,
		row_gap = GAP,
	}
	order: dui.Reorder
	if dui.reorder(ui, &order, grid, {threshold = 6, free = true, cancel_outside = true}) {
		grid_node := dui.current_node(ui)
		dashboard_state.fav_grid = grid_node.id
		dk_set_draw(grid_node, favorite_slot_draw)
		for index in 0 ..< favorite_count() {
			dashboard_card(favorite_at(index), index)
		}
	}
	if order.moved {
		switch item in favorite_at(order.from) {
		case db.Project:
			db_saved(db.project_move_favorite(item.id, order.to), "Can't move favorite")
		case Theme_Item:
			db_saved(db.theme_move_favorite(item.id, order.to), "Can't move favorite")
		}
		dashboard_reload()
	}
}

@(private = "file")
favorite_count :: proc() -> int {
	if dashboard_state.view == .Themes {
		return len(dashboard_state.theme_favorites)
	}

	return len(dashboard_state.favorites)
}

@(private = "file")
favorite_at :: proc(index: int) -> Card_Item {
	if dashboard_state.view == .Themes {
		return dashboard_state.theme_favorites[index]
	}

	return dashboard_state.favorites[index]
}

@(private = "file")
card_key :: proc(item: Card_Item) -> u64 {
	switch card in item {
	case db.Project:
		return u64(card.id)
	case Theme_Item:
		return u64(card.id) * 16 + u64(card.preset + 1)
	}
	return 0
}

@(private = "file")
favorite_slot_draw :: proc(ui: ^dui.UI, grid: ^dui.Node) {
	if !ui.drag.active do return

	for node in ui.nodes {
		if node.id != ui.drag.source || node.parent < 0 {
			continue
		}

		if ui.nodes[node.parent].id == grid.id {
			host := new(Dui_Host_Draw, tick_alloc())
			host.draw = proc(area: Rect, _: rawptr) {
				look.paint_rect(area, theme.FILL, 8)
				look.paint_dashed(look.inset(area, -2), theme.LINE_STRONG, 10, 2)
			}
			dui.draw_host(ui, {node.x, node.y, node.w, node.h}, host)
		}
	}
}

favorite_ghost :: proc() {
	ui := dui_host.ui
	drag, dragging := dui.dragging(ui, dui.Reorder_Drag)
	if !dragging || drag.list != dashboard_state.fav_grid || drag.index >= favorite_count() {
		dashboard_state.dragged = 0
		return
	}

	item := favorite_at(drag.index)
	if dashboard_state.dragged != card_key(item) {
		dashboard_state.dragged = card_key(item)
		dashboard_state.lifted_at = clock.time
	}

	clock.busy = true
	if dui.drag_preview(ui, {lift = {radius = 8}}) {
		ghost := new(Card_Item, tick_alloc())
		ghost^ = item
		dk_host({width = dui.grow(), height = dui.grow()}, proc(area: Rect, data: rawptr) {
				draw_favorite_ghost((^Card_Item)(data)^, area)
			}, ghost)
	}
}

draw_favorite_ghost :: proc(item: Card_Item, area: Rect) {
	lift_progress := min((clock.time - dashboard_state.lifted_at) / LIFT_MS, 1)
	lift := ease_standard(f32(lift_progress))
	position := [2]f32{area.x, area.y}
	tilt_degrees := GHOST_TILT_DEGREES * lift
	scale := 1 + GHOST_LIFT_SCALE * lift
	if lift < 1 do clock.busy = true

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
	space := render.Space{rotation, inverse, render.NO_CLIP, {}}
	corner_radius := 8 * scale

	render.state.batch.space = space
	shadow := theme.Shadow {
		offset = {0, 16 * scale},
		blur   = 24 * scale,
		color  = look.shade(theme.BLACK, 89),
	}
	look.paint_shadow(thumb, shadow, corner_radius)
	look.paint_rect(thumb, theme.CANVAS, corner_radius)
	favorite := false
	switch card in item {
	case db.Project:
		draw_cover(card, thumb, rotation, inverse, corner_radius)
		favorite = card.favorite
	case Theme_Item:
		paint_theme_cover(card, thumb, scale, corner_radius)
		favorite = card.favorite
	}
	render.state.batch.space = space
	look.paint_stroke(thumb, theme.LINE, corner_radius, 1 * scale)

	if favorite {
		star := Rect{thumb.x + 8 * scale, thumb.y + 8 * scale, 32 * scale, 32 * scale}
		look.paint_rect(star, theme.SURFACE_RAISED, 6 * scale)
		look.paint_icon_in(.Star_Filled, star, theme.WARNING, 16 * scale)
	}

	text_y := thumb.y + thumb.h + 20.5 * scale
	name := card_name(item)

	body := look.Text {
		weight = .Semibold,
		size   = theme.TYPE_BODY.size * scale,
	}
	fitted_name := look.fit_text(name, thumb.w, body)
	_, name_ready := look.paint_text(x, text_y, fitted_name, body)
	if !name_ready do clock.busy = true

	meta := card_meta(item)
	meta_style := look.Text {
		variant = .Label,
		tone    = .Muted,
		size    = theme.TYPE_LABEL.size * scale,
	}
	_, meta_ready := look.paint_text(x, text_y + 19.5 * scale, meta, meta_style)
	if !meta_ready do clock.busy = true

	render.state.batch.space = render.DEVICE_SPACE
}

@(private = "file")
paint_theme_cover :: proc(item: Theme_Item, area: Rect, scale, radius: f32) {
	vars := item.vars
	look.paint_rect(area, theme_tone(&vars, "background", false), radius)

	sans_value, _ := design.theme_value(&vars, "font-sans", false)
	family := font_family_of(sans_value)
	padding := 16 * scale
	heading_size := 44 * scale
	paint_family_text(
		family,
		.Medium,
		"Aa",
		area.x + padding,
		area.y + 48 * scale + heading_size * 0.6,
		heading_size,
		theme_tone(&vars, "foreground", false),
	)

	button_h := 26 * scale
	button_radius := min(f32(theme_px(&vars, "radius", false, 6)), 13) * scale
	row_y := area.y + area.h - padding - button_h
	x := area.x + padding
	buttons := [2][3]string {
		{"Save", "primary", "primary-foreground"},
		{"Cancel", "secondary", "secondary-foreground"},
	}
	for button in buttons {
		text_size := 12 * scale
		text_w := family_text_width(family, .Medium, button[0], text_size)
		button_w := text_w + 20 * scale
		look.paint_rect(
			{x, row_y, button_w, button_h},
			theme_tone(&vars, button[1], false),
			button_radius,
		)
		paint_family_text(
			family,
			.Medium,
			button[0],
			x + 10 * scale,
			row_y + button_h / 2,
			text_size,
			theme_tone(&vars, button[2], false),
		)
		x += button_w + 6 * scale
	}

	swatch := 12 * scale
	border := theme_tone(&vars, "border", false)
	swatch_x := area.x + area.w - padding - swatch * 4 - 6 * scale * 3
	for name in ([4]string{"primary", "secondary", "accent", "foreground"}) {
		box := Rect{swatch_x, row_y + (button_h - swatch) / 2, swatch, swatch}
		look.paint_rect(box, theme_tone(&vars, name, false), swatch / 2)
		look.paint_stroke(box, border, swatch / 2, scale)
		swatch_x += swatch + 6 * scale
	}
}

@(private = "file")
family_font :: proc(family: string, weight: look.Weight) -> int {
	if family == "" do return look.font_of(weight)

	return render.font_intern(family, look.WEIGHTS[weight], false)
}

@(private = "file")
family_text_width :: proc(family: string, weight: look.Weight, content: string, size: f32) -> f32 {
	shaped := render.shape_plain(family_font(family, weight), content)
	advance: f32
	for glyph in render.shaped_glyphs(shaped) {
		advance += glyph.advance
	}
	return advance * size
}

@(private = "file")
paint_family_text :: proc(
	family: string,
	weight: look.Weight,
	content: string,
	x, center_y, size: f32,
	color: Color,
) {
	font := family_font(family, weight)
	shaped := render.shape_plain(font, content)
	if !render.font_drawable(font) || shaped.pending {
		clock.busy = true
	}
	if render.font_drawable(font) {
		baseline := center_y + size * look.BASELINE_OFFSET
		_ = look.paint_glyphs(font, shaped, 0, int(shaped.count), x, baseline, size, color)
	}
}

ease_standard :: proc(t: f32) -> f32 {
	if t <= 0 do return 0
	if t >= 1 do return 1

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
	leading, _ := dui.titlebar_inset(dui_host.ui)
	return leading + 16
}

new_card :: proc(title, meta: string, loc := #caller_location) -> bool {
	ui := dui_host.ui
	id := dui.make_id(ui, loc)
	result := dui.interact(ui, id)

	card := dui.Box {
		width     = dui.fixed(dashboard_state.card_size[0]),
		height    = dui.fixed(dashboard_state.card_size[1]),
		clickable = true,
		cursor    = .Pointer,
		role      = .Group,
		label     = title,
		role_name = "card",
	}
	dui.enter_node(ui, id, card)

	line_color := theme.LINE
	icon_color := theme.MUTED
	if result.hovered {
		line_color = theme.LINE_STRONG
		icon_color = theme.INK
	}

	thumb := dui.Box {
		width        = dui.grow(),
		height       = dui.fixed(dashboard_state.card_size[2]),
		align        = .Center,
		justify      = .Center,
		radius       = 8,
		fill         = theme.CANVAS,
		border       = line_color,
		border_width = 1.5,
		border_style = .Dashed,
	}
	if dui.column(ui, thumb) do dk_icon(.Plus, icon_color, 24)

	card_caption(title, meta)
	dui.leave(ui)
	return result.clicked
}

@(private = "file")
card_caption :: proc(name, meta: string) {
	if dui.column(dui_host.ui, {width = dui.grow(), padding = {top = 10}}) {
		_ = dk_label(name, {weight = .Semibold, width = dui.grow()})
		_ = dk_label(meta, {variant = .Label, tone = .Muted, width = dui.grow()})
	}
}

@(private = "file")
Card_Cover :: struct {
	project: db.Project,
	line:    Color,
}

@(private = "file")
Theme_Cover :: struct {
	fill, line: Color,
}

card_name :: proc(item: Card_Item) -> string {
	switch card in item {
	case db.Project:
		if card.name == "" do return "Untitled project"

		return card.name
	case Theme_Item:
		return card.name
	}
	return ""
}

card_meta :: proc(item: Card_Item) -> string {
	switch card in item {
	case db.Project:
		return tprintf("Design · edited %s", relative_date(card.updated_at))
	case Theme_Item:
		if card.preset >= 0 do return "Preset"
		if card.uses == 1 do return "Used in 1 project"

		return tprintf("Used in %d projects", card.uses)
	}
	return ""
}

// One card; fav_index places it among favorites, where it drags into order.
dashboard_card :: proc(item: Card_Item, fav_index := -1) {
	ui := dui_host.ui
	name := card_name(item)

	role_name := "project"
	if _, is_theme := item.(Theme_Item); is_theme {
		role_name = "theme"
	}
	key := card_key(item)

	_, dragging := dui.dragging(ui, dui.Reorder_Drag)
	cursor := dui.Cursor.Pointer
	if dragging do cursor = .Default

	card := dui.Box {
		width     = dui.fixed(dashboard_state.card_size[0]),
		height    = dui.fixed(dashboard_state.card_size[1]),
		clickable = true,
		cursor    = cursor,
		role      = .Group,
		label     = name,
		role_name = role_name,
		key       = key,
	}

	card_idx: i32 = -1
	if fav_index >= 0 {
		card.transition = {
			duration   = REORDER_MS,
			ease       = dui.Ease_Proc(ease_standard),
			properties = {.Position},
		}
		if dui.reorder_item(ui, fav_index, card) {
			card_idx = card_body(item, name, dragging)
		}
	} else if dui.column(ui, card) {
		card_idx = card_body(item, name, dragging)
	}

	ui.last_id = ui.nodes[card_idx].id
	ui.last_node = card_idx
	if dui.context_menu(ui, {id = dui.sub_id(ui.last_id, 2), width = 176}) {
		card_menu_items(item)
	}
}

@(private = "file")
card_body :: proc(item: Card_Item, name: string, dragging: bool) -> i32 {
	ui := dui_host.ui
	card_idx := ui.stack[len(ui.stack) - 1]
	id := ui.nodes[card_idx].id
	result := dui.interact(ui, id)
	if result.clicked do card_open(item)

	hot := result.hovered && !dragging
	options_menu := dui.sub_id(id, 1)
	context_menu := dui.sub_id(id, 2)
	menu_open := dui.menu_open(ui, options_menu) || dui.menu_open(ui, context_menu)

	line_color := theme.LINE
	if hot do line_color = theme.LINE_STRONG

	thumb := dui.Box {
		dir     = .Row,
		width   = dui.grow(),
		height  = dui.fixed(dashboard_state.card_size[2]),
		padding = dui.all(8),
		radius  = 8,
		fill    = theme.CANVAS,
	}
	if dui.row(ui, thumb) {
		switch card in item {
		case db.Project:
			cover := new(Card_Cover, tick_alloc())
			cover^ = {card, line_color}
			dk_background(dui.current_node(ui), proc(area: Rect, data: rawptr) {
					cover := (^Card_Cover)(data)
					draw_cover(cover.project, area)
					look.paint_stroke(area, cover.line, 8)
				}, cover)

			if hot || card.favorite || menu_open {
				star_button(card)
			}
		case Theme_Item:
			theme_cover(card, line_color)
			if card.preset < 0 && (hot || card.favorite || menu_open) {
				star_button(card)
			}
		}

		dui.spacer(ui)

		if hot || menu_open {
			options_label := tprintf("Options %s", name)
			if card_button(.More, options_label, menu_open, press = true) {
				dui.toggle_menu(ui, options_menu)
			}
			if dui.menu(
				ui,
				{},
				{id = options_menu, anchor = ui.last_id, width = 176, align = .End},
			) {
				card_menu_items(item)
			}
		}
	}

	card_caption(name, card_meta(item))
	return card_idx
}

@(private = "file")
card_open :: proc(item: Card_Item) {
	switch card in item {
	case db.Project:
		open_project(card.id)
	case Theme_Item:
		if card.preset < 0 {
			theme_editor_open(card.id)
			return
		}
		vars := card.vars
		theme_editor_new(&vars, free_theme_name(tprintf("%s copy", card.name)), PRESET_GUIDELINES)
	}
}

@(private = "file")
theme_cover :: proc(item: Theme_Item, line: Color) {
	ui := dui_host.ui
	vars := item.vars
	background := theme_tone(&vars, "background", false)
	cover := new_clone(Theme_Cover{background, line}, tick_alloc())
	dk_background(dui.current_node(ui), proc(area: Rect, data: rawptr) {
			cover := (^Theme_Cover)(data)
			look.paint_rect(area, cover.fill, 8)
			look.paint_stroke(area, cover.line, 8)
		}, cover)

	sans_value, _ := design.theme_value(&vars, "font-sans", false)
	family := font_family_of(sans_value)
	button_h := f32(26)
	radius := min(f32(theme_px(&vars, "radius", false, 6)), button_h / 2)

	preview := dui.Box {
		position = .Absolute,
		width    = dui.fixed(dashboard_state.card_size[0]),
		height   = dui.fixed(dashboard_state.card_size[2]),
		padding  = {16, 48, 16, 16},
		clip     = true,
		radius   = 8,
	}
	if dui.column(ui, preview) {
		_ = dk_label(
			"Aa",
			{
				family = family,
				size = 44,
				weight = .Medium,
				color = theme_tone(&vars, "foreground", false),
			},
		)
		dui.spacer(ui)
		if dui.row(ui, {width = dui.grow(), gap = 6, align = .Center}) {
			buttons := [2][3]string {
				{"Save", "primary", "primary-foreground"},
				{"Cancel", "secondary", "secondary-foreground"},
			}
			for button in buttons {
				box := dui.Box {
					height  = dui.fixed(button_h),
					padding = dui.pad(10, 0),
					align   = .Center,
					justify = .Center,
					radius  = radius,
					fill    = theme_tone(&vars, button[1], false),
				}
				if dui.row(ui, box) {
					button_text := Dk_Text {
						family = family,
						size   = 12,
						weight = .Medium,
						color  = theme_tone(&vars, button[2], false),
					}
					_ = dk_label(button[0], button_text)
				}
			}

			dui.spacer(ui)

			border := theme_tone(&vars, "border", false)
			for name, swatch_idx in ([4]string{"primary", "secondary", "accent", "foreground"}) {
				swatch := dui.Box {
					width        = dui.fixed(12),
					height       = dui.fixed(12),
					radius       = 6,
					fill         = theme_tone(&vars, name, false),
					border       = border,
					border_width = 1,
					key          = u64(swatch_idx),
				}
				_ = dui.leaf(ui, swatch)
			}
		}
	}
}

@(private = "file")
star_button :: proc(item: Card_Item) {
	ui := dui_host.ui
	favorite := false
	switch card in item {
	case db.Project:
		favorite = card.favorite
	case Theme_Item:
		favorite = card.favorite
	}

	action := "Star"
	if favorite do action = "Unstar"

	id := dui.make_id(ui, #location())
	result := dui.interact(ui, id)
	if result.clicked {
		switch card in item {
		case db.Project:
			if db_saved(db.project_set_favorite(card.id, !favorite), "Can't update favorite") {
				for &listed in app.projects {
					if listed.id == card.id {
						listed.favorite = !favorite
					}
				}
			}
		case Theme_Item:
			db_saved(db.theme_set_favorite(card.id, !favorite), "Can't update favorite")
		}
		dashboard_reload()
	}

	fill_color := look.shade(theme.CANVAS, 217)
	if favorite || result.hovered do fill_color = theme.SURFACE_RAISED
	box := dui.Box {
		width     = dui.fixed(32),
		height    = dui.fixed(32),
		radius    = 6,
		align     = .Center,
		justify   = .Center,
		fill      = fill_color,
		clickable = true,
		cursor    = .Pointer,
		role      = .Button,
		label     = tprintf("%s %s", action, card_name(item)),
	}
	dui.enter_node(ui, id, box)
	if favorite {
		dk_icon(.Star_Filled, theme.WARNING)
	} else {
		icon_color := theme.MUTED
		if result.hovered do icon_color = theme.INK
		dk_icon(.Star, icon_color)
	}
	dui.leave(ui)

	tooltip := "Add to favorites"
	if favorite do tooltip = "Remove from favorites"
	dk_tooltip(tooltip, id)
}

@(private = "file")
card_button :: proc(icon: look.Icon, label: string, on: bool, press := false) -> bool {
	ui := dui_host.ui
	id := dui.make_id(ui, #location())
	result := dui.interact(ui, id)
	hit := result.clicked
	if press do hit = dk_press(result)

	hot := result.hovered || on
	fill_color := look.shade(theme.CANVAS, 217)
	icon_color := theme.MUTED
	if hot {
		fill_color = theme.SURFACE_RAISED
		icon_color = theme.INK
	}

	box := dui.Box {
		width     = dui.fixed(32),
		height    = dui.fixed(32),
		radius    = 6,
		align     = .Center,
		justify   = .Center,
		fill      = fill_color,
		clickable = true,
		cursor    = .Pointer,
		role      = .Button,
		label     = label,
	}
	dui.enter_node(ui, id, box)
	dk_icon(icon, icon_color)
	dui.leave(ui)
	ui.last_id = id
	return hit
}

@(private = "file")
card_menu_items :: proc(item: Card_Item) {
	switch card in item {
	case db.Project:
		project_menu_items(card)
	case Theme_Item:
		theme_menu_items(card)
	}
}

@(private = "file")
theme_menu_items :: proc(item: Theme_Item) {
	ui := dui_host.ui
	if item.preset < 0 && dui.menu_item(ui, "Edit theme") {
		theme_editor_open(item.id)
	}

	if dui.menu_item(ui, "Duplicate") do duplicate_theme(item)

	if item.preset >= 0 do return

	if dui.menu_item(ui, "Rename") {
		open_dialog(.Rename_Theme, item.id, item.name)
	}

	if dui.menu_item(ui, "Delete…", {danger = true}) {
		open_dialog(.Delete_Theme, item.id, item.name, item.uses)
	}
}

@(private = "file")
duplicate_theme :: proc(item: Theme_Item) {
	guidelines := PRESET_GUIDELINES
	if item.preset < 0 {
		row, _ := db.theme_get(item.id, tick_alloc())
		guidelines = row.guidelines
	}

	name := free_theme_name(tprintf("%s copy", item.name))
	_, err := db.theme_create(name, theme_db_vars(item.vars.vars, tick_alloc()), guidelines)
	if !db_saved(err, "Can't duplicate theme") do return
	open_dashboard()
}

@(private = "file")
project_menu_items :: proc(project: db.Project) {
	ui := dui_host.ui
	if dui.menu_item(ui, "Rename project") {
		open_dialog(.Rename, project.id, project.name)
	}

	if dui.menu_item(ui, "Duplicate project") {
		duplicate_project(project.id)
		open_dashboard()
	}

	if dui.menu_item(ui, "Delete project", {danger = true}) {
		open_dialog(.Delete, project.id, project.name)
	}
}

@(private = "file")
sort_menu_items :: proc() {
	for label, i in ([2]string{"Last edited", "Name"}) {
		if dui.menu_item(
			dui_host.ui,
			label,
			{checked = int(dashboard_state.sort) == i, key = u64(i)},
		) {
			dashboard_state.sort = db.Project_Sort(i)

			sort_pref := ""
			if i == 1 do sort_pref = "name"
			db_saved(db.pref_set("sort", sort_pref), "Can't save sort order")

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
		_, ready := look.paint_text(message_x, box.y + box.h / 2 + 8, message, meta)
		if !ready do clock.busy = true

		return
	}

	drawn_frame := &render.state.frames[slot]
	if len(drawn_frame.nodes) == 0 do return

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

	view := render.Rect {
		box.x * pixel_ratio,
		box.y * pixel_ratio,
		box.w * pixel_ratio,
		box.h * pixel_ratio,
	}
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
	if days <= 0 do return "today"
	if days == 1 do return "yesterday"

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
	if count == 1 do plural = ""

	return tprintf("%d %s%s ago", count, unit, plural)
}

new_project :: proc() {
	id, _, err := db.project_create("Untitled project")
	if !db_saved(err, "Can't create the project") do return
	app.projects, _ = db.project_list(
		sort = dashboard_state.sort,
		allocator = swap(&dashboard_state.projects_mem),
	)
	open_project(id)
}

duplicate_project :: proc(id: i64) {
	context.allocator = tick_alloc()
	copy_err, err := duplicate_project_tx(id)
	if copy_err != "" {
		toast(tprintf("Can't duplicate: %s", copy_err))
		return
	}
	db_saved(err, "Can't duplicate project")
}

@(private = "file")
duplicate_project_tx :: proc(id: i64) -> (copy_err: string, err: db.Error) {
	db.begin() or_return
	defer if err != nil || copy_err != "" do db.rollback()

	new_project_id, pages := db.project_copy(id) or_return
	copy_err = copy_designs(id, new_project_id, pages)
	if copy_err != "" do return
	return "", db.commit()
}
