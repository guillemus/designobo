package designobo

import "core:math"
import r "render"
import sdl "vendor:sdl3"

// The projects page, laid out like the web app's: a sidebar with the logo and New project; the
// title with search and sort; favorites (starred, dragged into order) above all projects; cards
// that draw each project's largest first-page frame live. Any card drags into Favorites, and a
// favorite dragged out of them leaves.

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
	drag:          i64, // the project pressed, then dragged once it moves
	drag_fav:      bool, // pressed among the favorites
	drag_at:       [2]f32, // where the press was, from the card's top left
	dragging:      bool,
	drop:          int, // where it would land among the favorites, -1 outside them
	region:        Rect, // the favorites' drop area this frame
	ghost:         Rect, // the dragged card as drawn
	lift:          f32, // 0 to 1 as the card rises off the page
	card:          [3]f32, // card width, height and thumbnail height
	top:           f32, // the content's top this frame (scrolling moves it)
	// Where cards are drawn, in content coordinates, so they glide to new places after a drag.
	anim:          map[u64]Rect,
	anim_until:    f64,
	last_t:        f64,
	dt:            f32,
}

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
	dash.dt = f32(clamp(ui.t - dash.last_t, 0, 0.05))
	dash.last_t = ui.t
	drag_start()


	top := scroll_begin(&dash.scroll, main_area)
	dash.top = top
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

	dash.drop = -1
	dash.region = {}
	if len(dash.favorites) > 0 || dash.dragging {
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
		project_card(p, place(tprintf("card%d", p.id), {cx, cy, card_w, card_h}), thumb_h, "card")
		k += 1
	}

	rows := (k + cols - 1) / cols
	y += f32(rows) * (card_h + GAP)
	scroll_end(&dash.scroll, main_area, y - top + 60)
	drag_area({SIDEBAR_W, 0, plat.w - SIDEBAR_W, 40})
	drag_end()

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

// The starred projects. While a card is dragged they're a drop area: the cards part where it
// would land. Returns the bottom.
favorites_grid :: proc(x0, y0, card_w, card_h, thumb_h: f32, cols: int) -> f32 {
	slot :: proc(i, cols: int, x0, y0, w, h: f32) -> Rect {
		return {x0 + f32(i % cols) * (w + GAP), y0 + f32(i / cols) * (h + GAP), w, h}
	}

	items := make([dynamic]Project, frame_alloc())
	for p in dash.favorites do if !(dash.dragging && dash.drag_fav && p.id == dash.drag) do append(&items, p)

	// Room for one more while dragging, so the area keeps its size wherever the card goes.
	n := len(items) + (dash.dragging ? 1 : 0)
	rows := max((n + cols - 1) / cols, 1)
	w := f32(cols) * (card_w + GAP) - GAP
	h := f32(rows) * (card_h + GAP) - GAP
	dash.region = {x0 - 12, y0 - 12, w + 24, h + 24}
	target(id_of("favorites"), dash.region, "dropzone", "Favorites")

	if dash.dragging && over(dash.region) {
		best := f32(1e9)
		for i in 0 ..= len(items) {
			s := slot(i, cols, x0, y0, card_w, card_h)
			dx, dy := s.x + s.w / 2 - plat.mouse.x, s.y + thumb_h / 2 - plat.mouse.y
			if dd := dx * dx + dy * dy; dd < best {
				best = dd
				dash.drop = i
			}
		}
	}

	if dash.dragging && len(items) == 0 && dash.drop < 0 {
		// No favorites yet: one empty slot shows where they go.
		s := slot(0, cols, x0, y0, card_w, card_h)
		dashed({s.x, s.y, s.w, thumb_h}, LINE_STRONG)

		msg := "Drop here"
		mid_text(s.x + (s.w - measure(msg, BODY)) / 2, s.y + thumb_h / 2, msg, BODY, MUTED)
	}

	k := 0
	for p in items {
		if k == dash.drop do k += 1
		key := tprintf("fav%d", p.id)
		project_card(p, place(key, slot(k, cols, x0, y0, card_w, card_h)), thumb_h, "fav")
		k += 1
	}

	if dash.drop >= 0 {
		s := place("fav-drop", slot(dash.drop, cols, x0, y0, card_w, card_h))
		rrect({s.x, s.y, s.w, thumb_h}, 8, ACCENT_SOFT)
		stroke({s.x, s.y, s.w, thumb_h}, 8, 1.5, ACCENT)
	}

	return y0 + h
}

// The card's place: a, or on its way there for a moment after a drag changes the layout.
place :: proc(key: string, a: Rect) -> Rect {
	id := id_of(key)
	t := Rect{a.x, a.y - dash.top, a.w, a.h}
	cur, ok := dash.anim[id]
	if !ok || (!dash.dragging && ui.t >= dash.anim_until) {
		dash.anim[id] = t
		return a
	}

	k := 1 - math.exp(-dash.dt * 14)
	cur = {cur.x + (t.x - cur.x) * k, cur.y + (t.y - cur.y) * k, t.w, t.h}

	if abs(cur.x - t.x) + abs(cur.y - t.y) < 0.5 do cur = t
	else do ui.busy = true

	dash.anim[id] = cur
	return {cur.x, cur.y + dash.top, cur.w, cur.h}
}

// A pressed card becomes a drag once the pointer moves a little; near the top or bottom edge
// the page scrolls under it.
drag_start :: proc() {
	if dash.drag == 0 do return

	if !plat.down && !plat.released {
		dash.drag, dash.dragging = 0, false
		return
	}

	if !dash.dragging && plat.down {
		d := plat.mouse - ui.press_at
		if d.x * d.x + d.y * d.y > 16 {
			dash.dragging = true
			dash.lift = 0
			ui.menu = 0
		}
	}

	if dash.dragging {
		dash.lift = min(dash.lift + dash.dt * 8, 1)
		if dash.lift < 1 do ui.busy = true

		edge: f32 = 0
		if plat.mouse.y < 90 do edge = -(90 - plat.mouse.y) * 0.4
		if plat.mouse.y > plat.h - 60 do edge = (plat.mouse.y - (plat.h - 60)) * 0.4

		dash.scroll.y += edge
		dash.scroll.to += edge
		if plat.mouse.y < 90 || plat.mouse.y > plat.h - 60 do ui.busy = true
	}
}

// Draws the dragged card over everything and drops it on release: into the favorites where it
// would land, out of them when a favorite leaves their area, else back where it came from.
drag_end :: proc() {
	if !dash.dragging {
		if plat.released do dash.drag = 0
		return
	}

	p: Project
	for q in app.projects do if q.id == dash.drag do p = q

	cw, ch, th := dash.card[0], dash.card[1], dash.card[2]
	e := 1 - (1 - dash.lift) * (1 - dash.lift)
	s := 1 + 0.04 * e
	g := Rect{plat.mouse.x - dash.drag_at.x * s, plat.mouse.y - dash.drag_at.y * s, cw * s, th * s}
	dash.ghost = {g.x, g.y, cw, ch}
	shadow(g, 8, {0, 8 + 10 * e}, 20 + 20 * e, rgb(0x000000, u8(60 + 70 * e)))
	rrect(g, 8, PANEL)
	draw_cover(p, g)
	stroke(g, 8, 1, dash.drop >= 0 ? ACCENT : LINE_STRONG)

	hint := ""
	if dash.drop >= 0 && !dash.drag_fav do hint = "Add to favorites"
	if dash.drop < 0 && dash.drag_fav do hint = "Remove from favorites"

	if hint != "" {
		tw := measure(hint, SMALL, .Semibold) + 20
		b := Rect{g.x + (g.w - tw) / 2, g.y + g.h - 40, tw, 28}
		rrect(b, 14, dash.drop >= 0 ? ACCENT : rgb(0x111214, 235))
		mid_text(b.x + 10, b.y + 14, hint, SMALL, WHITE, .Semibold)
	}

	set_cursor(.Grabbing)

	cancel := key(sdl.K_ESCAPE)
	if !plat.released && !cancel do return

	id := dash.drag
	landed := Rect{dash.ghost.x, dash.ghost.y - dash.top, cw, ch}
	fav := dash.drag_fav

	switch {
	case !cancel && dash.drop >= 0:
		if !fav do set_favorite(id, true)
		move_favorite(id, dash.drop)
		fav = true
		dash.anim[id_of(tprintf("fav%d", id))] = landed

	case !cancel && fav:
		set_favorite(id, false)
		fav = false
		dash.anim[id_of(tprintf("card%d", id))] = landed
	case:
		dash.anim[id_of(tprintf("%s%d", fav ? "fav" : "card", id))] = landed
	}

	for &q in app.projects do if q.id == id do q.favorite = fav
	dashboard_reload()

	dash.anim_until = ui.t + 0.7
	dash.drag, dash.dragging = 0, false
	ui.busy = true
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

	if dash.dragging && dash.drag == p.id && (kind == "fav") == dash.drag_fav {
		// Where the dragged card came from.
		dashed(thumb, LINE)
		return
	}

	hot := over(a) && !dash.dragging
	if clicked(cid, thumb, "project", p.name == "" ? "Untitled project" : p.name) && !dash.dragging do open_project(p.id)

	if pressed(cid, thumb) {
		dash.drag = p.id
		dash.drag_fav = kind == "fav"
		dash.drag_at = plat.mouse - {a.x, a.y}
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
		star := Rect{thumb.x + 8, thumb.y + 8, 32, 32}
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
		mb := Rect{thumb.x + thumb.w - 40, thumb.y + 8, 32, 32}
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
draw_cover :: proc(p: Project, box: Rect) {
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
	rad := 8 * d
	r.draw_frame(fr, t, view, clip = {view.x, view.y, view.w, view.h}, radii = {rad, rad, rad, rad})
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
