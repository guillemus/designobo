package designobo

import ar "arena"
import "base:runtime"
import "core:fmt"
import "core:mem/virtual"
import "core:slice"
import "core:strconv"
import "core:strings"
import "db"
import d "design"
import "prof"
import r "render"
import "theme"
import "ui"

Screen :: enum u8 {
	Dashboard,
	Editor,
	Welcome,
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
	projects:        [dynamic]db.Project,
	project:         db.Project,
	project_name:    Swap,
	pages:           [dynamic]db.Page,
	pages_mem:       Swap,
	page:            i64,
	// The open project's designs (or the dashboard covers'), in designs_arena, and the page's
	// frames among them in paint order.
	designs:         ^Designs,
	designs_arena:   virtual.Arena,
	frames:          [dynamic]^Design,
	arrows:          [dynamic]db.Arrow,
	board:           bool,
	selection:       [dynamic]string, // renderer node ids
	selection_mem:   Swap,
	tool:            Tool,
	undo:            [dynamic]Change,
	redo:            [dynamic]Change,
	tx:              Change,
	tx_depth:        int,
	toast:           string,
	toast_mem:       Swap,
	toast_t:         f64,
	cam_saved:       [3]f64,
	fit_pending:     bool,
	outside_at:      f64,
	fit_from:        [3]f64,
	cam_dirty:       f64, // when the camera last moved, 0 when saved
	covers:          bool, // the scene holds the dashboard's cover frames
	focus:           bool, // Focus mode: the canvas without the side panels
	// The page's frames that have states, their names, and the state each frame shows.
	states:          map[i64][dynamic]string,
	states_arena:    virtual.Arena,
	shown:           map[i64]string,
	shown_arena:     virtual.Arena,
	comments:        [dynamic]db.Comment,
	comments_arena:  virtual.Arena,
	comments_open:   bool,
	comments_tab:    int,
	comment_sel:     i64,
	draft:           Draft,
	db_version:      i64,
	outside:         Outside_Diff,
	outside_version: i64,
	views_out:       [dynamic]db.View,
	views_of:        [dynamic]View_Of,
	views_arena:     ^virtual.Arena,
	views_bytes:     int,
	cards_out:       [dynamic]db.Card_Row,
	// Drawing one frame alone for `designobo screenshot`: no chrome, and nothing remembered.
	bare:            bool,
}

app: App

View_Of :: struct {
	key: string,
	uid: u64,
}

// A frame as it was before and after a change, absent when it did not exist: its row and
// stored design, in its change's arena.
Snap :: struct {
	id, page, position: i64,
	rev:                i64,
	exists:             bool,
	name:               string,
	x, y:               f64,
	stored:             d.Stored_Frame,
	kind:               string,
	parent:             i64,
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
	ref, ok := r.node_ref(node)
	if !ok do return 0
	n, _ := strconv.parse_i64(strings.truncate_to_byte(r.frame_id(&r.st.frames[ref.frame]), '-'))
	return n
}

is_root :: proc(node: string) -> bool {
	ref, ok := r.node_ref(node)
	return ok && ref.node == 0
}

frame_index :: proc(id: i64) -> int {
	for f, i in app.frames do if f.id == id do return i
	return -1
}

toast :: proc(s: string) {
	app.toast = swap_clone(&app.toast_mem, s)
	app.toast_t = now()
}

// --- The renderer's scene.

design_alloc :: proc() -> runtime.Allocator {
	return virtual.arena_allocator(&app.designs_arena)
}

// load_project_designs reads the open project's frames afresh, dropping what was read before.
load_project_designs :: proc(project: i64) {
	app.frames = {}
	loader_reset()
	context.allocator = ar.reset(&app.designs_arena)
	app.designs = project != 0 ? load_designs(project) : nil
	cards_load(app.designs)
	page_frames()
}

page_frames :: proc() {
	app.frames = make([dynamic]^Design, design_alloc())
	app.arrows = db.list_arrows(app.page, design_alloc())
	if app.designs == nil do return
	for f in app.designs.frames do if f.page == app.page do append(&app.frames, f)
	slice.sort_by(app.frames[:], proc(a, b: ^Design) -> bool {
		if is_section(a) != is_section(b) do return is_section(a)
		return a.position < b.position || a.position == b.position && a.id < b.id
	})
	plain := make([dynamic]string, frame_alloc())
	for f in app.frames do if !is_design(f) do append(&plain, frame_key(f.id))
	r.set_plain(plain[:])
}

// order_scene paints the renderer's frames in the page's order.
order_scene :: proc() {
	keys := make([dynamic]string, 0, len(app.frames), frame_alloc())
	for f in app.frames do append(&keys, frame_key(f.id))
	r.order_frames(keys[:])
}

// draw_frame draws f on the canvas in the state it shows, its instances expanded. A frame not
// drawn yet, unless detail, starts as a stub sized from its view and is drawn when seen.
draw_frame :: proc(f: ^Design, key := "", ghost := false, detail := false) {
	own := key == ""
	key := own ? frame_key(f.id) : key
	p := app.designs
	state := app.shown[f.id]
	plain := state == "" && !ghost
	root := frame_root(f, key)

	if plain && own && !detail && !app.bare && !drawn_in_full(key) && card_place(p, f, root) do return
	if plain && draw_view(p, f, root) do return

	rec := Deps {
		files = make([dynamic]i64, frame_alloc()),
	}
	p.rec = &rec
	scratch: virtual.Arena
	defer ar.destroy(&scratch)
	src, read := peek_design(p, f, virtual.arena_allocator(&scratch))
	if !read {
		p.rec = nil
		return
	}

	context.allocator = frame_alloc()
	doc := d.expand_state(src, state, &p.lib)
	p.rec = nil
	if state != "" do doc = d.in_state(doc, state)
	if ghost do doc = d.in_state(doc, "morph")

	deps, named := view_deps(p, f, &rec, frame_alloc())
	if plain && !deps_edited(p, deps) do root.version = view_version(deps, fonts.hash, named ? names_hash(p) : 0)
	i := r.put_frame(doc, root)
	frame_drawn(p, f, key, i, deps, named, plain)
}

view_version :: proc(deps: [][2]i64, fonts, names: i64) -> u64 {
	h := u64(14695981039346656037)
	mix :: proc(h: ^u64, v: i64) {
		x := u64(v)
		for _ in 0 ..< 8 {
			h^ = (h^ ~ (x & 0xff)) * 1099511628211
			x >>= 8
		}
	}
	for dep in deps {
		mix(&h, dep[0])
		mix(&h, dep[1])
	}
	mix(&h, fonts)
	mix(&h, names)
	return (h &~ r.VERSION_FRESH) | 1
}

frame_root :: proc(f: ^Design, key: string) -> r.Frame_Root {
	return {id = key, name = f.name, x = f.x, y = f.y}
}

frame_drawn :: proc(p: ^Designs, f: ^Design, key: string, i: int, deps: [][2]i64, named, plain: bool) {
	f.drawn = make([]i64, len(deps), design_alloc())
	for dep, k in deps do f.drawn[k] = dep[0]

	if !plain || app.bare || deps_edited(p, deps) {
		card_forget(f)
		return
	}
	card_drawn(f, deps, fonts.hash, named ? names_hash(p) : 0)
	va := views_mem()
	view := db.View {
		frame   = f.id,
		version = r.VIEW_VERSION,
		fonts   = fonts.hash,
		names   = named ? names_hash(p) : 0,
		deps    = slice.clone(deps, va),
		bytes   = r.frame_encode(i, va),
	}
	append(&app.views_out, view)
	app.views_bytes += len(view.bytes)
	append(&app.views_of, View_Of{strings.clone(key, va), r.st.frames[i].uid})
}

draw_view :: proc(p: ^Designs, f: ^Design, root: r.Frame_Root) -> bool {
	v, ok := db.get_view(f.id, frame_alloc())
	defer db.view_done()
	if !ok || v.version != r.VIEW_VERSION || v.fonts != fonts.hash do return false
	if v.names != 0 && v.names != names_hash(p) do return false
	if !r.view_has_root(v.bytes) || !deps_current(p, v.deps) do return false
	root := root
	root.version = view_version(v.deps, v.fonts, v.names)
	if !r.frame_decode(v.bytes, root) do return false

	f.drawn = make([]i64, len(v.deps), design_alloc())
	for dep, k in v.deps do f.drawn[k] = dep[0]
	if !deps_edited(p, v.deps) do card_drawn(f, v.deps, v.fonts, v.names)
	return true
}

drawn_in_full :: proc(key: string) -> bool {
	i := r.frame_slot(key)
	return i >= 0 && !r.frame_is_stub(i)
}

deps_edited :: proc(p: ^Designs, deps: [][2]i64) -> bool {
	for dep in deps {
		if g := find_design(p, dep[0]); g != nil && g.edited do return true
	}
	return false
}

place_frame :: proc(f: ^Design) {
	if !app.bare && app.shown[f.id] == "" {
		if card_place(app.designs, f, frame_root(f, frame_key(f.id))) do return
		if loader_can_parse(f) do return
	}
	draw_frame(f)
}

SELECTED_FULL_PX :: 160

// load_frames fills in the stubs the renderer showed and wants, nearest the middle of the screen
// first: the parse threads read kept views or parse frames, and finished ones are put in while the
// frame has room. Frames the threads can't read are drawn here. Selected ones in view and big
// enough to work in load first and stay in full.
load_frames :: proc() {
	if app.designs == nil do return

	hold_names(app.designs, true)
	defer hold_names(app.designs, false)
	p := app.designs

	parse := make([dynamic]i64, frame_alloc())
	fresh: bool
	for id in app.selection {
		ref, ok := r.node_ref(id)
		if !ok do continue
		i := int(ref.frame)
		if !r.frame_is_stub(i) {
			r.frame_set_lazy(i, false)
			continue
		}
		if !frame_in_reach(i) do continue
		f := find_design(p, key_frame(r.frame_id(&r.st.frames[i])))
		if f == nil || f.page != app.page do continue
		if loader_can_parse(f) {
			append(&parse, f.id)
			fresh = true
		} else if r.sched_room(.Full, 64) {
			r.sched_unit_begin(.Full)
			draw_in_full(strings.clone(r.frame_id(&r.st.frames[i]), frame_alloc()), false)
			r.sched_unit_end(64)
		}
	}
	{
		prof.zone("wanted")
		wanted, built := r.take_wanted(frame_alloc())
		fresh ||= built
		for key in wanted {
			if len(parse) >= LOAD_REQUEST_MAX do break
			i := r.frame_slot(key)
			if !r.frame_is_stub(i) do continue
			f := find_design(p, key_frame(key))
			if f == nil || f.page != app.page do continue

			if loader_can_parse(f) {
				append(&parse, f.id)
			} else if r.sched_room(.Full, 64) {
				r.sched_unit_begin(.Full)
				draw_in_full(key, true)
				r.sched_unit_end(64)
			}
		}
	}
	if fresh {
		prof.zone("loader request")
		loader_request(p, parse[:])
	}
	{
		prof.zone("cards install")
		cards_install(p)
	}
	fit_settle()
	{
		prof.zone("loader install")
		loader_install(p)
	}
}

frame_in_reach :: proc(i: int) -> bool {
	fr := &r.st.frames[i]
	b := fr.nodes[0].bounds
	z := r.st.cam.zoom
	w, h := f64(b.w) * z, f64(b.h) * z
	if max(w, h) < SELECTED_FULL_PX do return false
	x, y := (fr.x + f64(b.x) - r.st.cam.x) * z, (fr.y + f64(b.y) - r.st.cam.y) * z
	c := canvas_rect()
	return x < f64(c.x + c.w) && y < f64(c.y + c.h) && x + w > f64(c.x) && y + h > f64(c.y)
}

// draw_in_full replaces the stub key with its frame drawn in full; lazy ones go back to a stub
// once the renderer has their picture.
draw_in_full :: proc(key: string, lazy: bool) {
	f := find_design(app.designs, key_frame(key))
	if f == nil || f.page != app.page do return

	draw_frame(f, detail = true)
	i := r.frame_slot(key)
	if r.frame_is_stub(i) {
		r.remove_frames(key)
		return
	}
	r.frame_set_lazy(i, lazy)
}

key_frame :: proc(key: string) -> i64 {
	n, _ := strconv.parse_i64(strings.truncate_to_byte(key, '-'))
	return n
}

// views_flush writes the views drawn since the last flush, with the box each root was laid out at.
views_flush :: proc() {
	if len(app.views_out) == 0 && len(app.cards_out) == 0 || app.tx_depth > 0 do return
	if len(app.views_out) > 0 do r.layout_dirty_frames()
	va := virtual.arena_allocator(app.views_arena)
	for &v, k in app.views_out {
		of := app.views_of[k]
		i := r.frame_slot(of.key)
		if i < 0 || r.st.frames[i].uid != of.uid || r.st.frames[i].dirty do continue
		r.view_set_root(v.bytes, i)
		geo, version, ok := r.card_of_frame(i)
		if !ok || version != view_version(v.deps, v.fonts, v.names) do continue
		v.card = r.card_bytes(geo, va)
		if f := find_design(app.designs, v.frame); f != nil && f.card_src.ok {
			f.card = {
				geo   = geo,
				view  = true,
				fonts = v.fonts,
				names = v.names,
				deps  = f.card_src.deps,
				ok    = true,
			}
		}
	}

	batch := View_Batch{app.views_arena, app.views_out[:], app.cards_out[:], app.views_bytes}
	app.views_out = nil
	app.views_of = nil
	app.cards_out = nil
	app.views_arena = nil
	app.views_bytes = 0

	if loader_ready() {
		views_send(batch)
	} else {
		db.put_views(batch.views, batch.cards)
		batch_free(batch)
	}
}

// redraw draws again the page's frames of files and those placing them, however deep.
redraw :: proc(files: map[i64]bool) {
	context.allocator = frame_alloc()
	for f in app.frames {
		uses := files[f.id]
		for id in f.drawn do uses ||= files[id]
		if uses do draw_frame(f)
	}
}

clear_scene :: proc() {
	r.text_edit_stop()
	r.clear_frames()
	clear(&morph_ghosts)
}

// --- Screens.

// What the app remembers between runs besides the open project.
prefs_load :: proc() {
	dash.sort = db.pref_get("sort", frame_alloc()) == "name" ? .Name : .Edited
	if v, ok := strconv.parse_f64(db.pref_get("sidebar_w", frame_alloc())); ok do panels.sidebar_w = f32(v)
	if v, ok := strconv.parse_f64(db.pref_get("pages_h", frame_alloc())); ok do panels.pages_h = f32(v)
	panels.controls_hidden = db.pref_get("controls_hidden", frame_alloc()) != ""
	perf_load()

	r.st.background = theme.SURFACE
	if v, ok := strconv.parse_u64(db.pref_get("canvas_color", frame_alloc()), 16); ok do r.st.background = ui.rgb(u32(v))
}

pref_set :: proc(key, value: string) {
	if !app.bare do db.pref_set(key, value)
}

open_dashboard :: proc() {
	nav_leave()
	save_camera_now()
	end_text_edit()
	comment_cancel()
	app.screen = .Dashboard
	clear_selection()
	clear_shown()

	app.projects = db.list_projects(sort = dash.sort, allocator = swap(&dash.projects_mem))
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
			app.project = p
			app.project.name = swap_clone(&app.project_name, p.name)
		}
	}

	if app.project.id != id {
		if p, ok := db.get_project(id, swap(&app.project_name)); ok do app.project = p
	}

	reload_pages(id)
	if len(app.pages) == 0 {
		db.create_page(id, "Page 1")
		reload_pages(id)
	}

	want := page != 0 ? page : app.project.page
	target := app.pages[0].id
	for p in app.pages do if p.id == want do target = p.id

	app.screen = .Editor
	app.covers = false
	ui.focus = 0
	app.focus = db.pref_get("focus", frame_alloc()) != ""
	app.comment_sel = 0

	clear_history()
	load_project_designs(id)
	pref_set("project", tprintf("%d", id))
	comments_reload()
	open_page(target)
}

open_page :: proc(page: i64) {
	prof.zone("open page")
	nav_leave()
	save_camera_now()
	end_text_edit()
	comment_cancel()
	clear_selection()

	{
		prof.zone("cards snapshot")
		cards_snapshot()
	}
	app.page = page
	if !app.bare do db.set_project_page(app.project.id, page)
	{
		prof.zone("clear scene")
		clear_scene()
		clear_shown()
	}
	{
		prof.zone("page frames")
		reload_states()
		page_frames()
	}

	seen := false
	for p in app.pages do if p.id == page do seen = p.cam.z > 0
	hold_names(app.designs, true)
	ready: bool
	{
		prof.zone("cards wait")
		ready = cards_wait(app.designs, seen ? CARDS_REVISIT_MS : CARDS_WAIT_MS)
	}
	{
		prof.zone("place frames")
		for f in app.frames do place_frame(f)
	}
	hold_names(app.designs, false)

	cam: [3]f64
	for p in app.pages do if p.id == page do cam = p.cam

	if cam.z > 0 {
		r.camera_set_view(cam.x, cam.y, cam.z)
	} else if len(app.frames) == 0 {
		c := canvas_rect()
		r.camera_set_view(-f64(c.x + c.w / 2), -f64(c.y + c.h / 2), 1)
	} else if ready {
		fit_view(glide = false)
	} else {
		fit_guess()
	}

	cam_glide.on = false
	cam_smooth = {}
	app.cam_saved = {r.st.cam.x, r.st.cam.y, r.st.cam.zoom}
	app.fit_pending = !ready && cam.z <= 0 && len(app.frames) > 0
	app.fit_from = cam_now()
	nav.ready = true
	if app.designs != nil && !app.designs.far_done {
		prof.zone("cards request")
		cards_request(app.designs)
	}
	trace_visit(page)
}

FIT_GUESS_W :: 1440
FIT_GUESS_H :: 1024

fit_guess :: proc() {
	size := [2]f64{FIT_GUESS_W, FIT_GUESS_H}
	for f in app.frames {
		if !f.card.ok do continue
		size = {f64(f.card.geo.box.w), f64(f.card.geo.box.h)}
		break
	}
	x0, y0 := max(f64), max(f64)
	x1, y1 := -max(f64), -max(f64)
	for f in app.frames {
		w, h := size.x, size.y
		if f.card.ok do w, h = f64(f.card.geo.box.w), f64(f.card.geo.box.h)
		x0, y0 = min(x0, f.x), min(y0, f.y - 24)
		x1, y1 = max(x1, f.x + w), max(y1, f.y + h)
	}
	r.st.css_w, r.st.css_h = canvas_size()
	r.camera_fit_box(x0, y0, x1, y1, 64)
	c := canvas_rect()
	r.st.cam.x -= f64(c.x) / r.st.cam.zoom
	r.st.cam.y -= f64(c.y) / r.st.cam.zoom
	r.st.css_w, r.st.css_h = plat.w, plat.h
	r.st.dirty = true
}

fit_settle :: proc() {
	if !app.fit_pending do return
	for f in app.frames do if f.card_wait do return
	app.fit_pending = false
	if cam_now() == app.fit_from do fit_view()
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

	if glide && !app.bare do glide_from(before, FIT_GLIDE_S)
}

canvas_size :: proc() -> (f32, f32) {
	c := canvas_rect()
	return c.w, c.h
}

save_camera_now :: proc() {
	if app.screen != .Editor || app.page == 0 || app.bare do return
	cam := [3]f64{r.st.cam.x, r.st.cam.y, r.st.cam.zoom}
	if cam == app.cam_saved do return
	db.save_camera(app.page, cam)
	for &p in app.pages do if p.id == app.page do p.cam = cam
	app.cam_saved = cam
}

reload_pages :: proc(project: i64) {
	app.pages = db.list_pages(project, swap(&app.pages_mem))
}

// --- Selection.

clear_selection :: proc() {
	select_only()
}

// ids may be the selected ones themselves.
select_only :: proc(ids: ..string) {
	a := swap(&app.selection_mem)
	clear(&app.selection)
	for id in ids do append(&app.selection, strings.clone(id, a))
	sync_selection()
}

toggle_selected :: proc(id: string) {
	for s, i in app.selection {
		if s == id {
			ordered_remove(&app.selection, i)
			sync_selection()
			return
		}
	}

	append(&app.selection, strings.clone(id, swap_alloc(&app.selection_mem)))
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
		if _, ok := r.node_ref(app.selection[i]); !ok do ordered_remove(&app.selection, i)
	}

	sync_selection()
}

// --- Changes: every edit snapshots the frames it touches, saves them and can be undone.

// Changes nest: the outermost commit saves them all as one undo step.
tx_begin :: proc() {
	app.tx_depth += 1
	if app.tx_depth > 1 do return

	outside_refresh()

	arena, _ := virtual.arena_growing_bootstrap_new_by_offset(virtual.Arena, 0, 64 << 10)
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
	load_stored(f)
	return {
		id,
		f.page,
		f.position,
		f.rev,
		true,
		strings.clone(f.name),
		f.x,
		f.y,
		clone_stored(f.stored),
		strings.clone(f.kind),
		f.parent,
	}
}

clone_stored :: proc(src: d.Stored_Frame, allocator := context.allocator) -> d.Stored_Frame {
	st := src
	st.html = strings.clone(src.html, allocator)
	st.states = make([dynamic]string, len(src.states), allocator)
	for name, i in src.states do st.states[i] = strings.clone(name, allocator)
	st.changes = make([dynamic]d.Change_Row, len(src.changes), allocator)

	for row, i in src.changes {
		st.changes[i] = {
			strings.clone(row.owner, allocator),
			strings.clone(row.layer, allocator),
			strings.clone(row.kind, allocator),
			strings.clone(row.key, allocator),
			strings.clone(row.value, allocator),
		}
	}

	return st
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

		case f != nil &&
		     (f.edited ||
				     !s.exists ||
				     f.name != s.name ||
				     f.x != s.x ||
				     f.y != s.y ||
				     f.position != s.position ||
				     f.parent != s.parent):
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

	db.begin()

	for s in app.tx.before {
		if !s.exists do continue
		rev, ok := db.frame_rev(s.id)
		if ok && rev == s.rev do continue

		db.rollback()
		toast(tprintf("%s changed meanwhile, so your edit was undone", s.name))
		for b in app.tx.before do outside_note(b.id, true)
		change_free(&app.tx)
		app.db_version = -1
		return
	}

	err: string
	{
		context.allocator = design_alloc()
		err = save_designs(p, changed[:], gone[:])
	}
	db.commit()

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
	order_scene()

	prune_selection()
}

change_free :: proc(c: ^Change) {
	if c.arena != nil do ar.destroy(c.arena)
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

	db.begin()

	for s in snaps {
		files[s.id] = true
		f := find_design(p, s.id)

		if !s.exists {
			if f != nil do drop_design(p, s.id)

			db.delete_frame(s.id)
			continue
		}

		fresh := f == nil
		if fresh do f = new(Design)

		f^ = {
			id       = s.id,
			page     = s.page,
			position = s.position,
			name     = strings.clone(s.name),
			x        = s.x,
			y        = s.y,
			kind     = strings.clone(s.kind),
			parent   = s.parent,
		}
		if fresh do add_design(p, f)

		f.loaded = true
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

		write_design(f, true)
	}

	db.project_touch(app.project.id)
	db.commit()
	after_change(files)
}

reload_states :: proc() {
	app.states = db.page_state_names(app.page, ar.reset(&app.states_arena))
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

// --- Writes from outside: the CLI, run by an agent, on the same database.

// Draws what the database holds now if another process wrote it, unless an edit is under way.
OUTSIDE_POLL_MS :: 50

outside_changes :: proc() -> bool {
	now := r.real_ms()
	if !plat.notified && now - app.outside_at < OUTSIDE_POLL_MS && now >= app.outside_at do return false
	app.outside_at, plat.notified = now, false
	v := db.data_version()
	if app.db_version == 0 do app.db_version = v
	if v == app.db_version || app.bare do return false
	if ui.focus != 0 || r.st.te.active || app.tx_depth > 0 || plat.down || dlg.kind != .None do return false

	app.db_version = v
	defer outside_clear()

	switch app.screen {
	case .Dashboard:
		open_dashboard()
	case .Editor:
		reload_page()
	case .Welcome:
	}

	r.scene_changed()
	return true
}

reload_page :: proc() {
	p, exists := db.get_project(app.project.id, swap(&app.project_name))
	if exists do app.project.name = p.name
	in_project, _ := db.page_project(app.page)
	page_exists := exists && in_project == app.project.id

	if !exists {
		open_dashboard()
		return
	}

	if !page_exists {
		open_project(app.project.id)
		return
	}

	reload_pages(app.project.id)
	rows := db.project_frames(app.project.id, frame_alloc())
	diff := outside_diff(rows[:])

	for id in app.outside.files do diff.files[id] = true
	for id in app.outside.content do diff.content[id] = true
	diff.names ||= app.outside.names
	diff.order ||= app.outside.order

	drawn := make(map[i64][]i64, allocator = frame_alloc())
	for f in app.frames do drawn[f.id] = slice.clone(f.drawn, frame_alloc())
	was_empty := len(app.frames) == 0

	load_project_designs(app.project.id)
	reload_states()

	keep := make(map[i64]bool, allocator = frame_alloc())
	for f in app.frames do keep[f.id] = true
	for id in diff.files do if !keep[id] do r.remove_frames(frame_key(id))

	if diff.order {
		clear_scene()
		hold_names(app.designs, true)
		for f in app.frames do place_frame(f)
		hold_names(app.designs, false)
	} else if diff.names {
		hold_names(app.designs, true)
		for f in app.frames {
			_, had := drawn[f.id]
			r.flash_armed = had && (diff.files[f.id] || content_of(diff, drawn[f.id]))
			draw_frame(f)
		}
		hold_names(app.designs, false)
		r.flash_armed = false
	} else {
		for f in app.frames {
			old, had := drawn[f.id]
			if had && !diff.files[f.id] && !content_of(diff, old) {
				f.drawn = slice.clone(old, design_alloc())
				continue
			}

			r.flash_armed = had
			draw_frame(f)
			r.flash_armed = false
		}
	}

	prune_history(diff.files)
	prune_selection()
	comments_reload()
	if was_empty && len(app.frames) > 0 do fit_view()
}

Outside_Diff :: struct {
	files:   map[i64]bool,
	content: map[i64]bool,
	names:   bool,
	order:   bool,
}

content_of :: proc(diff: Outside_Diff, ids: []i64) -> bool {
	for id in ids do if diff.content[id] do return true
	return false
}

outside_diff :: proc(rows: []db.Frame) -> (diff: Outside_Diff) {
	diff.files = make(map[i64]bool, allocator = frame_alloc())
	diff.content = make(map[i64]bool, allocator = frame_alloc())
	seen := make(map[i64]bool, allocator = frame_alloc())

	for row in rows {
		seen[row.id] = true
		f := find_design(app.designs, row.id)

		if f == nil {
			diff.files[row.id], diff.content[row.id], diff.names = true, true, true
			continue
		}

		if f.rev != row.rev {
			diff.files[row.id], diff.content[row.id] = true, true
			if f.name != row.name do diff.names = true
		}

		if f.page != row.page || f.x != row.x || f.y != row.y do diff.files[row.id] = true
		if f.position != row.position || f.page != row.page do diff.order = true
	}

	if app.designs != nil {
		for f in app.designs.frames {
			if seen[f.id] do continue
			diff.files[f.id], diff.content[f.id], diff.names = true, true, true
		}
	}

	return
}

outside_note :: proc(id: i64, content: bool) {
	context.allocator = runtime.default_allocator()
	app.outside.files[id] = true
	if content do app.outside.content[id] = true
}

outside_clear :: proc() {
	clear(&app.outside.files)
	clear(&app.outside.content)
	app.outside.names, app.outside.order = false, false
}

outside_refresh :: proc() {
	if app.bare || app.screen != .Editor || app.designs == nil do return
	v := db.data_version()
	if v == app.db_version || v == app.outside_version do return
	app.outside_version = v

	rows := db.project_frames(app.project.id, frame_alloc())
	diff := outside_diff(rows[:])
	if len(diff.files) == 0 do return

	p := app.designs
	context.allocator = design_alloc()
	app.outside.names ||= diff.names
	app.outside.order ||= diff.order

	for row in rows {
		if !diff.files[row.id] do continue
		content := diff.content[row.id]
		outside_note(row.id, content)

		f := find_design(p, row.id)
		if f == nil {
			f = new(Design)
			f.id = row.id
			add_design(p, f)
		}

		f.page, f.x, f.y, f.position = row.page, row.x, row.y, row.position
		f.kind, f.parent = strings.clone(row.kind), row.parent
		if !content do continue

		f.name, f.rev = strings.clone(row.name), row.rev
		f.stored = {
			next_id = row.next_id,
		}
		f.loaded, f.read, f.doc, f.err, f.edited = false, .Unread, {}, "", false
	}

	seen := make(map[i64]bool, allocator = frame_alloc())
	for row in rows do seen[row.id] = true
	for i := len(p.frames) - 1; i >= 0; i -= 1 {
		id := p.frames[i].id
		if seen[id] do continue
		outside_note(id, true)
		drop_design(p, id)
	}

	stale := make(map[i64]bool, allocator = frame_alloc())
	for id in diff.content do stale[id] = true
	for more := true; more; {
		more = false
		for f in p.frames {
			if stale[f.id] do continue
			for id in f.uses do if stale[id] {
				stale[f.id], more = true, true
				if f.read == .Read do f.read, f.doc = .Unread, {}
				break
			}
		}
	}

	page_frames()
	prune_history(diff.files)
}

prune_history :: proc(files: map[i64]bool) {
	touches :: proc(c: Change, files: map[i64]bool) -> bool {
		for s in c.before do if files[s.id] do return true
		for s in c.after do if files[s.id] do return true
		return false
	}

	for list in ([]^[dynamic]Change{&app.undo, &app.redo}) {
		for i := len(list) - 1; i >= 0; i -= 1 {
			if !touches(list[i], files) do continue
			change_free(&list[i])
			ordered_remove(list, i)
		}
	}
}

open_link :: proc(url: string) {
	rest := strings.trim_prefix(url, "designobo://")
	path, _, query := strings.partition(rest, "?")
	project, ok := strconv.parse_i64(strings.trim_prefix(strings.trim_suffix(path, "/"), "projects/"))
	if !ok || !strings.has_prefix(path, "projects/") {
		toast("Can't open that link")
		return
	}
	if _, found := db.get_project(project, frame_alloc()); !found {
		toast("That project isn't here")
		return
	}

	page: i64
	keys := make([dynamic]string, frame_alloc())
	for param in strings.split(query, "&", frame_alloc()) {
		key, _, value := strings.partition(param, "=")
		if key != "frames" do continue
		for s in strings.split(value, ",", frame_alloc()) {
			id := strconv.parse_i64(s) or_continue
			p, g := db.frame_place(id) or_continue
			if p != project || (page != 0 && g != page) do continue
			page = g
			append(&keys, strings.clone(frame_key(id), frame_alloc()))
		}
	}

	if !(app.screen == .Editor && app.project.id == project) {
		open_project(project, page)
	} else if page != 0 && app.page != page {
		open_page(page)
	}
	if len(keys) == 0 do return
	nav_leave()
	select_only(..keys[:])
	zoom_to_selection(max_zoom = 2)
}

// Shows frame id alone, filling the window, in state ("" for its default).
open_bare :: proc(id: i64, state: string) -> bool {
	project, page, ok := db.frame_place(id)
	if !ok do return false

	app.bare = true
	open_project(project, page)
	app.focus = true
	app.comments_open = false
	if state != "" do show_state(id, state)

	i := frame_index(id)
	if i < 0 do return false
	f := app.frames[i]
	if !read_design(app.designs, f) do return false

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
