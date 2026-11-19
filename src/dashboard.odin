package designobo

import "core:math"
import "db"
import r "render"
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
	menu:          i64, // the project whose menu is open
	sort:          db.Project_Sort,
	favorites:     [dynamic]db.Project, // starred, in order
	favorites_mem: Swap,
	projects_mem:  Swap,
	press:         i64,
	drag:          i64,
	dragging:      bool,
	settling:      bool,
	order:         [dynamic]i64,
	start_order:   [dynamic]i64,
	grab:          [2]f32,
	lift_t:        f64,
	settle_t:      f64,
	settle_from:   [2]f32,
	settle_to:     [2]f32,
	flip:          map[i64]Flip,
	card:          [3]f32,
}

Flip :: struct {
	off: [2]f32,
	t0:  f64,
}

REORDER_THRESHOLD :: f32(6)
REORDER_MS :: 0.2
LIFT_MS :: 0.15

dash: Dashboard

dashboard_reload :: proc() {
	dash.favorites = db.list_projects(favorites_only = true, allocator = swap(&dash.favorites_mem))
}

dashboard :: proc() {
	main_w := plat.w - SIDEBAR_W
	content_w := min(f32(1080), main_w - 48)
	cols := max(int((content_w + GAP) / (CARD_MIN + GAP)), 1)
	card_w := (content_w - GAP * f32(cols - 1)) / f32(cols)
	thumb_h := card_w * 10 / 16
	card_h := thumb_h + 49
	dash.card = {card_w, card_h, thumb_h}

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
				if len(dash.favorites) > 0 {
					if ui.open({width = ui.grow(), gap = 12}) {
						section_title("Favorites")
						favorites_grid(cols)
					}
				}
				if ui.open({width = ui.grow(), gap = 12, padding = {top = len(dash.favorites) > 0 ? 12 : 0}}) {
					if len(dash.favorites) > 0 do section_title("All projects")
					if ui.open({dir = .Row, wrap = true, width = ui.grow(), gap = GAP, line_gap = GAP}) {
						new_project_card()
						for p in app.projects do project_card(p, "card")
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

	if dlg.kind == .None {
		if ui.key(sdl.K_N, {.Cmd}) do new_project()
		if ui.key(sdl.K_F, {.Cmd}) do palette_open()
	}
}

@(private = "file")
section_title :: proc(s: string) {
	if ui.open({height = ui.fixed(24), align = .Start, justify = .Center}) {
		ui.text(s, {weight = .Semibold})
	}
}

@(private = "file")
dashboard_header :: proc() {
	if ui.open({dir = .Row, width = ui.grow(), align = .End, gap = 8}) {
		if ui.open({width = ui.grow(), gap = 4}) {
			ui.text("Projects", {variant = .Heading, weight = .Heading})
			n := len(app.projects)
			ui.text(tprintf("%d project%s", n, n == 1 ? "" : "s"), {tone = .Muted})
		}
		search_button()
		sort_label := dash.sort == .Name ? "Name" : "Last edited"
		if ui.button(sort_label, chevron = true, press = true) do ui.toggle_menu("sort-menu", right = true)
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
		if ui.pressed() do palette_open()
		hot := ui.is_hot()
		ui.fill(hot ? theme.SURFACE_RAISED : theme.CANVAS)
		ui.line(hot ? theme.LINE_STRONG : theme.LINE)
		ui.icon(.Search)
		ui.label("Search", {tone = .Muted, width = ui.grow()})
		ui.kbd("⌘K")
	}
}

@(private = "file")
fav_slot :: proc(i: int) -> Rect {
	g, _ := ui.rect_of(ui.id("fav-grid"))
	cols := max(int((g.w + GAP) / (dash.card[0] + GAP)), 1)
	w, h := dash.card[0], dash.card[1]
	return {g.x + f32(i % cols) * (w + GAP), g.y + f32(i / cols) * (h + GAP), w, h}
}

favorites_grid :: proc(cols: int) {
	if dash.settling && ui.t - dash.settle_t >= REORDER_MS do dash.drag, dash.settling = 0, false

	if dash.drag == 0 {
		clear(&dash.order)
		for p in dash.favorites do append(&dash.order, p.id)
	}

	if dash.press != 0 && !plat.down do dash.press = 0

	if dash.press != 0 && !dash.dragging {
		if d := plat.mouse - ui.press_at; d.x * d.x + d.y * d.y >= REORDER_THRESHOLD * REORDER_THRESHOLD {
			for id, i in dash.order do if id == dash.press {
				o := fav_slot(i)
				dash.drag, dash.dragging, dash.settling = dash.press, true, false
				dash.grab = ui.press_at - {o.x, o.y}
				dash.lift_t = ui.t
				clear(&dash.start_order)
				append(&dash.start_order, ..dash.order[:])
				ui.close_menu()
			}
			dash.press = 0
		}
	}

	if dash.dragging {
		from, to := -1, -1
		for id, i in dash.order {
			if id == dash.drag do from = i
			else if contains(fav_slot(i), plat.mouse) do to = i
		}

		if from >= 0 && to >= 0 {
			next := make([dynamic]i64, frame_alloc())
			append(&next, ..dash.order[:])
			ordered_remove(&next, from)
			inject_at(&next, to, dash.drag)
			reorder_favorites(next[:], cols)
		}
	}

	if ui.open({name = "fav-grid", dir = .Row, wrap = true, width = ui.grow(), gap = GAP, line_gap = GAP}) {
		for id in dash.order {
			if id == dash.drag {
				ui.paint(
					{width = ui.fixed(dash.card[0]), height = ui.fixed(dash.card[1]), key = int(id)},
					0,
					proc(a: Rect, _: ^int) {
						ui.paint_rect(a, theme.FILL, 8)
						ui.paint_dashed(ui.inset(a, -2), theme.LINE_STRONG, 10, 2)
					},
				)
				if dash.settling {
					s := ui.last_rect()
					dash.settle_to = {s.x, s.y}
				}
				continue
			}

			off: [2]f32
			if f, ok := dash.flip[id]; ok {
				k := (ui.t - f.t0) / REORDER_MS
				if k >= 1 {
					delete_key(&dash.flip, id)
				} else {
					off = f.off * (1 - ease_standard(f32(k)))
					ui.busy = true
				}
			}

			for p in dash.favorites do if p.id == id do project_card(p, "fav", off)
		}
	}

	if dash.dragging && plat.released do finish_favorite_drag(true, cols)
	else if dash.dragging && ui.key(sdl.K_ESCAPE) do finish_favorite_drag(false, cols)
}

reorder_favorites :: proc(next: []i64, cols: int) {
	at :: proc(i, cols: int) -> [2]f32 {
		w, h := dash.card[0], dash.card[1]
		return {f32(i % cols) * (w + GAP), f32(i / cols) * (h + GAP)}
	}

	for id, i in dash.order {
		if id == dash.drag do continue
		visual := at(i, cols)
		if f, ok := dash.flip[id]; ok && ui.t - f.t0 < REORDER_MS {
			visual += f.off * (1 - ease_standard(f32((ui.t - f.t0) / REORDER_MS)))
		}

		for nid, j in next do if nid == id {
			d := visual - at(j, cols)
			if d != {} do dash.flip[id] = {d, ui.t}
		}
	}

	clear(&dash.order)
	append(&dash.order, ..next)
	ui.busy = true
}

finish_favorite_drag :: proc(commit: bool, cols: int) {
	if !commit do reorder_favorites(dash.start_order[:], cols)

	dash.settle_from = plat.mouse - dash.grab
	dash.settle_t = ui.t
	dash.dragging, dash.settling = false, true
	ui.busy = true

	changed := false
	index := 0
	for id, i in dash.order do if id == dash.drag do index = i
	for id, i in dash.start_order do if id == dash.drag do changed = i != index
	if commit && changed {
		db.move_favorite(dash.drag, index)
		dashboard_reload()
	}
	if commit {
		s := fav_slot(index)
		dash.settle_to = {s.x, s.y}
	}
}

favorite_ghost :: proc() {
	if dash.drag == 0 do return

	p: db.Project
	for q in app.projects do if q.id == dash.drag do p = q

	pos: [2]f32
	rot, sc: f32
	if dash.dragging {
		k := ease_standard(f32(min((ui.t - dash.lift_t) / LIFT_MS, 1)))
		pos = plat.mouse - dash.grab
		rot, sc = 3 * k, 1 + 0.04 * k
		if k < 1 do ui.busy = true
	} else {
		e := ease_standard(f32(min((ui.t - dash.settle_t) / REORDER_MS, 1)))
		pos = dash.settle_from + (dash.settle_to - dash.settle_from) * e
		rot, sc = 3 * (1 - e), 1 + 0.04 * (1 - e)
		ui.busy = true
	}

	cw, ch, th := dash.card[0], dash.card[1], dash.card[2]
	c := pos + {cw, ch} / 2
	rad := rot * math.PI / 180
	cs, sn := math.cos(rad), math.sin(rad)
	m := r.Mat2{cs, sn, -sn, cs}
	inv := r.Mat2{cs, -sn, sn, cs}
	o := [2]f32{inv[0] * c.x + inv[2] * c.y, inv[1] * c.x + inv[3] * c.y} - c

	x, y := c.x - cw * sc / 2 + o.x, c.y - ch * sc / 2 + o.y
	thumb := Rect{x, y, cw * sc, th * sc}
	space := r.Space{m, inv, r.NO_CLIP}

	r.st.batch.space = space
	ui.paint_shadow(thumb, {{0, 16 * sc}, 24 * sc, ui.shade(theme.BLACK, 89)}, 8 * sc)
	ui.paint_rect(thumb, theme.CANVAS, 8 * sc)
	draw_cover(p, thumb, m, inv, 8 * sc)
	r.st.batch.space = space
	ui.paint_stroke(thumb, theme.LINE, 8 * sc, 1 * sc)

	if p.favorite {
		star := Rect{thumb.x + 8 * sc, thumb.y + 8 * sc, 32 * sc, 32 * sc}
		ui.paint_rect(star, theme.SURFACE_RAISED, 6 * sc)
		ui.paint_icon_in(.Star_Filled, star, theme.WARNING, 16 * sc)
	}

	ty := thumb.y + thumb.h + 20.5 * sc
	name := p.name == "" ? "Untitled project" : p.name
	body := ui.Text {
		weight = .Semibold,
		size   = theme.TYPE_BODY.size * sc,
	}
	ui.paint_text(x, ty, ui.fit_text(name, thumb.w, body), body)
	ui.paint_text(
		x,
		ty + 19.5 * sc,
		tprintf("Design · edited %s", relative_date(p.updated_at)),
		{variant = .Label, tone = .Muted, size = theme.TYPE_LABEL.size * sc},
	)
	r.st.batch.space = r.DEVICE_SPACE
}

ease_standard :: proc(t: f32) -> f32 {
	if t <= 0 do return 0
	if t >= 1 do return 1
	lo, hi := f32(0), f32(1)
	s := t
	for _ in 0 ..< 24 {
		s = (lo + hi) / 2
		u := 1 - s
		x := 3 * u * u * s * 0.2 + s * s * s
		if x < t do lo = s
		else do hi = s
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
			if ui.button("New project", .Inverse, .Plus, width = ui.grow(), tip = "New project  ⌘N") do new_project()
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
		{width = ui.fixed(dash.card[0]), height = ui.fixed(dash.card[1]), role = "card", label = "New project"},
	) {
		if ui.clicked() do new_project()
		hot := ui.is_hot()
		if ui.open(
			{
				width = ui.grow(),
				height = ui.fixed(dash.card[2]),
				radius = 8,
				fill = theme.CANVAS,
				line = hot ? theme.LINE_STRONG : theme.LINE,
				dashed = true,
				line_w = 1.5,
				align = .Center,
				justify = .Center,
			},
		) {
			ui.icon(.Plus, hot ? theme.INK : theme.MUTED, 24)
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
project_card :: proc(p: db.Project, kind: string, offset := [2]f32{}) {
	name := p.name == "" ? "Untitled project" : p.name
	if ui.open(
		{
			width = ui.fixed(dash.card[0]),
			height = ui.fixed(dash.card[1]),
			offset = offset,
			key = int(p.id),
			role = "project",
			label = name,
			cursor = dash.dragging ? .Default : .Pointer,
		},
	) {
		if ui.clicked() && !dash.dragging do open_project(p.id)
		if kind == "fav" && ui.pressed() {
			if dash.settling do dash.drag, dash.settling = 0, false
			dash.press = p.id
		}
		hot := ui.hovered() && !dash.dragging
		if plat.rpressed && ui.hovered() {
			dash.menu = p.id
			ui.open_menu_at("project-menu", plat.mouse)
		}
		menu_open := ui.menu_open("project-menu") && dash.menu == p.id

		if ui.open(
			{
				dir = .Row,
				width = ui.grow(),
				height = ui.fixed(dash.card[2]),
				padding = ui.all(8),
				radius = 8,
				fill = theme.CANVAS,
				line = hot ? theme.LINE_STRONG : theme.LINE,
			},
		) {
			ui.bg(p, proc(a: Rect, p: ^db.Project) {draw_cover(p^, a)})
			if hot || p.favorite || menu_open {
				star_button(p)
			}
			ui.spacer()
			if hot || menu_open {
				if card_button(.More, tprintf("Options %s", p.name), menu_open, press = true) {
					dash.menu = p.id
					ui.open_menu("project-menu", right = true)
				}
			}
		}
		card_caption(name, tprintf("Design · edited %s", relative_date(p.updated_at)))
	}
}

@(private = "file")
star_button :: proc(p: db.Project) {
	if ui.open(
		{
			width = ui.fixed(32),
			height = ui.fixed(32),
			radius = 6,
			align = .Center,
			justify = .Center,
			role = "button",
			label = tprintf("%s %s", p.favorite ? "Unstar" : "Star", p.name),
		},
	) {
		if ui.clicked() {
			db.set_favorite(p.id, !p.favorite)
			for &q in app.projects do if q.id == p.id do q.favorite = !p.favorite
			dashboard_reload()
		}
		hot := ui.is_hot()
		ui.fill(p.favorite || hot ? theme.SURFACE_RAISED : ui.shade(theme.CANVAS, 217))
		if p.favorite do ui.icon(.Star_Filled, theme.WARNING)
		else do ui.icon(.Star, hot ? theme.INK : theme.MUTED)
		ui.tooltip(p.favorite ? "Remove from favorites" : "Add to favorites")
	}
}

@(private = "file")
card_button :: proc(ic: ui.Icon, label: string, on: bool, press := false) -> bool {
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
		hit = press ? ui.pressed() : ui.clicked()
		hot := ui.is_hot() || on
		ui.fill(hot ? theme.SURFACE_RAISED : ui.shade(theme.CANVAS, 217))
		ui.icon(ic, hot ? theme.INK : theme.MUTED)
	}
	return hit
}

dashboard_menus :: proc() {
	if ui.menu("project-menu", 176) {
		if ui.item("Rename project") {
			for p in app.projects do if p.id == dash.menu do open_dialog(.Rename, p.id, p.name)
		}
		if ui.item("Duplicate project") {
			duplicate_project(dash.menu)
			open_dashboard()
		}
		if ui.item("Delete project", danger = true) {
			for p in app.projects do if p.id == dash.menu do open_dialog(.Delete, p.id, p.name)
		}
	}

	if ui.menu("sort-menu", 176) {
		for label, i in ([2]string{"Last edited", "Name"}) {
			if ui.item(label, checked = int(dash.sort) == i) {
				dash.sort = db.Project_Sort(i)
				pref_set("sort", i == 1 ? "name" : "")
				open_dashboard()
			}
		}
	}
}

// The project's largest first-page frame, filling the card's width from its top like the web
// app's thumbnails.
draw_cover :: proc(p: db.Project, box: Rect, rot := r.MAT2_IDENTITY, inv := r.MAT2_IDENTITY, radius: f32 = 8) {
	ai := r.frame_slot(tprintf("cover%d", p.id))
	if ai < 0 {
		ui.paint_icon_in(.Image, {box.x, box.y + box.h / 2 - 22, box.w, 16}, theme.MUTED)
		msg := "No preview yet"
		meta := ui.Text {
			variant = .Label,
			tone    = .Muted,
		}
		ui.paint_text(box.x + (box.w - ui.measure(msg, meta)) / 2, box.y + box.h / 2 + 8, msg, meta)
		return
	}

	fr := &r.st.frames[ai]
	if len(fr.nodes) == 0 do return
	b := fr.nodes[0].box
	if b.w <= 0 || b.h <= 0 do return

	s := box.w / b.w
	if b.h * s < box.h do s = min(box.h / b.h, box.w / b.w)
	w := b.w * s
	d := ui.dpr()
	ox := (box.x + (box.w - w) / 2) * d - b.x * s * d
	oy := box.y * d - b.y * s * d

	t := r.Xform {
		ox      = ox,
		oy      = oy,
		scale   = s * d,
		scale_y = s * d,
	}

	view := r.Rect{box.x * d, box.y * d, box.w * d, box.h * d}
	clip := [4]f32{view.x, view.y, view.w, view.h}
	rad := radius * d
	if rot != r.MAT2_IDENTITY {
		t = r.xform_mul(r.mat2_xform(rot), t)
		view = {0, 0, plat.w * d, plat.h * d}
	}
	r.draw_frame(fr, t, view, clip = clip, radii = {rad, rad, rad, rad}, clip_xf = inv)
}

ago :: proc(t: i64) -> string {
	d := db.now_unix() - t
	switch {
	case d < 60:
		return "just now"
	case d < 3600:
		return tprintf("%dm ago", d / 60)
	case d < 86400:
		return tprintf("%dh ago", d / 3600)
	case d < 86400 * 30:
		return tprintf("%dd ago", d / 86400)
	}
	return tprintf("%dmo ago", d / (86400 * 30))
}

// "today", "yesterday", "3 weeks ago": calendar days, as the web app's cards count them.
relative_date :: proc(t: i64) -> string {
	days := int(db.now_unix() / 86400 - t / 86400)
	if days <= 0 do return "today"
	if days == 1 do return "yesterday"

	count, unit := days, "day"

	switch {
	case days >= 365:
		count, unit = days / 365, "year"
	case days >= 30:
		count, unit = days / 30, "month"
	case days >= 7:
		count, unit = days / 7, "week"
	}

	return tprintf("%d %s%s ago", count, unit, count == 1 ? "" : "s")
}

new_project :: proc() {
	id, _ := db.create_project("Untitled project")
	app.projects = db.list_projects(sort = dash.sort, allocator = swap(&dash.projects_mem))
	open_project(id)
}

duplicate_project :: proc(id: i64) {
	context.allocator = frame_alloc()
	db.begin()
	np, pages := db.copy_project(id)

	if err := copy_designs(id, np, pages); err != "" {
		db.rollback()
		toast(tprintf("Can't duplicate: %s", err))
		return
	}

	db.commit()
}
