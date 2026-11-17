package designobo

import "base:runtime"
import "core:strings"
import r "render"
import sdl "vendor:sdl3"

// Back and forward between places, like a browser: the mouse's side buttons, or ⌘[ and ⌘].
// A place is the dashboard, or a page of a project with its camera and selection. Jumps add
// places (opening a project, a page, the dashboard, a palette result); panning and selecting
// don't. In memory only.

Place :: struct {
	project: i64, // 0 for the dashboard
	page:    i64,
	cam:     [3]f64,
	sel:     string, // selected node ids, one per line
}

Nav :: struct {
	back, fwd: [dynamic]Place,
	inside:    int, // nested opens, and going back or forward, record nothing
	ready:     bool, // something has been shown
	mem:       Swap,
}

nav: Nav

NAV_MAX :: 50

here :: proc() -> Place {
	if app.screen == .Dashboard do return {}
	return {
		project = app.project.id,
		page = app.page,
		cam = {r.st.cam.x, r.st.cam.y, r.st.cam.zoom},
		sel = strings.join(app.selection[:], "\n", nav_alloc()),
	}
}

// Places drop out one by one, so once the arena is big the live ones move to a fresh one.
nav_alloc :: proc() -> runtime.Allocator {
	if nav.mem.arenas[nav.mem.cur].total_used > 64 << 10 {
		a := swap(&nav.mem)
		for &p in nav.back do p.sel = strings.clone(p.sel, a)
		for &p in nav.fwd do p.sel = strings.clone(p.sel, a)
	}

	return swap_alloc(&nav.mem)
}

same_place :: proc(a, b: Place) -> bool {
	return a.project == b.project && a.page == b.page && a.cam == b.cam && a.sel == b.sel
}

// Called before any jump: remembers where we were, and drops the way forward.
nav_leave :: proc() {
	if !nav.ready || nav.inside > 0 || app.bare do return
	p := here()
	if n := len(nav.back); n == 0 || !same_place(nav.back[n - 1], p) {
		append(&nav.back, p)
		if len(nav.back) > NAV_MAX do ordered_remove(&nav.back, 0)
	}

	clear(&nav.fwd)
}

// Steps back (dir < 0) or forward, skipping places deleted since.
nav_go :: proc(dir: int) {
	from, to := &nav.back, &nav.fwd
	if dir > 0 do from, to = &nav.fwd, &nav.back

	for len(from) > 0 {
		p := pop(from)
		if !place_exists(p) do continue

		append(to, here())
		nav.inside += 1
		defer nav.inside -= 1

		if p.project == 0 {
			open_dashboard()
			return
		}

		if app.screen == .Editor && app.project.id == p.project {
			if app.page != p.page do open_page(p.page)
		} else {
			open_project(p.project, p.page)
		}

		r.camera_set_view(p.cam.x, p.cam.y, p.cam.z)
		ids := strings.split(p.sel, "\n", frame_alloc())
		if p.sel == "" do ids = nil
		select_only(..ids)
		prune_selection()

		return
	}
}

place_exists :: proc(p: Place) -> bool {
	if p.project == 0 do return true
	s := db_prepare(`SELECT count(*) FROM pages WHERE id = ? AND project = ?`, p.page, p.project)
	defer sqlite3_finalize(s)
	return sqlite3_step(s) == SQLITE_ROW && col_int(s, 0) > 0
}

nav_keys :: proc() {
	if dlg.kind != .None || pal.open || app.bare do return

	if plat.nav != 0 {
		nav_go(plat.nav)
		return
	}

	if ui.focus != 0 || r.st.te.active do return
	if key(sdl.K_LEFTBRACKET, {.Cmd}) do nav_go(-1)
	if key(sdl.K_RIGHTBRACKET, {.Cmd}) do nav_go(1)
}
