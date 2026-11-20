package designobo

import "core:math"
import "core:mem/virtual"
import "core:strconv"
import "core:strings"
import "db"
import r "render"
import "theme"
import "ui"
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
	if ui.open({dir = .Row, width = ui.grow(), height = ui.grow()}) {
		if !app.focus do left_panel()
		if ui.open({name = "canvas-area", width = ui.grow(), height = ui.grow()}) {
			empty_canvas()
			canvas_controls()
		}
		if app.comments_open do comments_panel()
		else if right_w() > 0 do right_panel()
	}
	if app.focus do ui.box({float = {to = .Rect, rect = {0, 0, 76, HEADER_H}}, width = ui.fixed(76), height = ui.fixed(HEADER_H), drag_window = true})
}

// --- Left: logo, project, pages and layers.

home_button :: proc() {
	if ui.open({width = ui.fixed(LOGO.w), height = ui.fixed(LOGO.h), role = "button", label = "All projects"}) {
		if ui.pressed() do open_dashboard()
		ui.clickable()
		logo_mark()
		ui.tooltip("All projects  ⌘W")
	}
}

left_panel :: proc() {
	W := sidebar_w()
	if ui.open({width = ui.fixed(W), height = ui.grow(), fill = theme.CANVAS, line = theme.LINE, edges = {.Right}}) {
		if ui.open(
			{
				dir = .Row,
				width = ui.grow(),
				height = ui.fixed(HEADER_H + 1),
				padding = {left = LOGO.x, right = 12, bottom = 1},
				gap = 6,
				align = .Center,
				line = theme.LINE,
				edges = {.Bottom},
				drag_window = true,
			},
		) {
			home_button()
			project_name(W - 118 - 12)
		}

		if ui.open(
			{dir = .Row, width = ui.grow(), height = ui.fixed(40), padding = {left = 18, right = 8}, align = .Center},
		) {
			ui.label("Pages", {weight = .Semibold, width = ui.grow()})
			if ui.icon_button(.Plus, "New page", size = 28) {
				id := db.create_page(app.project.id, tprintf("Page %d", len(app.pages) + 1))
				reload_pages(app.project.id)
				open_page(id)
			}
		}

		if panels.pages_h == 0 do panels.pages_h = 328
		list_h := min(f32(len(app.pages)) * 36 - 4 + 8, panels.pages_h, plat.h - 200 - HEADER_H - 41)
		pages_list(max(list_h, 32))

		if ui.open({width = ui.grow(), height = ui.fixed(1), fill = theme.LINE}) {
			if ui.open(
				{
					float = {to = .Parent, on = .Left, self = .Left},
					width = ui.fixed(W),
					height = ui.fixed(9),
					cursor = .Resize_NS,
				},
			) {
				if ui.pressed() do panels.resizing = 2
			}
		}
		if panels.resizing == 2 {
			set_cursor(.Resize_NS)
			panels.pages_h = clamp(plat.mouse.y - HEADER_H - 41, 72, plat.h - 200 - HEADER_H - 41)
			if plat.clicks >= 2 && plat.pressed do panels.pages_h = 328
		}

		if ui.open({dir = .Row, width = ui.grow(), height = ui.fixed(40), padding = {left = 18}, align = .Center}) {
			ui.label("Layers", {weight = .Semibold})
		}
		layers_list()

		if ui.open(
			{
				float = {to = .Parent, on = .Top_Right, self = .Top, offset = {0, HEADER_H}},
				width = ui.fixed(8),
				height = ui.fixed(plat.h - HEADER_H),
				cursor = .Resize_EW,
			},
		) {
			if ui.pressed() do panels.resizing = 1
		}
		if panels.resizing == 1 {
			set_cursor(.Resize_EW)
			panels.sidebar_w = plat.mouse.x
		}
	}

	if plat.released && panels.resizing != 0 {
		pref_set("sidebar_w", tprintf("%d", int(sidebar_w())))
		pref_set("pages_h", tprintf("%d", int(panels.pages_h)))
		panels.resizing = 0
	}
}

// The project's name, a button that turns into a field in place to rename it, and the chevron
// that opens the project's menu.
project_name :: proc(max_w: f32) {
	name := app.project.name == "" ? "Untitled project" : app.project.name

	if panels.renaming {
		if !ui.focused("project-name") do ui.focus_field("project-name", app.project.name)
		if v, done := ui.field(
			app.project.name,
			{
				name = "project-name",
				weight = .Heading,
				style = .Boxed,
				fill = theme.SURFACE_RAISED,
				height = ui.fixed(31),
			},
		); done {
			v := strings.trim_space(v)
			if v != "" && v != app.project.name {
				db.rename_project(app.project.id, v)
				app.project.name = swap_clone(&app.project_name, v)
			}
			panels.renaming = false
		}
		if !ui.focused("project-name") do panels.renaming = false
		return
	}

	menu_open := ui.menu_open("project-menu-editor")
	if ui.open({dir = .Row, width = ui.fit(0, max_w), height = ui.fixed(31), radius = 6}) {
		group := ui.current()
		hover := ui.hovered() || menu_open
		ui.fill(hover ? theme.SURFACE_RAISED : {})
		if ui.open(
			{
				dir = .Row,
				height = ui.grow(),
				padding = {x = 8},
				align = .Center,
				role = "button",
				label = "Rename project",
			},
		) {
			if ui.pressed() do panels.renaming = true
			ui.clickable()
			ui.label(name, {weight = .Heading})
			ui.tooltip("Rename project")
		}
		if ui.open(
			{
				width = ui.fixed(27),
				height = ui.grow(),
				align = .Center,
				justify = .Center,
				radius = 6,
				line = hover ? theme.LINE : {},
				edges = {.Left},
				role = "button",
				label = "Project options",
			},
		) {
			if ui.pressed() do ui.toggle_menu("project-menu-editor", anchor = group)
			on := ui.is_hot() || menu_open
			if on do ui.fill(theme.SURFACE_PRESSED)
			ui.icon(.Chevron_Down, on ? theme.INK : theme.INK_SECONDARY, 14)
			ui.tooltip("Project options")
		}
	}
}

PAGES_SCROLL :: "pages"

pages_list :: proc(h: f32) {
	dt := f32(clamp(ui.t - panels.page_t, 0, 0.05))
	panels.page_t = ui.t
	view := ui.scroll_view(ui.id(PAGES_SCROLL))
	top := view.y - ui.scroll_y(ui.id(PAGES_SCROLL))

	if panels.page_drag != 0 && !plat.down && !plat.released do panels.page_drag, panels.page_dragging = 0, false
	if panels.page_drag != 0 && !panels.page_dragging && plat.down {
		if d := plat.mouse - ui.press_at; d.x * d.x + d.y * d.y > 16 {
			panels.page_dragging = true
			panels.page_lift = 0
			ui.close_menu()
		}
	}

	n := len(app.pages)
	if panels.page_dragging {
		panels.page_lift = min(panels.page_lift + dt * 8, 1)
		if panels.page_lift < 1 do ui.busy = true
		panels.page_ghost = clamp(plat.mouse.y - panels.page_grab, view.y, view.y + view.h - 32)
		panels.page_drop = clamp(int(math.round((panels.page_ghost - top) / 36)), 0, n - 1)
	}

	if ui.open(
		{
			name = PAGES_SCROLL,
			width = ui.grow(),
			height = ui.fixed(h),
			scroll = true,
			padding = {x = 8, bottom = 4},
			gap = 4,
		},
	) {
		k, li := 0, 0
		for pg in app.pages {
			dragged := panels.page_dragging && pg.id == panels.page_drag
			if !dragged && panels.page_dragging && k == panels.page_drop do k += 1
			slot := f32(dragged ? panels.page_drop : k)
			if !dragged do k += 1
			y := page_place(pg.id, slot * 36, dt)
			if dragged do continue
			page_item(pg, y - f32(li) * 36)
			li += 1
		}
		if panels.page_dragging do ui.box({width = ui.grow(), height = ui.fixed(32)})
	}

	if panels.page_dragging do page_drag_end(top)
}

@(private = "file")
page_item :: proc(pg: db.Page, dy: f32) {
	on := pg.id == app.page
	weight: ui.Weight = on ? .Medium : .Regular
	fname := tprintf("page-%d", pg.id)

	if ui.focused(fname) {
		if name, done := ui.field(
			pg.name,
			{name = fname, weight = weight, pad = 10, style = .Boxed, fill = theme.SURFACE_RAISED, label = pg.name},
		); done && strings.trim_space(name) != "" {
			db.rename_page(pg.id, strings.trim_space(name))
			for &q in app.pages do if q.id == pg.id {
				q.name = strings.clone(strings.trim_space(name), swap_alloc(&app.pages_mem))
			}
		}
		return
	}

	menu_open := ui.menu_open("page-menu") && panels.page_menu == pg.id
	if ui.open(
		{
			dir = .Row,
			width = ui.grow(),
			height = ui.fixed(32),
			padding = {left = 10, right = 4},
			gap = 4,
			align = .Center,
			radius = 6,
			offset = {0, dy},
			key = int(pg.id),
			role = "page",
			label = pg.name,
		},
	) {
		hit := ui.clicked()
		if ui.pressed() {
			if plat.clicks >= 2 {
				ui.focus_field(fname, pg.name)
			} else {
				panels.page_drag = pg.id
				panels.page_grab = plat.mouse.y - ui.rect().y
			}
		}
		if hit && !panels.page_dragging && pg.id != app.page do open_page(pg.id)

		hot := ui.hovered() && !panels.page_dragging
		if plat.rpressed && hot {
			panels.page_menu = pg.id
			ui.open_menu_at("page-menu", plat.mouse)
		}
		ui.fill(on || hot ? theme.SURFACE_RAISED : {})
		ui.label(pg.name, {weight = weight, tone = on ? .Ink : .Secondary, width = ui.grow()})

		if hot || menu_open {
			if ui.open(
				{
					width = ui.fixed(24),
					height = ui.fixed(24),
					radius = 4,
					align = .Center,
					justify = .Center,
					role = "button",
					label = tprintf("Options %s", pg.name),
				},
			) {
				if ui.pressed() {
					panels.page_menu = pg.id
					ui.open_menu("page-menu")
				}
				mh := ui.is_hot()
				if mh || menu_open do ui.fill(theme.FILL_STRONG)
				ui.icon(.More, mh ? theme.INK : theme.INK_SECONDARY)
			}
		} else {
			ui.gap(24)
		}
	}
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
page_drag_end :: proc(top: f32) {
	pg: db.Page
	for q in app.pages do if q.id == panels.page_drag do pg = q

	e := 1 - (1 - panels.page_lift) * (1 - panels.page_lift)
	w := sidebar_w() - 16
	on := pg.id == app.page
	if ui.open(
		{
			float = {to = .Rect, rect = {8, panels.page_ghost, w, 32}, z = 10},
			dir = .Row,
			width = ui.fixed(w),
			height = ui.fixed(32),
			padding = {left = 10, right = 28},
			align = .Center,
			radius = 6,
			fill = theme.SURFACE_RAISED,
			shadow = {{0, 4 + 6 * e}, 10 + 14 * e, ui.shade(theme.BLACK, u8(50 + 70 * e))},
		},
	) {
		ui.label(pg.name, {weight = on ? .Medium : .Regular, tone = on ? .Ink : .Secondary, width = ui.grow()})
	}
	set_cursor(.Grabbing)

	cancel := ui.key(sdl.K_ESCAPE)
	if !plat.released && !cancel do return

	panels.page_anim[pg.id] = panels.page_ghost - top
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
	if ui.menu("canvas-menu", 176) {
		if ui.item("Make preview", .Image) do make_preview()
	}

	if ui.menu("project-menu-editor", 240) {
		if ui.item("Rename project", .Pencil) do panels.renaming = true
		if ui.item("Duplicate project", .Copy) {
			duplicate_project(app.project.id)
			toast("Duplicated: it's on the projects page")
		}
		ui.separator()
		if ui.item("Delete project", .Trash, danger = true) do open_dialog(.Delete, app.project.id, app.project.name)
	}

	if ui.menu("page-menu") {
		if ui.item("Rename page", .Pencil) {
			for pg in app.pages do if pg.id == panels.page_menu do ui.focus_field(tprintf("page-%d", pg.id), pg.name)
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
				open_page(app.pages[0].id)
			}
		}
	}

	if ui.menu("zoom", 180) {
		if ui.item("Zoom to fit") do fit_view()
		if ui.item("Zoom to selection") do zoom_to_selection()
		ui.separator()
		if ui.item("50%") do zoom_center(0.5 / r.st.cam.zoom)
		if ui.item("100%") do zoom_center(1 / r.st.cam.zoom)
		if ui.item("200%") do zoom_center(2 / r.st.cam.zoom)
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

LAYERS_SCROLL :: "layers"

layers_list :: proc() {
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

	sid := ui.id(LAYERS_SCROLL)
	sy := ui.scroll_y(sid)
	view := ui.scroll_view(sid)
	if view.h == 0 do view.h = plat.h
	hovered := ""

	lo, hi := 0, len(panels.rows)
	for lo < hi {
		mid := (lo + hi) / 2
		if panels.rows[mid].y + 32 < sy do lo = mid + 1
		else do hi = mid
	}

	if ui.open({name = LAYERS_SCROLL, width = ui.grow(), height = ui.grow(), scroll = true, padding = {bottom = 8}}) {
		start := lo < len(panels.rows) ? panels.rows[lo].y : panels.rows_h
		if start > 0 do ui.box({height = ui.fixed(start)})
		end := start
		for ref, i in panels.rows[lo:] {
			if ref.y > sy + view.h do break
			row, ok := layer_row_of(ref)
			if !ok {
				panels.rows_key = {}
				break
			}
			next := lo + i + 1 < len(panels.rows) ? panels.rows[lo + i + 1].y : panels.rows_h
			layer_row(row, next - ref.y, &hovered)
			end = next
		}
		if panels.rows_h > end do ui.box({height = ui.fixed(panels.rows_h - end)})
	}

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

layer_row :: proc(row: Layer_Row, step: f32, hovered: ^string) {
	h: f32 = row.depth == 0 ? 32 : 28
	key := int(ui.id(row.id))
	if ui.open({width = ui.grow(), height = ui.fixed(step), padding = {x = 8}, key = key}) {
		if ui.open(
			{
				dir = .Row,
				width = ui.grow(),
				height = ui.fixed(h),
				padding = {left = 4 + f32(row.depth) * 16, right = 8},
				gap = 2,
				align = .Center,
				radius = 6,
				role = "layer",
				label = row.name,
			},
		) {
			if ui.pressed() {
				if .Shift in plat.mods {
					toggle_selected(row.id)
				} else {
					select_only(row.id)
					center_frame(frame_of_node(row.id))
				}
				if r.st.te.active do end_text_edit()
			}
			on := is_selected(row.id)
			if on {
				ui.fill(theme.ACCENT_SOFT)
			} else if ui.hovered() {
				ui.fill(theme.SURFACE_RAISED)
				hovered^ = strings.clone(row.id, frame_alloc())
			}

			if row.kids {
				open := panels.expanded[row.id]
				if ui.open(
					{
						width = ui.fixed(16),
						height = ui.fixed(16),
						align = .Center,
						justify = .Center,
						role = "button",
						label = tprintf("%s %s", open ? "Collapse" : "Expand", row.name),
					},
				) {
					if ui.pressed() do set_expanded(row.id, !open)
					ui.icon(open ? .Chevron_Down : .Chevron_Right, theme.MUTED, 12)
				}
			} else {
				ui.gap(16)
			}

			ic, c := layer_icon(row)
			ui.icon(ic, c, 14)
			ui.gap(6)
			ui.label(row.name, {tone = on ? .Ink : .Secondary, width = ui.grow()})
		}
	}
}

// The web app's layer icons: a frame with states is a component.
layer_icon :: proc(row: Layer_Row) -> (ui.Icon, Color) {
	if row.states do return .Component, theme.COMPONENT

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
	}

	return .Rect, theme.MUTED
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
	// Sidebar toggle, top left; in Focus the logo leads back home.
	if ui.open(
		{dir = .Row, float = {to = .Parent, offset = {app.focus ? LOGO.x : 12, 12}}, gap = 12, align = .Center},
	) {
		if app.focus do home_button()
		if ui.icon_button(
			app.focus ? .Panel_Open : .Panel_Close,
			app.focus ? "Show sidebar  F" : "Hide sidebar  F",
			style = .Secondary,
			press = true,
		) {
			set_focus(!app.focus)
		}
	}

	// Focus / Full and the comments, top right.
	if ui.open(
		{
			dir = .Row,
			float = {to = .Parent, on = .Top_Right, self = .Top_Right, offset = {-16, 12}},
			gap = 12,
			align = .Center,
		},
	) {
		if ui.open(
			{
				dir = .Row,
				height = ui.fixed(32),
				padding = ui.all(3),
				gap = 2,
				radius = 6,
				fill = theme.CANVAS,
				line = theme.LINE,
			},
		) {
			for mode, i in ([2]string{"Focus", "Full"}) {
				focus := i == 0
				if ui.open(
					{
						height = ui.grow(),
						padding = {x = 8},
						radius = 4,
						align = .Center,
						justify = .Center,
						key = i,
						role = "button",
						label = mode,
					},
				) {
					if ui.pressed() do set_focus(focus)
					on := app.focus == focus
					hot := ui.is_hot()
					if on do ui.fill(theme.SURFACE_RAISED)
					ui.label(mode, {variant = .Label, tone = on || hot ? .Ink : .Secondary})
					ui.tooltip(focus ? "Hide the panels  F" : "Show the panels  F")
				}
			}
		}

		open := 0
		for cm in app.comments do if cm.resolved_at == 0 do open += 1
		if ui.open({}) {
			if ui.icon_button(.Comment, "Comments", app.comments_open, style = .Secondary, press = true) {
				app.comments_open = !app.comments_open
			}
			if open > 0 do ui.badge(tprintf("%d", open))
		}
	}

	tool_bar()
	zoom_control()
	states_panel()
}

set_focus :: proc(on: bool) {
	app.focus = on
	pref_set("focus", on ? "1" : "")
}

Tool_Button :: struct {
	tool: Tool,
	icon: ui.Icon,
	tip:  string,
}

toolbar_sep :: proc() {
	ui.box({width = ui.fixed(1), height = ui.fixed(18), fill = theme.LINE})
}

// The web app's design toolbar: Select, Hand and Comment, then undo and redo. The drawing tools
// (A, R, T) stay on their keys.
tool_bar :: proc() {
	tools := [?]Tool_Button {
		{.Move, .Move, "Select  V"},
		{.Hand, .Hand, "Hand  H"},
		{.Comment, .Comment_Add, "Comment  C"},
	}

	if ui.open(
		{
			dir = .Row,
			float = {to = .Parent, on = .Bottom, self = .Bottom, offset = {0, -16}},
			height = ui.fixed(42),
			padding = {x = 5},
			gap = 4,
			align = .Center,
			surface = .Popover,
		},
	) {
		for t in tools {
			on :=
				app.tool == t.tool ||
				(t.tool == .Move && (app.tool == .Frame || app.tool == .Rect || app.tool == .Text))
			if ui.icon_button(t.icon, t.tip, on, tip_above = true, style = .Raised, press = true) {
				app.tool = t.tool
				comment_cancel()
			}
		}
		toolbar_sep()
		if ui.icon_button(.Undo, "Undo  ⌘Z", enabled = len(app.undo) > 0, tip_above = true, style = .Raised) do undo()
		if ui.icon_button(.Redo, "Redo  ⇧⌘Z", enabled = len(app.redo) > 0, tip_above = true, style = .Raised) do redo()
	}
}

CANVAS_COLORS :: [4]struct {
	label: string,
	hex:   u32,
}{{"Default", 0x22252a}, {"Gray", 0xbdbdbd}, {"Light gray", 0xf5f5f5}, {"White", 0xffffff}}

zoom_control :: proc() {
	if ui.open(
		{
			dir = .Row,
			float = {to = .Parent, on = .Bottom_Right, self = .Bottom_Right, offset = {-16, -16}},
			height = ui.fixed(42),
			padding = {x = 5},
			gap = 4,
			align = .Center,
			surface = .Popover,
		},
	) {
		bar := ui.current()
		if ui.icon_button(.Minus, "Zoom out  ⌘-", tip_above = true, style = .Raised, press = true) do zoom_center(1 / ZOOM_STEP)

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
			if ui.pressed() do ui.toggle_menu("zoom", right = true, up = true, anchor = bar)
			if ui.is_hot() do ui.fill(theme.FILL_STRONG)
			ui.label(tprintf("%d%%", int(r.st.cam.zoom * 100 + 0.5)), {variant = .Label, tone = .Secondary})
		}

		if ui.icon_button(.Plus, "Zoom in  ⌘+", tip_above = true, style = .Raised, press = true) do zoom_center(ZOOM_STEP)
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
			if ui.pressed() do fit_view()
			if ui.is_hot() do ui.fill(theme.FILL_STRONG)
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
			if ui.pressed() do ui.toggle_menu("canvas-color", right = true, up = true, anchor = bar)
			if ui.is_hot() || ui.menu_open("canvas-color") do ui.fill(theme.FILL_STRONG)
			ui.box(
				{
					width = ui.fixed(16),
					height = ui.fixed(16),
					radius = 8,
					fill = r.st.background,
					line = ui.shade(theme.WHITE, 64),
				},
			)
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
			for col, i in CANVAS_COLORS {
				c := ui.rgb(col.hex)
				on := r.st.background == c
				if ui.open(
					{
						width = ui.fixed(28),
						height = ui.fixed(28),
						padding = ui.all(2),
						radius = 8,
						key = i,
						role = "button",
						label = col.label,
					},
				) {
					if ui.clicked() {
						r.st.background = c
						pref_set("canvas_color", i == 0 ? "" : tprintf("%06x", col.hex))
						r.st.dirty = true
					}
					if on {
						ui.line(theme.ACCENT)
						ui.line_width(2)
					} else if ui.is_hot() {
						ui.fill(theme.FILL_STRONG)
					}
					ui.box(
						{
							width = ui.grow(),
							height = ui.grow(),
							radius = 12,
							fill = c,
							line = ui.shade(theme.WHITE, 64),
						},
					)
					ui.tooltip(col.label)
				}
			}
		}
	}
}

menu_frame: i64

canvas_menu :: proc(p: [2]f32) {
	menu_frame = 0
	if ui.over_ui() do return
	zone, _, id := r.pick(f64(p.x), f64(p.y), "", {})
	if zone == .Node || zone == .Label do menu_frame = frame_of_node(id)
	if menu_frame != 0 do ui.open_menu_at("canvas-menu", p)
}

make_preview :: proc() {
	db.set_cover(app.project.id, menu_frame)
	toast("This is now the project's preview")
}
