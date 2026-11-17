package designobo

import "base:runtime"
import "core:fmt"
import "core:mem/virtual"
import "core:slice"
import "core:strconv"
import "core:strings"
import d "design"
import r "render"

Screen :: enum u8 {
	Dashboard,
	Editor,
}

Tool :: enum u8 {
	Move,
	Frame,
	Rect,
	Text,
	Hand,
	Comment,
}

App :: struct {
	screen:          Screen,
	projects:        [dynamic]Project,
	project:         Project,
	pages:           [dynamic]Page,
	page:            i64,
	// The open project's designs (or the dashboard covers'), in designs_arena, and the page's
	// frames among them in paint order.
	designs:         ^Designs,
	designs_arena:   virtual.Arena,
	frames:          [dynamic]^Design,
	selection:       [dynamic]string, // renderer node ids, owned
	tool:            Tool,
	undo:            [dynamic]Change,
	redo:            [dynamic]Change,
	tx:              Change,
	tx_depth:        int,
	toast:           string,
	toast_t:         f64,
	cam_saved:       [3]f64,
	cam_dirty:       f64, // when the camera last moved, 0 when saved
	covers:          bool, // the scene holds the dashboard's cover frames
	edit_arena:      virtual.Arena,
	focus:           bool, // Focus mode: the canvas without the side panels
	// The page's frames that have states, their names, and the state each frame shows (owned).
	states:          map[i64][dynamic]string,
	states_arena:    virtual.Arena,
	shown:           map[i64]string,
	comments:        [dynamic]Comment,
	comments_arena:  virtual.Arena,
	comments_open:   bool,
	comments_tab:    int,
	comments_scroll: Scroll,
	comment_sel:     i64,
	draft:           Draft,
	db_version:      i64,
	// Drawing one frame alone for `designobo screenshot`: no chrome, and nothing remembered.
	bare:            bool,
}

app: App

// A frame as it was before and after a change, absent when it did not exist: its row and
// stored design, in its change's arena.
Snap :: struct {
	id, page, position: i64,
	exists:             bool,
	name:               string,
	x, y:               f64,
	stored:             d.Stored_Frame,
}

Change :: struct {
	page:   i64,
	before: [dynamic]Snap,
	after:  [dynamic]Snap,
	sel:    [dynamic]string,
	arena:  ^virtual.Arena,
}

tprintf :: proc(format: string, args: ..any) -> string {
	return fmt.aprintf(format, ..args, allocator = frame_alloc())
}

// frame_key is the renderer id of frame id's root, its document's root id.
frame_key :: proc(id: i64) -> string {
	return tprintf("%d-0", id)
}

// The frame id a renderer node id belongs to, 0 if none.
frame_of_node :: proc(node: string) -> i64 {
	ref, ok := r.st.node_ids[node]
	if !ok do return 0
	n, _ := strconv.parse_i64(strings.truncate_to_byte(r.frame_id(&r.st.frames[ref.frame]), '-'))
	return n
}

is_root :: proc(node: string) -> bool {
	ref, ok := r.st.node_ids[node]
	return ok && ref.node == 0
}

frame_index :: proc(id: i64) -> int {
	for f, i in app.frames do if f.id == id do return i
	return -1
}

// The app's own strings (toasts, the selection) stay on the heap, whatever an edit allocates in.
toast :: proc(s: string) {
	context.allocator = runtime.default_allocator()
	delete(app.toast)
	app.toast = strings.clone(s)
	app.toast_t = now()
}

// --- The renderer's scene.

design_alloc :: proc() -> runtime.Allocator {
	return virtual.arena_allocator(&app.designs_arena)
}

// load_project_designs reads the open project's frames afresh, dropping what was read before.
load_project_designs :: proc(project: i64) {
	app.frames = {}
	virtual.arena_destroy(&app.designs_arena)
	_ = virtual.arena_init_growing(&app.designs_arena)
	context.allocator = design_alloc()
	app.designs = project != 0 ? load_designs(project) : nil
	page_frames()
}

// page_frames lists the page's frames in paint order.
page_frames :: proc() {
	app.frames = make([dynamic]^Design, design_alloc())
	if app.designs == nil do return
	for f in app.designs.frames do if f.page == app.page do append(&app.frames, f)
	slice.sort_by(
		app.frames[:],
		proc(a, b: ^Design) -> bool {return a.position < b.position || a.position == b.position && a.id < b.id},
	)
}

// draw_frame draws f on the canvas in the state it shows, its instances expanded.
draw_frame :: proc(f: ^Design, key := "") {
	key := key != "" ? key : frame_key(f.id)
	p := app.designs
	if !read_design(p, f) do return
	context.allocator = frame_alloc()
	state := app.shown[f.id]
	doc := d.expand_state(f.doc, state, &p.lib)
	if state != "" do doc = d.in_state(doc, state)
	r.put_frame(doc, r.Frame_Root{id = key, name = f.name, x = f.x, y = f.y})
}

// redraw draws again the page's frames of files and those placing them, however deep.
redraw :: proc(files: map[i64]bool) {
	context.allocator = frame_alloc()
	for f in app.frames {
		if !files[f.id] && (f.read != .Read || !places(app.designs, f.doc, files)) do continue
		draw_frame(f)
	}
}

clear_scene :: proc() {
	r.text_edit_stop()
	r.clear_frames()
}

// --- Screens.

// What the app remembers between runs besides the open project.
prefs_load :: proc() {
	dash.sort = pref_get("sort", frame_alloc()) == "name" ? .Name : .Edited
	if v, ok := strconv.parse_f64(pref_get("sidebar_w", frame_alloc())); ok do panels.sidebar_w = f32(v)
	if v, ok := strconv.parse_f64(pref_get("pages_h", frame_alloc())); ok do panels.pages_h = f32(v)
	panels.controls_hidden = pref_get("controls_hidden", frame_alloc()) != ""
	r.st.background = BG
	if v, ok := strconv.parse_u64(pref_get("canvas_color", frame_alloc()), 16); ok do r.st.background = rgb(u32(v))
}

open_dashboard :: proc() {
	nav_leave()
	save_camera_now()
	end_text_edit()
	comment_cancel()
	app.screen = .Dashboard
	clear_selection()
	clear_shown()
	for p in app.projects do delete(p.name)
	delete(app.projects)
	app.projects = list_projects(sort = dash.sort)
	dashboard_reload()
	clear_scene()
	load_project_designs(0)
	// Each project's card draws its first frame, live.
	for p in app.projects {
		if p.cover == 0 do continue
		{
			context.allocator = design_alloc()
			app.designs = load_designs(p.id)
		}
		if f := find_design(app.designs, p.cover); f != nil do draw_frame(f, tprintf("cover%d", p.id))
	}
	app.designs = nil
	app.covers = true
	pref_set("project", "")
	nav.ready = true
}

open_project :: proc(id: i64, page: i64 = 0) {
	nav_leave()
	nav.inside += 1
	defer nav.inside -= 1
	for p in app.projects {
		if p.id == id {
			delete(app.project.name)
			app.project = p
			app.project.name = strings.clone(p.name)
		}
	}
	if app.project.id != id {
		s := db_prepare(`SELECT name, page FROM projects WHERE id = ?`, id)
		if sqlite3_step(s) == SQLITE_ROW {
			delete(app.project.name)
			app.project = Project {
				id   = id,
				name = col_text(s, 0),
				page = col_int(s, 1),
			}
		}
		sqlite3_finalize(s)
	}
	for p in app.pages do delete(p.name)
	delete(app.pages)
	app.pages = list_pages(id)
	if len(app.pages) == 0 {
		create_page(id, "Page 1")
		app.pages = list_pages(id)
	}
	want := page != 0 ? page : app.project.page
	target := app.pages[0].id
	for p in app.pages do if p.id == want do target = p.id
	app.screen = .Editor
	app.covers = false
	ui.focus = 0
	app.focus = pref_get("focus", frame_alloc()) != ""
	app.comment_sel = 0
	clear_history()
	load_project_designs(id)
	pref_set("project", tprintf("%d", id))
	comments_reload()
	open_page(target)
}

open_page :: proc(page: i64) {
	nav_leave()
	save_camera_now()
	end_text_edit()
	comment_cancel()
	clear_selection()
	app.page = page
	if !app.bare do db_exec(`UPDATE projects SET page = ? WHERE id = ?`, page, app.project.id)
	clear_scene()
	clear_shown()
	reload_states()
	page_frames()
	for f in app.frames do draw_frame(f)
	cam: [3]f64
	for p in app.pages do if p.id == page do cam = p.cam
	if cam.z > 0 {
		r.camera_set_view(cam.x, cam.y, cam.z)
	} else if len(app.frames) == 0 {
		c := canvas_rect()
		r.camera_set_view(-f64(c.x + c.w / 2), -f64(c.y + c.h / 2), 1)
	} else {
		fit_view(glide = false)
	}
	cam_glide.on = false
	app.cam_saved = {r.st.cam.x, r.st.cam.y, r.st.cam.zoom}
	nav.ready = true
}

fit_view :: proc(glide := true) {
	before := cam_now()
	r.st.css_w, r.st.css_h = canvas_size()
	r.camera_fit_all(64)
	// The fit sees a viewport the size of the canvas at the window's origin; move it between the panels.
	c := canvas_rect()
	r.st.cam.x -= f64(c.x) / r.st.cam.zoom
	r.st.cam.y -= f64(c.y) / r.st.cam.zoom
	r.st.css_w, r.st.css_h = plat.w, plat.h
	r.st.dirty = true
	if glide do glide_from(before)
}

canvas_size :: proc() -> (f32, f32) {
	c := canvas_rect()
	return c.w, c.h
}

save_camera_now :: proc() {
	if app.screen != .Editor || app.page == 0 || app.bare do return
	cam := [3]f64{r.st.cam.x, r.st.cam.y, r.st.cam.zoom}
	if cam == app.cam_saved do return
	save_camera(app.page, cam)
	for &p in app.pages do if p.id == app.page do p.cam = cam
	app.cam_saved = cam
}

// --- Selection.

clear_selection :: proc() {
	context.allocator = runtime.default_allocator()
	for s in app.selection do delete(s)
	clear(&app.selection)
	sync_selection()
}

select_only :: proc(ids: ..string) {
	context.allocator = runtime.default_allocator()
	for s in app.selection do delete(s)
	clear(&app.selection)
	for id in ids do append(&app.selection, strings.clone(id))
	sync_selection()
}

toggle_selected :: proc(id: string) {
	context.allocator = runtime.default_allocator()
	for s, i in app.selection {
		if s == id {
			delete(s)
			ordered_remove(&app.selection, i)
			sync_selection()
			return
		}
	}
	append(&app.selection, strings.clone(id))
	sync_selection()
}

is_selected :: proc(id: string) -> bool {
	for s in app.selection do if s == id do return true
	return false
}

sync_selection :: proc() {
	r.set_highlight_ids(1, strings.join(app.selection[:], "\n", frame_alloc()))
}

// Drops selected ids the scene no longer has.
prune_selection :: proc() {
	context.allocator = runtime.default_allocator()
	for i := len(app.selection) - 1; i >= 0; i -= 1 {
		if _, ok := r.st.node_ids[app.selection[i]]; !ok {
			delete(app.selection[i])
			ordered_remove(&app.selection, i)
		}
	}
	sync_selection()
}

// --- Changes: every edit snapshots the frames it touches, saves them and can be undone.

// Changes nest: the outermost commit saves them all as one undo step.
tx_begin :: proc() {
	app.tx_depth += 1
	if app.tx_depth > 1 do return
	arena := new(virtual.Arena, runtime.default_allocator())
	_ = virtual.arena_init_growing(arena)
	a := virtual.arena_allocator(arena)
	app.tx = Change {
		page   = app.page,
		arena  = arena,
		before = make([dynamic]Snap, a),
		after  = make([dynamic]Snap, a),
		sel    = make([dynamic]string, a),
	}
	for s in app.selection do append(&app.tx.sel, strings.clone(s, a))
}

// Remembers frame id as it is before the change touches it.
tx_touch :: proc(id: i64) {
	for s in app.tx.before do if s.id == id do return
	append(&app.tx.before, snap_of(&app.tx, id))
}

// Remembers that the open change made frame id.
tx_made :: proc(id: i64) {
	append(&app.tx.before, Snap{id = id})
}

snap_of :: proc(c: ^Change, id: i64) -> Snap {
	context.allocator = virtual.arena_allocator(c.arena)
	f := find_design(app.designs, id)
	if f == nil do return {id = id}
	st := f.stored
	st.html = strings.clone(st.html)
	st.states = make([dynamic]string, len(st.states))
	for name, i in f.stored.states do st.states[i] = strings.clone(name)
	st.changes = make([dynamic]d.Change_Row, len(st.changes))
	for row, i in f.stored.changes {
		st.changes[i] = {
			strings.clone(row.owner),
			strings.clone(row.layer),
			strings.clone(row.kind),
			strings.clone(row.key),
			strings.clone(row.value),
		}
	}
	return {id, f.page, f.position, true, strings.clone(f.name), f.x, f.y, st}
}

tx_commit :: proc() {
	if app.tx_depth == 0 do return
	app.tx_depth -= 1
	if app.tx_depth > 0 do return
	// Edits run with the designs' allocator; the history and app state must not.
	context.allocator = runtime.default_allocator()
	p := app.designs
	changed := make([dynamic]^Design, frame_alloc())
	gone := make([dynamic]i64, frame_alloc())
	files := make(map[i64]bool, allocator = frame_alloc())
	// Frames an edit touched but left as they were (a failed or no-op edit) are no change.
	for k := len(app.tx.before) - 1; k >= 0; k -= 1 {
		s := app.tx.before[k]
		f := find_design(p, s.id)
		switch {
		case f == nil && s.exists:
			append(&gone, s.id)
		case f != nil && (f.edited || !s.exists || f.name != s.name || f.x != s.x || f.y != s.y):
			append(&changed, f)
		case:
			ordered_remove(&app.tx.before, k)
			continue
		}
		files[s.id] = true
	}
	if len(app.tx.before) == 0 {
		change_free(&app.tx)
		return
	}
	db_begin()
	err: string
	{
		context.allocator = design_alloc()
		err = save_designs(p, changed[:], gone[:])
	}
	db_commit()
	if err != "" {
		toast(tprintf("Can't save: %s", err))
		apply_snaps(app.tx.before[:])
		change_free(&app.tx)
		return
	}
	for s in app.tx.before do append(&app.tx.after, snap_of(&app.tx, s.id))
	append(&app.undo, app.tx)
	for &c in app.redo do change_free(&c)
	clear(&app.redo)
	app.tx = {}
	after_change(files)
}

// after_change draws what a saved change touched, and reads the project afresh once edits have
// left much behind in the arena.
after_change :: proc(files: map[i64]bool) {
	for id in files do if find_design(app.designs, id) == nil do r.remove_frames(frame_key(id))
	reload_states()
	if app.designs_arena.total_used > 256 << 20 {
		load_project_designs(app.project.id)
		for f in app.frames do draw_frame(f)
	} else {
		page_frames()
		redraw(files)
	}
	prune_selection()
}

change_free :: proc(c: ^Change) {
	if c.arena != nil {
		virtual.arena_destroy(c.arena)
		free(c.arena, runtime.default_allocator())
	}
	c^ = {}
}

clear_history :: proc() {
	for &c in app.undo do change_free(&c)
	for &c in app.redo do change_free(&c)
	clear(&app.undo)
	clear(&app.redo)
}

// Puts the frames of snaps back as they were.
apply_snaps :: proc(snaps: []Snap) {
	context.allocator = design_alloc()
	p := app.designs
	files := make(map[i64]bool, allocator = frame_alloc())
	db_begin()
	for s in snaps {
		files[s.id] = true
		f := find_design(p, s.id)
		if !s.exists {
			if f != nil do for g, i in p.frames do if g == f do ordered_remove(&p.frames, i)
			delete_frame(s.id)
			continue
		}
		if f == nil {
			f = new(Design)
			append(&p.frames, f)
		}
		f^ = {
			id       = s.id,
			page     = s.page,
			position = s.position,
			name     = strings.clone(s.name),
			x        = s.x,
			y        = s.y,
		}
		f.stored.html, f.stored.next_id = strings.clone(s.stored.html), s.stored.next_id
		for name in s.stored.states do append(&f.stored.states, strings.clone(name))
		for row in s.stored.changes {
			append(
				&f.stored.changes,
				d.Change_Row {
					strings.clone(row.owner),
					strings.clone(row.layer),
					strings.clone(row.kind),
					strings.clone(row.key),
					strings.clone(row.value),
				},
			)
		}
		write_design(f)
	}
	project_touch(app.project.id)
	db_commit()
	after_change(files)
}

reload_states :: proc() {
	virtual.arena_destroy(&app.states_arena)
	_ = virtual.arena_init_growing(&app.states_arena)
	app.states = page_state_names(app.page, virtual.arena_allocator(&app.states_arena))
	gone := make([dynamic]i64, frame_alloc())
	for fid, st in app.shown {
		has := false
		for name in app.states[fid] do has ||= name == st
		if !has do append(&gone, fid)
	}
	for fid in gone do forget_shown(fid)
}

undo :: proc() {
	end_text_edit()
	if len(app.undo) == 0 do return
	c := pop(&app.undo)
	if c.page != app.page do open_page(c.page)
	apply_snaps(c.before[:])
	select_only(..c.sel[:])
	prune_selection()
	append(&app.redo, c)
}

redo :: proc() {
	end_text_edit()
	if len(app.redo) == 0 do return
	c := pop(&app.redo)
	if c.page != app.page do open_page(c.page)
	apply_snaps(c.after[:])
	prune_selection()
	append(&app.undo, c)
}

end_text_edit :: proc() {
	if !r.st.te.active do return
	commit_text_edit()
	r.text_edit_stop()
}

// --- Writes from outside: the CLI, run by an agent, on the same library.

// Draws what the library holds now if another process wrote it, unless an edit is under way.
outside_changes :: proc() -> bool {
	v := db_data_version()
	if app.db_version == 0 do app.db_version = v
	if v == app.db_version || app.bare do return false
	if ui.focus != 0 || r.st.te.active || app.tx_depth > 0 || plat.down || dlg.kind != .None do return false
	app.db_version = v
	switch app.screen {
	case .Dashboard:
		scroll := dash.scroll
		open_dashboard()
		dash.scroll = scroll
	case .Editor:
		reload_page()
	}
	r.st.dirty = true
	return true
}

@(private = "file")
reload_page :: proc() {
	s := db_prepare(
		`SELECT name, (SELECT count(*) FROM pages WHERE id = ? AND project = projects.id) FROM projects WHERE id = ?`,
		app.page,
		app.project.id,
	)
	exists := sqlite3_step(s) == SQLITE_ROW
	name := exists ? col_text(s, 0) : ""
	page_exists := exists && col_int(s, 1) > 0
	sqlite3_finalize(s)
	if !exists {
		delete(name)
		open_dashboard()
		return
	}
	delete(app.project.name)
	app.project.name = name
	if !page_exists {
		open_project(app.project.id)
		return
	}
	for p in app.pages do delete(p.name)
	delete(app.pages)
	app.pages = list_pages(app.project.id)
	clear_scene()
	load_project_designs(app.project.id)
	reload_states()
	for f in app.frames do draw_frame(f)
	// Undo would put back frames as they were before the outside write.
	clear_history()
	prune_selection()
	comments_reload()
}

// Shows frame id alone, filling the window, in state ("" for its default).
open_bare :: proc(id: i64, state: string) -> bool {
	s := db_prepare(`SELECT g.project, f.page FROM frames f JOIN pages g ON g.id = f.page WHERE f.id = ?`, id)
	ok := sqlite3_step(s) == SQLITE_ROW
	project, page := ok ? col_int(s, 0) : 0, ok ? col_int(s, 1) : 0
	sqlite3_finalize(s)
	if !ok do return false
	app.bare = true
	open_project(project, page)
	app.focus = true
	app.comments_open = false
	if state != "" do show_state(id, state)
	i := frame_index(id)
	if i < 0 do return false
	f := app.frames[i]
	// A screenshot is of the frame alone, not of the frames that overlap it on the page.
	for g in app.frames do if g.id != id do r.remove_frames(frame_key(g.id))
	// A frame that fits its content keeps the size it last had (data-width) only unexpanded.
	size, last := d.frame_size(d.expand_state(f.doc, state, &app.designs.lib)), d.frame_size(f.doc)
	w := size.w > 0 ? size.w : last.w > 0 ? last.w : 1440
	h := size.h > 0 ? size.h : last.h > 0 ? last.h : 900
	r.camera_set_view(f.x, f.y, min(f64(plat.w) / w, f64(plat.h) / h))
	clear_selection()
	return true
}
