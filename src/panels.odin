package designobo

import "core:math"
import "core:mem/virtual"
import "core:strconv"
import "core:strings"
import "db"
import r "render"
import sdl "vendor:sdl3"

// The editor's chrome, laid out like the web app's design canvas: the sidebar with the logo,
// pages and layers; floating controls over the canvas (sidebar toggle, Focus/Full, comments,
// the tool bar, zoom); the inspector or the comments on the right. Focus hides the side panels.

RIGHT_W :: f32(320)
COMMENTS_W :: f32(320)
HEADER_H :: f32(56)

Layer_Row :: struct {
	id, name, icon: string,
	depth:          int,
	kids:           bool,
	states:         bool,
}

Row_Ref :: struct {
	frame: int,
	slot:  int,
	node:  int,
	depth: int,
	y:     f32,
}

Rows_Key :: struct {
	gen, expanded: u64,
	frames:        int,
	data:          rawptr,
}

Panels :: struct {
	rows:            [dynamic]Row_Ref,
	rows_h:          f32,
	rows_key:        Rows_Key,
	expanded_ver:    u64,
	layers_scroll:   Scroll,
	pages_scroll:    Scroll,
	insp_scroll:     Scroll,
	expanded:        map[string]bool,
	expanded_arena:  virtual.Arena,
	sel_seen:        string,
	sel_seen_mem:    Swap,
	page_menu:       i64,
	renaming:        bool, // the project name in the sidebar is a field
	controls_hidden: bool, // the frames' controls (states.odin), hidden by the viewer
	sidebar_w:       f32, // dragged by its edge, like the web app's split
	pages_h:         f32,
	resizing:        int, // 1 the sidebar's width, 2 the pages' height
	page_drag:       i64,
	page_dragging:   bool,
	page_grab:       f32,
	page_drop:       int,
	page_lift:       f32,
	page_ghost:      f32,
	page_anim:       map[i64]f32,
	page_anim_until: f64,
	page_t:          f64,
}

panels: Panels

left_w :: proc() -> f32 {
	return app.focus ? 0 : sidebar_w()
}

sidebar_w :: proc() -> f32 {
	if panels.sidebar_w == 0 do panels.sidebar_w = 320
	return clamp(panels.sidebar_w, 260, max(260, min(640, plat.w - 360)))
}

right_w :: proc() -> f32 {
	if app.comments_open do return COMMENTS_W
	if app.focus || len(app.selection) == 0 do return 0
	return RIGHT_W
}

editor_chrome :: proc() {
	empty_canvas()
	if app.comments_open do comments_panel()
	else if right_w() > 0 do right_panel()
	if !app.focus do left_panel()
	else do drag_area({0, 0, 76, HEADER_H})
	canvas_controls()
}

// --- Left: logo, project, pages and layers.

left_panel :: proc() {
	W := sidebar_w()
	p := Rect{0, 0, W, plat.h}
	rect(p, PANEL)
	block(p)
	drag_area({0, 0, W, HEADER_H})
	hline(0, W, HEADER_H, LINE)

	home := LOGO
	no_drag(home)
	hid := id_of("home")
	if pressed(hid, home, "button", "All projects") do open_dashboard()
	if is_hot(hid) do set_cursor(.Pointer)
	logo_mark(home)
	tooltip(hid, home, "All projects  ⌘W")
	project_name({118, 13, W - 118 - 12, 31})

	// Pages, then a handle that sets their height, then Layers.
	y := HEADER_H + 1
	mid_text(18, y + 20, "Pages", BODY, TEXT, .Semibold)
	if icon_button(id_of("add-page"), {W - 36, y + 6, 28, 28}, .Plus, "New page") {
		id := db.create_page(app.project.id, tprintf("Page %d", len(app.pages) + 1))
		reload_pages(app.project.id)
		open_page(id)
	}

	y += 40

	if panels.pages_h == 0 do panels.pages_h = 328
	list_h := min(f32(len(app.pages)) * 36 - 4 + 8, panels.pages_h, plat.h - 200 - y)
	pages_list({0, y, W, max(list_h, 32)})
	y += max(list_h, 32)
	hline(0, W, y, LINE)
	handle := Rect{0, y - 4, W, 9}
	if pressed(id_of("pages-resize"), handle) do panels.resizing = 2
	if over(handle) || panels.resizing == 2 do set_cursor(.Resize_NS)

	if panels.resizing == 2 {
		panels.pages_h = clamp(plat.mouse.y - HEADER_H - 41, 72, plat.h - 200 - HEADER_H - 41)
		if plat.clicks >= 2 && plat.pressed do panels.pages_h = 328
	}

	y += 1
	mid_text(18, y + 20, "Layers", BODY, TEXT, .Semibold)
	y += 40
	layers_list({0, y, W, plat.h - y})

	vline(W - 1, 0, plat.h, LINE)
	edge := Rect{W - 4, HEADER_H, 8, plat.h - HEADER_H}
	if pressed(id_of("sidebar-resize"), edge) do panels.resizing = 1
	if over(edge) || panels.resizing == 1 do set_cursor(.Resize_EW)
	if panels.resizing == 1 do panels.sidebar_w = plat.mouse.x

	if plat.released && panels.resizing != 0 {
		pref_set("sidebar_w", tprintf("%d", int(sidebar_w())))
		pref_set("pages_h", tprintf("%d", int(panels.pages_h)))
		panels.resizing = 0
	}
}

// The project's name, a button that turns into a field in place to rename it, and the chevron
// that opens the project's menu.
project_name :: proc(a: Rect) {
	nid := id_of("project-name")
	name := app.project.name == "" ? "Untitled project" : app.project.name
	no_drag(a)

	if panels.renaming {
		if ui.focus != nid do field_focus(nid, app.project.name)
		rrect(a, 6, RAISED)
		stroke(a, 6, 1, ACCENT)

		if v, done := field(nid, a, app.project.name, weight = .Heading, frame = false); done {
			v := strings.trim_space(v)
			if v != "" && v != app.project.name {
				db.rename_project(app.project.id, v)
				app.project.name = swap_clone(&app.project_name, v)
			}
			panels.renaming = false
		}

		if ui.focus != nid do panels.renaming = false
		return
	}

	shown := fit(name, BODY, a.w - 16 - 27, .Heading)
	nb := Rect{a.x, a.y, measure(shown, BODY, .Heading) + 16, a.h}
	cb := Rect{nb.x + nb.w, a.y, 27, a.h}
	cid := id_of("project-options")
	menu_open := ui.menu == id_of("project-menu-editor")
	group := over({nb.x, nb.y, nb.w + cb.w, nb.h}) || menu_open

	if group do rrect({nb.x, nb.y, nb.w + cb.w, nb.h}, 6, HOVER)
	if pressed(nid, nb, "button", "Rename project") do panels.renaming = true
	if is_hot(nid) do set_cursor(.Pointer)
	tooltip(nid, nb, "Rename project")
	mid_text(nb.x + 8, nb.y + nb.h / 2, shown, BODY, TEXT, .Heading)
	if pressed(cid, cb, "button", "Project options") do toggle_menu(id_of("project-menu-editor"), {nb.x, nb.y + nb.h + 4})

	if group do vline(cb.x, cb.y, cb.y + cb.h, LINE)
	if is_hot(cid) || menu_open do rrect({cb.x + 1, cb.y, cb.w - 1, cb.h}, 6, SURFACE_PRESSED)
	icon_in(.Chevron_Down, cb, is_hot(cid) || menu_open ? TEXT : TEXT2, 14)
	if is_hot(cid) do set_cursor(.Pointer)
	tooltip(cid, cb, "Project options")
}

pages_list :: proc(a: Rect) {
	dt := f32(clamp(ui.t - panels.page_t, 0, 0.05))
	panels.page_t = ui.t

	if panels.page_drag != 0 && !plat.down && !plat.released do panels.page_drag, panels.page_dragging = 0, false
	if panels.page_drag != 0 && !panels.page_dragging && plat.down {
		if d := plat.mouse - ui.press_at; d.x * d.x + d.y * d.y > 16 {
			panels.page_dragging = true
			panels.page_lift = 0
			ui.menu = 0
		}
	}

	top := scroll_begin(&panels.pages_scroll, a)
	n := len(app.pages)

	if panels.page_dragging {
		panels.page_lift = min(panels.page_lift + dt * 8, 1)
		if panels.page_lift < 1 do ui.busy = true
		panels.page_ghost = clamp(plat.mouse.y - panels.page_grab, a.y, a.y + a.h - 32)
		panels.page_drop = clamp(int(math.round((panels.page_ghost - top) / 36)), 0, n - 1)
	}

	k := 0
	for pg in app.pages {
		dragged := panels.page_dragging && pg.id == panels.page_drag
		if !dragged && panels.page_dragging && k == panels.page_drop do k += 1
		slot := f32(dragged ? panels.page_drop : k)
		if !dragged do k += 1

		y := top + page_place(pg.id, slot * 36, dt)
		row := Rect{8, y, a.w - 16, 32}
		if dragged || row.y + row.h < a.y || row.y > a.y + a.h do continue

		pid := id_of("page", int(pg.id))
		on := pg.id == app.page

		if ui.focus == pid {
			rrect(row, 6, RAISED)
			stroke(row, 6, 1, ACCENT)

			if name, done := field(pid, row, pg.name, weight = on ? .Medium : .Regular, pad = 10, frame = false);
			   done && strings.trim_space(name) != "" {
				db.rename_page(pg.id, strings.trim_space(name))
				for &q in app.pages do if q.id == pg.id {
					q.name = strings.clone(strings.trim_space(name), swap_alloc(&app.pages_mem))
				}
			}

			continue
		}

		hot := over(row) && !panels.page_dragging
		mb := Rect{row.x + row.w - 28, row.y + 4, 24, 24}
		mid := id_of("page-more", int(pg.id))
		menu_open := ui.menu == id_of("page-menu") && panels.page_menu == pg.id

		if (hot || menu_open) && pressed(mid, mb, "button", tprintf("Options %s", pg.name)) {
			if menu_open {
				ui.menu = 0
			} else {
				panels.page_menu = pg.id
				open_menu(id_of("page-menu"), {mb.x, mb.y + mb.h + 4})
			}
		} else {
			hit := clicked(pid, row, "page", pg.name)
			if ui.active == pid && plat.pressed {
				if plat.clicks >= 2 {
					field_focus(pid, pg.name)
				} else {
					panels.page_drag = pg.id
					panels.page_grab = plat.mouse.y - row.y
				}
			}
			if hit && !panels.page_dragging && ui.focus != pid && pg.id != app.page do open_page(pg.id)
		}

		if plat.rpressed && hot {
			panels.page_menu = pg.id
			open_menu(id_of("page-menu"), plat.mouse)
		}

		page_row(row, pg.name, on, hot)

		if hot || menu_open {
			if is_hot(mid) || menu_open do rrect(mb, 4, FILL_STRONG)
			icon_in(.More, mb, is_hot(mid) ? TEXT : TEXT2)
			if is_hot(mid) do set_cursor(.Pointer)
		}
	}

	if panels.page_dragging do page_drag_end(a, top)

	scroll_end(&panels.pages_scroll, a, f32(n) * 36 + 4)
}

@(private = "file")
page_row :: proc(row: Rect, name: string, on, hot: bool) {
	if on || hot do rrect(row, 6, HOVER)

	mid_text(
		row.x + 10,
		row.y + 16,
		fit(name, BODY, row.w - 20 - 24, on ? .Medium : .Regular),
		BODY,
		on ? TEXT : TEXT2,
		on ? .Medium : .Regular,
	)
}

@(private = "file")
page_place :: proc(id: i64, to, dt: f32) -> f32 {
	cur, ok := panels.page_anim[id]
	if !ok || (!panels.page_dragging && ui.t >= panels.page_anim_until) {
		panels.page_anim[id] = to
		return to
	}

	cur += (to - cur) * (1 - math.exp(-dt * 16))
	if abs(cur - to) < 0.5 do cur = to
	else do ui.busy = true

	panels.page_anim[id] = cur
	return cur
}

@(private = "file")
page_drag_end :: proc(a: Rect, top: f32) {
	pg: db.Page
	for q in app.pages do if q.id == panels.page_drag do pg = q

	e := 1 - (1 - panels.page_lift) * (1 - panels.page_lift)
	g := Rect{8, panels.page_ghost, a.w - 16, 32}
	shadow(g, 6, {0, 4 + 6 * e}, 10 + 14 * e, shade(BLACK, u8(50 + 70 * e)))
	rrect(g, 6, RAISED)
	page_row(g, pg.name, pg.id == app.page, false)
	set_cursor(.Grabbing)

	cancel := key(sdl.K_ESCAPE)
	if !plat.released && !cancel do return

	panels.page_anim[pg.id] = g.y - top
	if !cancel {
		db.begin()
		db.move_page(app.project.id, pg.id, panels.page_drop)
		db.project_touch(app.project.id)
		db.commit()
		reload_pages(app.project.id)
	}

	panels.page_anim_until = ui.t + 0.7
	panels.page_drag, panels.page_dragging = 0, false
	ui.busy = true
}

editor_menus :: proc() {
	project := []Menu_Item {
		{label = "Rename project", icon = .Pencil},
		{label = "Duplicate project", icon = .Copy},
		{label = "Delete project", icon = .Trash, danger = true, line = true},
	}
	switch menu(id_of("project-menu-editor"), project, 240) {
	case 0:
		panels.renaming = true
	case 1:
		duplicate_project(app.project.id)
		toast("Duplicated: it's on the projects page")
	case 2:
		open_dialog(.Delete, app.project.id, app.project.name)
	}

	pages := []Menu_Item {
		{label = "Rename page", icon = .Pencil},
		{label = "Delete page", icon = .Trash, danger = true, line = true},
	}
	switch menu(id_of("page-menu"), pages) {
	case 0:
		for pg in app.pages do if pg.id == panels.page_menu do field_focus(id_of("page", int(pg.id)), pg.name)
	case 1:
		if len(app.pages) <= 1 {
			toast("A project keeps at least one page")
			return
		}

		db.begin()
		db.delete_page(panels.page_menu)
		db.project_touch(app.project.id)
		db.commit()
		reload_pages(app.project.id)
		clear_history()
		open_page(app.pages[0].id)
	}

	zoom := []Menu_Item {
		{label = "Zoom to fit"},
		{label = "Zoom to selection"},
		{label = "50%", line = true},
		{label = "100%"},
		{label = "200%"},
	}
	switch menu(id_of("zoom"), zoom, 180) {
	case 0:
		fit_view()
	case 1:
		zoom_to_selection()
	case 2:
		zoom_center(0.5 / r.st.cam.zoom)
	case 3:
		zoom_center(1 / r.st.cam.zoom)
	case 4:
		zoom_center(2 / r.st.cam.zoom)
	}
}

// Rows of every frame on the page, the ones holding the selection unfolded to it.
frame_has_children :: proc(f: ^Design, key: string) -> bool {
	if f.read == .Read do return len(f.doc.root.children) > 0
	i := r.frame_slot(key)
	return r.frame_has_kids(i)
}

frame_key_buf :: proc(buf: []u8, id: i64) -> string {
	n := len(strconv.write_int(buf, id, 10))
	buf[n], buf[n + 1] = '-', '0'
	return string(buf[:n + 2])
}

layers_list :: proc(a: Rect) {
	sel := strings.join(app.selection[:], "\n", frame_alloc())
	if sel != panels.sel_seen {
		found := true
		for id in app.selection do found = expand_to(id) && found
		if found do panels.sel_seen = swap_clone(&panels.sel_seen_mem, sel)
	}

	key := Rows_Key{r.st.scene_gen, panels.expanded_ver, len(app.frames), raw_data(app.frames)}
	if key != panels.rows_key {
		panels.rows_key = key
		build_layer_rows()
	}

	top := scroll_begin(&panels.layers_scroll, a)
	hovered := ""
	bottom := a.y + a.h

	lo, hi := 0, len(panels.rows)
	for lo < hi {
		mid := (lo + hi) / 2
		if top + panels.rows[mid].y + 32 < a.y do lo = mid + 1
		else do hi = mid
	}

	for ref in panels.rows[lo:] {
		y := top + ref.y
		if y > bottom do break
		row, ok := layer_row_of(ref)
		if !ok {
			panels.rows_key = {}
			break
		}
		layer_row(a, y, row, &hovered)
	}

	scroll_end(&panels.layers_scroll, a, panels.rows_h + 8)
	if hovered != "" do r.set_highlight_ids(0, hovered)
}

build_layer_rows :: proc() {
	clear(&panels.rows)
	y: f32 = 0
	buf: [32]u8

	walk :: proc(fi, slot, p, depth: int, y: ^f32) {
		fr := &r.st.frames[slot]
		#reverse for c in r.children_of(fr, p) {
			append(&panels.rows, Row_Ref{fi, slot, c, depth, y^})
			y^ += 32
			if fr.nodes[c].end > u32(c) + 1 && panels.expanded[r.str_get(fr, fr.nodes[c].id)] {
				walk(fi, slot, c, depth + 1, y)
			}
		}
	}

	#reverse for f, fi in app.frames {
		append(&panels.rows, Row_Ref{fi, -1, -1, 0, y})
		y += 36
		key := frame_key_buf(buf[:], f.id)
		if !panels.expanded[key] do continue
		ref, ok := r.node_ref(key)
		if !ok || ref.node != 0 do continue
		walk(fi, int(ref.frame), 0, 1, &y)
	}

	panels.rows_h = y
}

layer_row_of :: proc(ref: Row_Ref) -> (Layer_Row, bool) {
	if ref.frame >= len(app.frames) do return {}, false
	f := app.frames[ref.frame]
	if ref.node < 0 {
		buf: [32]u8
		id := strings.clone(frame_key_buf(buf[:], f.id), frame_alloc())
		return {id, f.name, "frame", 0, frame_has_children(f, id), f.id in app.states}, true
	}

	if ref.slot >= len(r.st.frames) do return {}, false
	fr := &r.st.frames[ref.slot]
	if ref.node >= len(fr.nodes) do return {}, false
	n := &fr.nodes[ref.node]
	kids := n.end > u32(ref.node) + 1
	return {r.str_get(fr, n.id), r.layer_name(fr, n), r.layer_icon(fr, ref.node), ref.depth, kids, false}, true
}

layer_row :: proc(a: Rect, y: f32, row: Layer_Row, hovered: ^string) {
	h: f32 = row.depth == 0 ? 32 : 28
	rr := Rect{a.x + 8, y, a.w - 16, h}
	rid := id_of(row.id, 7)
	ix := rr.x + 22 + f32(row.depth) * 16
	tri := Rect{ix - 18, y + (h - 16) / 2, 16, 16}

	if row.kids &&
	   pressed(
		   id_of(row.id, 8),
		   tri,
		   "button",
		   tprintf("%s %s", panels.expanded[row.id] ? "Collapse" : "Expand", row.name),
	   ) {
		set_expanded(row.id, !panels.expanded[row.id])
	} else if pressed(rid, rr, "layer", row.name) {
		if .Shift in plat.mods {
			toggle_selected(row.id)
		} else {
			select_only(row.id)
			center_frame(frame_of_node(row.id))
		}
		if r.st.te.active do end_text_edit()
	}

	on := is_selected(row.id)
	if on do rrect(rr, 6, ACCENT_SOFT)
	else if is_hot(rid) || is_hot(id_of(row.id, 8)) {
		rrect(rr, 6, HOVER)
		hovered^ = strings.clone(row.id, frame_alloc())
	}

	if row.kids {
		icon_in(panels.expanded[row.id] ? .Chevron_Down : .Chevron_Right, tri, MUTED, 12)
	}

	ic, c := layer_icon(row)
	icon_in(ic, {ix, y, 14, h}, c, 14)
	tx := ix + 22
	mid_text(tx, y + h / 2, fit(row.name, BODY, rr.x + rr.w - tx - 8), BODY, on ? TEXT : TEXT2)
}

// The web app's layer icons: a frame with states is a component.
layer_icon :: proc(row: Layer_Row) -> (Icon, Color) {
	if row.states do return .Component, COMPONENT

	switch row.icon {
	case "frame":
		return .Frame, MUTED
	case "text":
		return .Text, MUTED
	case "image":
		return .Image, MUTED
	case "svg":
		return .Shapes, MUTED
	case "row":
		return .Row, MUTED
	case "column":
		return .Column, MUTED
	}

	return .Rect, MUTED
}

set_expanded :: proc(id: string, on: bool) {
	panels.expanded_ver += 1
	if on {
		if id not_in panels.expanded do panels.expanded[strings.clone(id, virtual.arena_allocator(&panels.expanded_arena))] = true
		else do panels.expanded[id] = true
	} else if id in panels.expanded {
		panels.expanded[id] = false
	}
}

expand_to :: proc(id: string) -> bool {
	ref, ok := r.node_ref(id)
	if !ok do return false

	fr := &r.st.frames[ref.frame]
	for a := int(fr.nodes[ref.node].parent);; a = int(fr.nodes[a].parent) {
		set_expanded(r.str_get(fr, fr.nodes[a].id), true)
		if a == 0 do break
	}

	return true
}

// --- Over the canvas.

canvas_controls :: proc() {
	c := canvas_rect()

	// Sidebar toggle, top left; in Focus the logo leads back home.
	tb := Rect{c.x + 12, 12, 32, 32}
	if app.focus {
		home := LOGO
		no_drag(home)
		hid := id_of("home")
		if pressed(hid, home, "button", "All projects") do open_dashboard()
		if is_hot(hid) do set_cursor(.Pointer)
		logo_mark(home)
		tooltip(hid, home, "All projects  ⌘W")

		tb.x = home.x + home.w + 12
	}

	no_drag(tb)
	if icon_button(
		id_of("sidebar-toggle"),
		tb,
		app.focus ? .Panel_Open : .Panel_Close,
		app.focus ? "Show sidebar  F" : "Hide sidebar  F",
		style = .Secondary,
		press = true,
	) {
		set_focus(!app.focus)
	}

	// Focus / Full and the comments, top right.
	cb := Rect{c.x + c.w - 16 - 32, 12, 32, 32}

	open := 0
	for cm in app.comments do if cm.resolved_at == 0 do open += 1

	if icon_button(
		id_of("comments-toggle"),
		cb,
		.Comment,
		"Comments",
		app.comments_open,
		style = .Secondary,
		press = true,
	) {
		app.comments_open = !app.comments_open
	}

	if open > 0 {
		label := tprintf("%d", open)
		w := max(measure(label, SMALL, .Semibold) + 8, 16)
		badge := Rect{cb.x + cb.w + 6 - w, cb.y - 6, w, 16}

		rrect(badge, 8, ACCENT)
		mid_text(badge.x + (w - measure(label, SMALL, .Semibold)) / 2, badge.y + 8, label, SMALL, WHITE, .Semibold)
	}

	modes := [2]string{"Focus", "Full"}
	bw := [2]f32{measure(modes[0], SMALL) + 16, measure(modes[1], SMALL) + 16}

	seg := Rect{0, cb.y, bw[0] + bw[1] + 8, 32}
	seg.x = cb.x - 12 - seg.w
	rrect(seg, 6, PANEL)
	stroke(seg, 6, 1, LINE)
	block(seg)
	bx := seg.x + 3

	for mode, i in modes {
		b := Rect{bx, seg.y + 3, bw[i], 26}
		bx += bw[i] + 2
		bid := id_of("focus-mode", i)
		focus := i == 0

		if pressed(bid, b, "button", mode) do set_focus(focus)

		on := app.focus == focus
		if on do rrect(b, 4, RAISED)
		if is_hot(bid) do set_cursor(.Pointer)
		mid_text(b.x + 8, b.y + 13, mode, SMALL, on || is_hot(bid) ? TEXT : TEXT2)
		tooltip(bid, b, focus ? "Hide the panels  F" : "Show the panels  F")
	}

	tool_bar(c)
	zoom_control(c)
	states_panel()
}

set_focus :: proc(on: bool) {
	app.focus = on
	pref_set("focus", on ? "1" : "")
}

Tool_Button :: struct {
	tool: Tool,
	icon: Icon,
	tip:  string,
}

// The web app's design toolbar: Select, Hand and Comment, then undo and redo. The drawing tools
// (A, R, T) stay on their keys.
tool_bar :: proc(c: Rect) {
	tools := [?]Tool_Button {
		{.Move, .Move, "Select  V"},
		{.Hand, .Hand, "Hand  H"},
		{.Comment, .Comment_Add, "Comment  C"},
	}

	w := f32(2 + 8 + 5 * 32 + 4 * 4 + 5)
	bar := Rect{c.x + (c.w - w) / 2, plat.h - 16 - 42, w, 42}

	shadow(bar, 8, {0, 12}, 32, shade(BLACK, 77))
	rrect(bar, 8, RAISED)
	stroke(bar, 8, 1, LINE)
	block(bar)

	x := bar.x + 5
	for t in tools {
		on := app.tool == t.tool || (t.tool == .Move && (app.tool == .Frame || app.tool == .Rect || app.tool == .Text))

		if icon_button(
			id_of("tool", int(t.tool)),
			{x, bar.y + 5, 32, 32},
			t.icon,
			t.tip,
			on,
			true,
			true,
			.Raised,
			press = true,
		) {
			app.tool = t.tool
			comment_cancel()
		}

		x += 36
	}

	vline(x + 2, bar.y + 12, bar.y + 30, LINE)
	x += 9
	if icon_button(id_of("undo"), {x, bar.y + 5, 32, 32}, .Undo, "Undo  ⌘Z", false, len(app.undo) > 0, true, .Raised) do undo()
	x += 36
	if icon_button(id_of("redo"), {x, bar.y + 5, 32, 32}, .Redo, "Redo  ⇧⌘Z", false, len(app.redo) > 0, true, .Raised) do redo()
}

CANVAS_COLORS :: [4]struct {
	label: string,
	hex:   u32,
}{{"Default", 0x22252a}, {"Gray", 0xbdbdbd}, {"Light gray", 0xf5f5f5}, {"White", 0xffffff}}

zoom_control :: proc(c: Rect) {
	w := f32(2 + 8 + 32 + 48 + 32 + 9 + 32 + 9 + 32 + 4)
	z := Rect{c.x + c.w - 16 - w, plat.h - 16 - 42, w, 42}

	shadow(z, 8, {0, 12}, 32, shade(BLACK, 77))
	rrect(z, 8, RAISED)
	stroke(z, 8, 1, LINE)
	block(z)

	x := z.x + 5
	if icon_button(id_of("zoom-out"), {x, z.y + 5, 32, 32}, .Minus, "Zoom out  ⌘-", false, true, true, .Raised, press = true) do zoom_center(1 / ZOOM_STEP)
	x += 34

	pb := Rect{x, z.y + 5, 48, 32}
	pid := id_of("zoom")
	if pressed(pid, pb, "button", "Zoom") do toggle_menu(pid, {z.x + z.w - 180, z.y - 4 - 5 * 32 - 19})
	if is_hot(pid) {
		rrect(pb, 6, FILL_STRONG)
		set_cursor(.Pointer)
	}

	pct := tprintf("%d%%", int(r.st.cam.zoom * 100 + 0.5))
	mid_text(pb.x + (pb.w - measure(pct, SMALL)) / 2, pb.y + 16, pct, SMALL, TEXT2)

	x += 50
	if icon_button(id_of("zoom-in"), {x, z.y + 5, 32, 32}, .Plus, "Zoom in  ⌘+", false, true, true, .Raised, press = true) do zoom_center(ZOOM_STEP)

	x += 32
	vline(x + 4, z.y + 11, z.y + 31, LINE)
	x += 9

	fb := Rect{x, z.y + 5, 32, 32}
	fid := id_of("fit")
	if pressed(fid, fb, "button", "Fit") do fit_view()
	if is_hot(fid) {
		rrect(fb, 6, FILL_STRONG)
		set_cursor(.Pointer)
	}

	mid_text(fb.x + (fb.w - measure("FIT", SMALL)) / 2, fb.y + 16, "FIT", SMALL, TEXT2)
	tooltip(fid, fb, "Fit all frames  ⇧1", true)

	x += 32
	vline(x + 4, z.y + 11, z.y + 31, LINE)
	x += 9

	sb := Rect{x, z.y + 5, 32, 32}
	sid := id_of("canvas-color")
	if pressed(sid, sb, "button", "Canvas color") do toggle_menu(sid, {z.x + z.w - 224, z.y - 8 - 92})
	if is_hot(sid) || ui.menu == sid {
		rrect(sb, 6, FILL_STRONG)
		set_cursor(.Pointer)
	}

	sw := Rect{sb.x + 8, sb.y + 8, 16, 16}
	rrect(sw, 8, r.st.background)
	stroke(sw, 8, 1, shade(WHITE, 64))
	tooltip(sid, sb, "Canvas color", true)

	canvas_color_popover(sid)
}

// The canvas color presets, a popover over the zoom control.
canvas_color_popover :: proc(id: u64) {
	if ui.menu != id do return

	a := Rect{ui.menu_at.x, ui.menu_at.y, 224, 92}
	shadow(a, 8, {0, 12}, 32, shade(BLACK, 77))
	rrect(a, 8, RAISED)
	stroke(a, 8, 1, LINE)
	block(a)

	mid_text(a.x + 12, a.y + 21, "Canvas", SMALL, TEXT2)
	x := a.x + 12
	for col, i in CANVAS_COLORS {
		b := Rect{x, a.y + 40, 28, 28}
		bid := id_of("canvas-preset", i)
		c := rgb(col.hex)
		on := r.st.background == c

		if clicked(bid, b, "button", col.label) {
			r.st.background = c
			pref_set("canvas_color", i == 0 ? "" : tprintf("%06x", col.hex))
			r.st.dirty = true
		}

		if on do stroke(inset(b, -1), 8, 2, ACCENT)
		else if is_hot(bid) do rrect(b, 7, FILL_STRONG)

		rrect(inset(b, 2), 12, c)
		stroke(inset(b, 2), 12, 1, shade(WHITE, 64))
		if is_hot(bid) do set_cursor(.Pointer)
		tooltip(bid, b, col.label)
		x += 36
	}

	away := plat.pressed && !contains(a, plat.mouse) && !ui.menu_fresh
	ui.menu_fresh = false
	if key(sdl.K_ESCAPE) || away {
		ui.menu = 0
		if away do plat.pressed = false
	}
}
