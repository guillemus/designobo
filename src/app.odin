package designobo

import "core:fmt"
import "core:mem/virtual"
import "core:strconv"
import "core:strings"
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
	screen:     Screen,
	projects:   [dynamic]Project,
	project:    Project,
	pages:      [dynamic]Page,
	page:       i64,
	frames:     [dynamic]Frame_Row, // the page's, in paint order
	selection:  [dynamic]string, // renderer node ids, owned
	tool:       Tool,
	undo:       [dynamic]Change,
	redo:       [dynamic]Change,
	tx:         Change,
	tx_depth:   int,
	toast:      string,
	toast_t:    f64,
	cam_saved:  [3]f64,
	cam_dirty:  f64, // when the camera last moved, 0 when saved
	covers:     bool, // the scene holds the dashboard's cover frames
	edit_arena: virtual.Arena,
	clipboard:  [dynamic]Frame_Row, // copied frames or layers (as frames' docs)
	focus:      bool, // Focus mode: the canvas without the side panels
	// The page's frames that have states, their names, and the state each frame shows (owned).
	states:         map[i64][dynamic]string,
	states_arena:   virtual.Arena,
	shown:          map[i64]string,
	comments:       [dynamic]Comment,
	comments_arena: virtual.Arena,
	comments_open:  bool,
	comments_tab:   int,
	comments_scroll: Scroll,
	comment_sel:    i64,
	draft:          Draft,
	db_version:     i64,
	// Drawing one frame alone for `designobo screenshot`: no chrome, and nothing remembered.
	bare:           bool,
}

app: App

// A frame as it was before and after a change; absent when it did not exist.
Snap :: struct {
	id:     i64,
	exists: bool,
	row:    Frame_Row,
}

Change :: struct {
	page:   i64,
	before: [dynamic]Snap,
	after:  [dynamic]Snap,
	sel:    [dynamic]string,
}

tprintf :: proc(format: string, args: ..any) -> string {
	return fmt.aprintf(format, ..args, allocator = frame_alloc())
}

frame_key :: proc(id: i64) -> string {
	return tprintf("f%d", id)
}

// The frame id a renderer node id belongs to, 0 if none.
frame_of_node :: proc(node: string) -> i64 {
	ref, ok := r.st.node_ids[node]
	if !ok do return 0
	fid := r.frame_id(&r.st.frames[ref.frame])
	if len(fid) < 2 || fid[0] != 'f' do return 0
	n, _ := strconv.parse_i64(fid[1:])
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

toast :: proc(s: string) {
	delete(app.toast)
	app.toast = strings.clone(s)
	app.toast_t = now()
}

// --- The renderer's scene.

put_row :: proc(f: Frame_Row) {
	forget_shown(f.id)
	if err := r.put_frame(f.doc, r.Frame_Root{id = frame_key(f.id), name = f.name, x = f.x, y = f.y}); err != "" {
		fmt.eprintfln("designobo: frame %d: %s", f.id, err)
	}
}

clear_scene :: proc() {
	r.text_edit_stop()
	_ = r.load_scene(`{"frames":[]}`)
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
	clear_frames()
	clear_scene()
	// Each project's card draws its first frame, live.
	for p in app.projects {
		if p.cover == 0 do continue
		f, ok := get_frame(p.cover, frame_alloc())
		if !ok do continue
		_ = r.put_frame(f.doc, r.Frame_Root{id = tprintf("cover%d", p.id), name = f.name})
	}
	app.covers = true
	pref_set("project", "")
	nav.ready = true
}

clear_frames :: proc() {
	for f in app.frames {
		delete(f.name)
		delete(f.doc)
	}
	clear(&app.frames)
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
			app.project = Project{id = id, name = col_text(s, 0), page = col_int(s, 1)}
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
	clear_frames()
	clear_scene()
	clear_shown()
	virtual.arena_destroy(&app.states_arena)
	_ = virtual.arena_init_growing(&app.states_arena)
	app.states = page_state_names(page, virtual.arena_allocator(&app.states_arena))
	app.frames = list_frames(page)
	for f in app.frames do put_row(f)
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
	for s in app.selection do delete(s)
	clear(&app.selection)
	sync_selection()
}

select_only :: proc(ids: ..string) {
	for s in app.selection do delete(s)
	clear(&app.selection)
	for id in ids do append(&app.selection, strings.clone(id))
	sync_selection()
}

toggle_selected :: proc(id: string) {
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
	app.tx = Change {
		page = app.page,
	}
	for s in app.selection do append(&app.tx.sel, strings.clone(s))
}

// Remembers frame id as it is before the change touches it.
tx_touch :: proc(id: i64) {
	for s in app.tx.before do if s.id == id do return
	i := frame_index(id)
	snap := Snap {
		id = id,
	}
	if i >= 0 {
		f := app.frames[i]
		snap.exists = true
		snap.row = {f.id, strings.clone(f.name), f.x, f.y, strings.clone(f.doc)}
	}
	append(&app.tx.before, snap)
}

tx_commit :: proc() {
	if app.tx_depth == 0 do return
	app.tx_depth -= 1
	if app.tx_depth > 0 do return
	// Frames an edit touched but left as they were (a failed or no-op edit) are no change.
	for k := len(app.tx.before) - 1; k >= 0; k -= 1 {
		s := app.tx.before[k]
		i := frame_index(s.id)
		if i < 0 || !s.exists do continue
		f := app.frames[i]
		if f.doc == s.row.doc && f.name == s.row.name && f.x == s.row.x && f.y == s.row.y {
			snap_free(s)
			ordered_remove(&app.tx.before, k)
		}
	}
	if len(app.tx.before) == 0 {
		change_free(&app.tx)
		return
	}
	db_begin()
	for s in app.tx.before {
		i := frame_index(s.id)
		snap := Snap {
			id = s.id,
		}
		if i >= 0 {
			f := app.frames[i]
			snap.exists = true
			snap.row = {f.id, strings.clone(f.name), f.x, f.y, strings.clone(f.doc)}
			if s.exists do save_frame(f)
			else do restore_frame(app.page, f)
			put_row(f)
		} else {
			delete_frame(s.id)
			r.remove_frames(frame_key(s.id))
		}
		append(&app.tx.after, snap)
	}
	project_touch(app.project.id)
	db_commit()
	append(&app.undo, app.tx)
	for &c in app.redo do change_free(&c)
	clear(&app.redo)
	app.tx = {}
	prune_selection()
}

change_free :: proc(c: ^Change) {
	for s in c.before do snap_free(s)
	for s in c.after do snap_free(s)
	for s in c.sel do delete(s)
	delete(c.before)
	delete(c.after)
	delete(c.sel)
}

snap_free :: proc(s: Snap) {
	delete(s.row.name)
	delete(s.row.doc)
}

clear_history :: proc() {
	for &c in app.undo do change_free(&c)
	for &c in app.redo do change_free(&c)
	clear(&app.undo)
	clear(&app.redo)
}

// Puts the frames of snaps back as they were.
apply_snaps :: proc(snaps: []Snap) {
	db_begin()
	for s in snaps {
		i := frame_index(s.id)
		if s.exists {
			row := Frame_Row{s.id, strings.clone(s.row.name), s.row.x, s.row.y, strings.clone(s.row.doc)}
			if i >= 0 {
				delete(app.frames[i].name)
				delete(app.frames[i].doc)
				app.frames[i] = row
				save_frame(row)
			} else {
				append(&app.frames, row)
				restore_frame(app.page, row)
			}
			put_row(row)
		} else if i >= 0 {
			delete(app.frames[i].name)
			delete(app.frames[i].doc)
			ordered_remove(&app.frames, i)
			delete_frame(s.id)
			r.remove_frames(frame_key(s.id))
		}
	}
	project_touch(app.project.id)
	db_commit()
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

// --- Editing a frame's document.

edit_alloc :: proc() -> virtual.Arena {
	a: virtual.Arena
	_ = virtual.arena_init_growing(&a)
	return a
}

// Parses frame id's document, runs fn on it and stores what it left, inside the open change.
// fn returns false to leave the frame as it was.
edit_doc :: proc(id: i64, fn: proc(root: ^Json_Object, data: rawptr) -> bool, data: rawptr = nil) -> bool {
	i := frame_index(id)
	if i < 0 do return false
	tx_touch(id)
	arena := edit_alloc()
	defer virtual.arena_destroy(&arena)
	context.allocator = virtual.arena_allocator(&arena)
	v, ok := json_parse(app.frames[i].doc)
	root, _ := v.(^Json_Object)
	if !ok || root == nil do return false
	if !fn(root, data) do return false
	out := json_string_of(root)
	context.allocator = r.st.alloc
	delete(app.frames[i].doc)
	app.frames[i].doc = strings.clone(out)
	return true
}

// The JSON node a renderer id names: the root for the frame's key.
doc_node :: proc(root: ^Json_Object, node: string) -> (n, parent: ^Json_Object, index: int) {
	if is_root(node) do return root, nil, -1
	return json_find(root, node)
}

// A fresh layer id in the frame: the root's nextId, as the server numbers them.
next_node_id :: proc(root: ^Json_Object, fid: i64) -> string {
	n, ok := json_num(root, "nextId")
	if !ok {
		n = 1
		count_ids(root, &n)
	}
	json_set(root, "nextId", json_number(n + 1))
	return fmt.aprintf("%d-%d", fid, i64(n))
}

@(private = "file")
count_ids :: proc(o: ^Json_Object, n: ^f64) {
	n^ += 1
	if kids := json_children(o); kids != nil {
		for k in kids.items do if c, ok := k.(^Json_Object); ok do count_ids(c, n)
	}
}

// Gives every layer of a copied subtree a new id.
renumber :: proc(o: ^Json_Object, root: ^Json_Object, fid: i64) {
	json_set(o, "id", next_node_id(root, fid))
	if kids := json_children(o); kids != nil {
		for k in kids.items do if c, ok := k.(^Json_Object); ok do renumber(c, root, fid)
	}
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
	s := db_prepare(`SELECT name, (SELECT count(*) FROM pages WHERE id = ? AND project = projects.id) FROM projects WHERE id = ?`, app.page, app.project.id)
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
	shown := make(map[i64]string, allocator = frame_alloc())
	for fid, st in app.shown do shown[fid] = strings.clone(st, frame_alloc())
	clear_shown()
	clear_frames()
	clear_scene()
	virtual.arena_destroy(&app.states_arena)
	_ = virtual.arena_init_growing(&app.states_arena)
	app.states = page_state_names(app.page, virtual.arena_allocator(&app.states_arena))
	app.frames = list_frames(app.page)
	for f in app.frames do put_row(f)
	for fid, st in shown do show_state(fid, st)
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
	doc := f.doc
	if state != "" do for st in list_states(id, frame_alloc()) do if st.name == state do doc = st.doc
	w, h: f64 = 1440, 900
	if v, ok := json_parse(doc, frame_alloc()); ok {
		if o, is := v.(^Json_Object); is {
			if n, ok := json_num(o, "w"); ok do w = n
			if n, ok := json_num(o, "h"); ok do h = n
		}
	}
	r.camera_set_view(f.x, f.y, min(f64(plat.w) / w, f64(plat.h) / h))
	clear_selection()
	return true
}
