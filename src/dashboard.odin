package designobo

import "core:math"
import r "render"
import sdl "vendor:sdl3"

// The projects page, laid out like the web app's: a sidebar with the logo and New project; the
// title with search and sort; favorites (starred, dragged into order) above all projects; cards
// that draw each project's largest first-page frame live.

SIDEBAR_W :: f32(248)
CARD_MIN :: f32(220)
GAP :: f32(20)
SEARCH_ID :: "project-search"

Dashboard :: struct {
	scroll:        Scroll,
	menu:          i64, // the project whose menu is open
	sort:          Project_Sort,
	favorites:     [dynamic]Project, // starred, in order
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
	dash.favorites = list_projects(favorites_only = true, allocator = swap(&dash.favorites_mem))
}

dashboard :: proc() {
	main_area := Rect{SIDEBAR_W, 0, plat.w - SIDEBAR_W, plat.h}
	rect(main_area, BG)

	content_w := min(f32(1080), main_area.w - 48)
	x0 := main_area.x + (main_area.w - content_w) / 2
	cols := max(int((content_w + GAP) / (CARD_MIN + GAP)), 1)
	card_w := (content_w - GAP * f32(cols - 1)) / f32(cols)
	thumb_h := card_w * 10 / 16
	card_h := thumb_h + 49

	dash.card = {card_w, card_h, thumb_h}

	top := scroll_begin(&dash.scroll, main_area)
	y := top + 48

	text(x0, y + 27, "Projects", TITLE, TEXT, .Heading)
	n := len(app.projects)
	mid_text(x0, y + 48.5, tprintf("%d project%s", n, n == 1 ? "" : "s"), BODY, MUTED)

	header_bottom := y + 59
	right := x0 + content_w
	sort_label := dash.sort == .Name ? "Name" : "Last edited"
	sw := measure(sort_label, BODY, .Semibold) + 28 + 24
	sb := Rect{right - sw, header_bottom - 36, sw, 36}
	sid := id_of("sort")
	if button(sid, sb, sort_label, chevron = true, press = true) do toggle_menu(id_of("sort-menu"), {sb.x + sb.w - 176, sb.y + sb.h + 4})
	search_button({sb.x - 8 - 240, sb.y, 240, 36})
	y = header_bottom + 28

	if len(dash.favorites) > 0 {
		mid_text(x0, y + 12, "Favorites", BODY, TEXT, .Semibold)
		y += 36
		y = favorites_grid(x0, y, card_w, card_h, thumb_h, cols) + 40
		mid_text(x0, y + 12, "All projects", BODY, TEXT, .Semibold)
		y += 36
	}

	new_project_card({x0, y, card_w, card_h}, thumb_h)
	k := 1
	for p in app.projects {
		cx := x0 + f32(k % cols) * (card_w + GAP)
		cy := y + f32(k / cols) * (card_h + GAP)
		project_card(p, {cx, cy, card_w, card_h}, thumb_h, "card")
		k += 1
	}

	rows := (k + cols - 1) / cols
	y += f32(rows) * (card_h + GAP)
	scroll_end(&dash.scroll, main_area, y - top + 60)
	drag_area({SIDEBAR_W, 0, plat.w - SIDEBAR_W, 40})
	favorite_ghost()

	dashboard_sidebar()
	if dlg.kind == .None {
		if key(sdl.K_N, {.Cmd}) do new_project()
		if key(sdl.K_F, {.Cmd}) do palette_open()
	}
}

// Opens the ⌘K palette (palette.odin), which finds projects, pages and frames alike.
search_button :: proc(a: Rect) {
	id := id_of(SEARCH_ID)
	hit := pressed(id, a, "button", "Search")
	hot := is_hot(id)
	rrect(a, 6, hot ? HOVER : PANEL)
	stroke(a, 6, 1, hot ? LINE_STRONG : LINE)
	icon_in(.Search, {a.x + 12, a.y, 16, a.h}, MUTED)
	mid_text(a.x + 36, a.y + a.h / 2, "Search", BODY, MUTED)

	kw := measure("⌘K", SMALL) + 12
	kb := Rect{a.x + a.w - kw - 8, a.y + (a.h - 20) / 2, kw, 20}
	rrect(kb, 4, FILL_STRONG)
	mid_text(kb.x + 6, kb.y + 10, "⌘K", SMALL, TEXT2)

	if hot do set_cursor(.Pointer)
	if hit do palette_open()
}

favorites_grid :: proc(x0, y0, card_w, card_h, thumb_h: f32, cols: int) -> f32 {
	slot :: proc(i, cols: int, x0, y0, w, h: f32) -> Rect {
		return {x0 + f32(i % cols) * (w + GAP), y0 + f32(i / cols) * (h + GAP), w, h}
	}

	if dash.settling && ui.t - dash.settle_t >= REORDER_MS do dash.drag, dash.settling = 0, false

	if dash.drag == 0 {
		clear(&dash.order)
		for p in dash.favorites do append(&dash.order, p.id)
	}

	if dash.press != 0 && !plat.down do dash.press = 0

	if dash.press != 0 && !dash.dragging {
		if d := plat.mouse - ui.press_at; d.x * d.x + d.y * d.y >= REORDER_THRESHOLD * REORDER_THRESHOLD {
			for id, i in dash.order do if id == dash.press {
				o := slot(i, cols, x0, y0, card_w, card_h)
				dash.drag, dash.dragging, dash.settling = dash.press, true, false
				dash.grab = ui.press_at - {o.x, o.y}
				dash.lift_t = ui.t
				clear(&dash.start_order)
				append(&dash.start_order, ..dash.order[:])
				ui.menu = 0
			}
			dash.press = 0
		}
	}

	if dash.dragging {
		from, to := -1, -1
		for id, i in dash.order {
			if id == dash.drag do from = i
			else if contains(slot(i, cols, x0, y0, card_w, card_h), plat.mouse) do to = i
		}

		if from >= 0 && to >= 0 {
			next := make([dynamic]i64, frame_alloc())
			append(&next, ..dash.order[:])
			ordered_remove(&next, from)
			inject_at(&next, to, dash.drag)
			reorder_favorites(next[:], x0, y0, card_w, card_h, cols)
		}
	}

	n := len(dash.order)
	rows := max((n + cols - 1) / cols, 1)
	h := f32(rows) * (card_h + GAP) - GAP

	for id, i in dash.order {
		s := slot(i, cols, x0, y0, card_w, card_h)
		if id == dash.drag {
			rrect(s, 8, FILL)
			dashed(inset(s, -2), LINE_STRONG, 10, 2)
			if dash.settling do dash.settle_to = {s.x, s.y}
			continue
		}

		if f, ok := dash.flip[id]; ok {
			k := (ui.t - f.t0) / REORDER_MS
			if k >= 1 {
				delete_key(&dash.flip, id)
			} else {
				e := 1 - ease_standard(f32(k))
				s.x += f.off.x * e
				s.y += f.off.y * e
				ui.busy = true
			}
		}

		for p in dash.favorites do if p.id == id do project_card(p, s, thumb_h, "fav")
	}

	if dash.dragging && plat.released do finish_favorite_drag(true, x0, y0, card_w, card_h, cols)
	else if dash.dragging && key(sdl.K_ESCAPE) do finish_favorite_drag(false, x0, y0, card_w, card_h, cols)

	return y0 + h
}

reorder_favorites :: proc(next: []i64, x0, y0, card_w, card_h: f32, cols: int) {
	at :: proc(i, cols: int, x0, y0, w, h: f32) -> [2]f32 {
		return {x0 + f32(i % cols) * (w + GAP), y0 + f32(i / cols) * (h + GAP)}
	}

	for id, i in dash.order {
		if id == dash.drag do continue
		visual := at(i, cols, x0, y0, card_w, card_h)
		if f, ok := dash.flip[id]; ok && ui.t - f.t0 < REORDER_MS {
			visual += f.off * (1 - ease_standard(f32((ui.t - f.t0) / REORDER_MS)))
		}

		for nid, j in next do if nid == id {
			d := visual - at(j, cols, x0, y0, card_w, card_h)
			if d != {} do dash.flip[id] = {d, ui.t}
		}
	}

	clear(&dash.order)
	append(&dash.order, ..next)
	ui.busy = true
}

finish_favorite_drag :: proc(commit: bool, x0, y0, card_w, card_h: f32, cols: int) {
	if !commit do reorder_favorites(dash.start_order[:], x0, y0, card_w, card_h, cols)

	dash.settle_from = plat.mouse - dash.grab
	dash.settle_t = ui.t
	dash.dragging, dash.settling = false, true
	ui.busy = true

	changed := false
	index := 0
	for id, i in dash.order do if id == dash.drag do index = i
	for id, i in dash.start_order do if id == dash.drag do changed = i != index
	if commit && changed {
		move_favorite(dash.drag, index)
		dashboard_reload()
	}
}

favorite_ghost :: proc() {
	if dash.drag == 0 do return

	p: Project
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
	shadow(thumb, 8 * sc, {0, 16 * sc}, 24 * sc, rgb(0x000000, 89))
	rrect(thumb, 8 * sc, PANEL)
	draw_cover(p, thumb, m, inv, 8 * sc)
	r.st.batch.space = space
	stroke(thumb, 8 * sc, 1 * sc, LINE)

	if p.favorite {
		star := Rect{thumb.x + 8 * sc, thumb.y + 8 * sc, 32 * sc, 32 * sc}
		rrect(star, 6 * sc, HOVER)
		icon_in(.Star_Filled, star, WARNING, 16 * sc)
	}

	ty := thumb.y + thumb.h + 20.5 * sc
	name := p.name == "" ? "Untitled project" : p.name
	mid_text(x, ty, fit(name, BODY * sc, thumb.w, .Semibold), BODY * sc, TEXT, .Semibold)
	mid_text(x, ty + 19.5 * sc, tprintf("Design · edited %s", relative_date(p.updated_at)), SMALL * sc, MUTED)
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
	s := Rect{0, 0, SIDEBAR_W, plat.h}
	rect(s, PANEL)
	vline(SIDEBAR_W - 1, 0, plat.h, LINE)
	block(s)
	drag_area({0, 0, SIDEBAR_W, 56})
	logo_mark(LOGO)
	mid_text(129, 28, "designobo", BODY, TEXT, .Heading)

	nb := Rect{12, 59, SIDEBAR_W - 25, 36}
	nid := id_of("new-project")
	if button(nid, nb, "New project", .Inverse, .Plus) do new_project()
	tooltip(nid, nb, "New project  ⌘N")

	item := Rect{12, nb.y + nb.h + 14, SIDEBAR_W - 25, 32}
	rrect(item, 6, HOVER)
	icon_in(.Grid, {item.x + 10, item.y, 16, item.h}, TEXT)
	mid_text(item.x + 36, item.y + item.h / 2, "Projects", BODY, TEXT, .Medium)
}

// Where the logo sits on every screen, so it stays put when going between them.
LOGO :: Rect{80, 12, 32, 32}

// The logo mark, as the web app's sidebar shows it.
logo_mark :: proc(a: Rect) {
	icon(.Logo, a, WHITE)
}

new_project_card :: proc(a: Rect, thumb_h: f32) {
	id := id_of("new-card")
	thumb := Rect{a.x, a.y, a.w, thumb_h}
	if clicked(id, a, "card", "New project") do new_project()

	hot := is_hot(id)
	if hot do set_cursor(.Pointer)

	rrect(thumb, 8, PANEL)
	dashed(thumb, hot ? LINE_STRONG : LINE)
	icon_in(.Plus, thumb, hot ? TEXT : MUTED, 24)
	mid_text(a.x, a.y + thumb_h + 20.5, "New project", BODY, TEXT, .Semibold)
	mid_text(a.x, a.y + thumb_h + 40, "A blank design", SMALL, MUTED)
}

// One project's card; kind keeps the ids of its copy among favorites apart.
project_card :: proc(p: Project, a: Rect, thumb_h: f32, kind: string) {
	cid := id_of(tprintf("%s%d", kind, p.id))
	thumb := Rect{a.x, a.y, a.w, thumb_h}

	hot := over(a) && !dash.dragging
	star := Rect{thumb.x + 8, thumb.y + 8, 32, 32}
	mb := Rect{thumb.x + thumb.w - 40, thumb.y + 8, 32, 32}
	if clicked(cid, a, "project", p.name == "" ? "Untitled project" : p.name) && !dash.dragging do open_project(p.id)

	if kind == "fav" && ui.active == cid && plat.pressed && !contains(star, plat.mouse) && !contains(mb, plat.mouse) {
		if dash.settling do dash.drag, dash.settling = 0, false
		dash.press = p.id
	}

	if is_hot(cid) && !dash.dragging do set_cursor(.Pointer)

	rrect(thumb, 8, PANEL)
	draw_cover(p, thumb)
	stroke(thumb, 8, 1, hot ? LINE_STRONG : LINE)

	ty := a.y + thumb_h + 20.5
	name := p.name == "" ? "Untitled project" : p.name
	mid_text(a.x, ty, fit(name, BODY, a.w, .Semibold), BODY, TEXT, .Semibold)
	mid_text(a.x, ty + 19.5, tprintf("Design · edited %s", relative_date(p.updated_at)), SMALL, MUTED)

	menu_open := ui.menu == id_of("project-menu") && dash.menu == p.id
	if hot || p.favorite || menu_open {
		stid := id_of(tprintf("%s-star%d", kind, p.id))
		if clicked(stid, star, "button", tprintf("%s %s", p.favorite ? "Unstar" : "Star", p.name)) {
			set_favorite(p.id, !p.favorite)
			for &q in app.projects do if q.id == p.id do q.favorite = !p.favorite
			dashboard_reload()
		}

		rrect(star, 6, p.favorite || is_hot(stid) ? HOVER : Color{0x19, 0x1a, 0x1d, 217})
		if p.favorite do icon_in(.Star_Filled, star, WARNING)
		else do icon_in(.Star, star, is_hot(stid) ? TEXT : MUTED)
		if is_hot(stid) do set_cursor(.Pointer)
		tooltip(stid, star, p.favorite ? "Remove from favorites" : "Add to favorites")
	}

	if hot || menu_open {
		mid := id_of(tprintf("%s-menu%d", kind, p.id))
		if pressed(mid, mb, "button", tprintf("Options %s", p.name)) {
			if menu_open && dash.menu == p.id {
				ui.menu = 0
			} else {
				dash.menu = p.id
				open_menu(id_of("project-menu"), {mb.x + mb.w - 176, mb.y + mb.h + 4})
			}
		}

		rrect(mb, 6, is_hot(mid) || menu_open ? HOVER : Color{0x19, 0x1a, 0x1d, 217})
		icon_in(.More, mb, is_hot(mid) || menu_open ? TEXT : MUTED)
		if is_hot(mid) do set_cursor(.Pointer)
	}

	if plat.rpressed && over(a) {
		dash.menu = p.id
		open_menu(id_of("project-menu"), plat.mouse)
	}
}

dashboard_menus :: proc() {
	items := []Menu_Item {
		{label = "Rename project"},
		{label = "Duplicate project"},
		{label = "Delete project", danger = true},
	}

	switch menu(id_of("project-menu"), items, 176) {
	case 0:
		for p in app.projects do if p.id == dash.menu do open_dialog(.Rename, p.id, p.name)

	case 1:
		duplicate_project(dash.menu)
		open_dashboard()
	case 2:
		for p in app.projects do if p.id == dash.menu do open_dialog(.Delete, p.id, p.name)
	}

	sorts := []Menu_Item {
		{label = "Last edited", checked = dash.sort == .Edited},
		{label = "Name", checked = dash.sort == .Name},
	}

	if i := menu(id_of("sort-menu"), sorts, 176); i >= 0 {
		dash.sort = Project_Sort(i)
		pref_set("sort", i == 1 ? "name" : "")
		open_dashboard()
	}
}

delete_project :: proc(id: i64) {
	db_exec(`DELETE FROM projects WHERE id = ?`, id)
}

// The project's largest first-page frame, filling the card's width from its top like the web
// app's thumbnails.
draw_cover :: proc(p: Project, box: Rect, rot := r.MAT2_IDENTITY, inv := r.MAT2_IDENTITY, radius: f32 = 8) {
	ai := r.frame_slot(tprintf("cover%d", p.id))
	if ai < 0 {
		icon_in(.Image, {box.x, box.y + box.h / 2 - 22, box.w, 16}, MUTED)
		msg := "No preview yet"
		mid_text(box.x + (box.w - measure(msg, SMALL)) / 2, box.y + box.h / 2 + 8, msg, SMALL, MUTED)
		return
	}

	fr := &r.st.frames[ai]
	if len(fr.nodes) == 0 do return
	b := fr.nodes[0].box
	if b.w <= 0 || b.h <= 0 do return

	s := box.w / b.w
	if b.h * s < box.h do s = min(box.h / b.h, box.w / b.w)
	w := b.w * s
	d := dpr()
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
	d := now_unix() - t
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
	days := int(now_unix() / 86400 - t / 86400)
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
	id: i64
	{
		context.allocator = frame_alloc()
		page: i64
		id, page = create_project("Untitled project")
		p := load_designs(id)
		if f, err := new_design(p, page, "Frame 1", 0, 0); err == "" do _ = save_designs(p, {f})
	}

	app.projects = list_projects(sort = dash.sort, allocator = swap(&dash.projects_mem))
	open_project(id)
}

duplicate_project :: proc(id: i64) {
	context.allocator = frame_alloc()
	db_begin()
	t := now_unix()
	np := db_insert(
		`INSERT INTO projects (name, created_at, updated_at) SELECT name || ' copy', ?, ? FROM projects WHERE id = ?`,
		t,
		t,
		id,
	)

	pages := make(map[i64]i64)
	for pg in list_pages(id) {
		pages[pg.id] = db_insert(
			`INSERT INTO pages (project, name, position, cam_x, cam_y, zoom) SELECT ?, name, position, cam_x, cam_y, zoom FROM pages WHERE id = ?`,
			np,
			pg.id,
		)
	}

	if err := copy_designs(id, np, pages); err != "" {
		db_exec(`ROLLBACK`)
		toast(tprintf("Can't duplicate: %s", err))
		return
	}

	db_commit()
}
