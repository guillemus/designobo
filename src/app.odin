package designobo

import "app:arena"
import "app:db"
import "app:design"
import "app:look"
import "app:platform"
import "app:prof"
import "app:render"
import "base:runtime"
import "core:fmt"
import "core:log"
import "core:mem/virtual"
import "core:net"
import "core:slice"
import "core:strconv"
import "core:strings"
import "libs:dui"

Screen :: enum u8 {
	Dashboard,
	Editor,
	Welcome,
}

Tool :: enum u8 {
	Move,
	Hand,
}

App :: struct {
	screen:              Screen,
	projects:            [dynamic]db.Project,
	project:             db.Project,
	project_name:        Swap,
	pages:               [dynamic]db.Page,
	pages_mem:           Swap,
	page:                i64,
	// The open project's designs (or the dashboard covers'), in designs_arena, and the page's
	// frames among them in paint order.
	designs:             ^Designs,
	designs_arena:       virtual.Arena,
	frames:              [dynamic]^Design,
	page_designs:        int, // how many of frames are designs
	arrows:              [dynamic]db.Arrow,
	selection:           [dynamic]string, // renderer node ids
	selection_mem:       Swap,
	tool:                Tool,
	undo:                [dynamic]Change,
	redo:                [dynamic]Change,
	open_change:         Change,
	change_depth:        int,
	toast:               string,
	toast_mem:           Swap,
	toast_shown_at:      f64,
	saved_camera:        [3]f64,
	fit_pending:         bool,
	outside_checked_at:  f64,
	camera_before_fit:   [3]f64,
	jump_frames:         [dynamic]i64, // frames to zoom to once they have loaded
	camera_before_jump:  [3]f64,
	camera_moved_at:     f64, // when the camera last moved, 0 when saved
	focus:               bool, // Focus mode: the canvas without the side panels
	sidebar_hidden:      bool,
	db_version:          i64,
	outside:             Outside_Diff,
	outside_version:     i64,
	// Frames changed from outside that still show their old drawing, and whether to flash the new.
	redraws:             map[i64]bool,
	pending_views:       [dynamic]db.View,
	pending_view_frames: [dynamic]View_Of,
	views_arena:         ^virtual.Arena,
	pending_cards:       [dynamic]db.Card_Row,
	// Views written before their layout settled, saved again with it once it does.
	unsettled_views:     [dynamic]Unsettled_View,
	unsettled_loads:     u64,
	// dui ran the first frame, which opens the first screen.
	started:             bool,
}

app: App

View_Of :: struct {
	key: string,
	uid: u64,
}

Unsettled_View :: struct {
	view: db.View,
	of:   View_Of,
}

// A frame as it was before and after a change, absent when it did not exist: its row and
// stored design, in its change's arena.
Snap :: struct {
	id, page, position: i64,
	rev:                i64,
	exists:             bool,
	name:               string,
	x, y:               f64,
	stored:             design.Stored_Frame,
	kind:               string,
	parent:             i64,
}

Change :: struct {
	page:          i64,
	before:        [dynamic]Snap,
	after:         [dynamic]Snap,
	// The arrows the change deleted or moved, as they were and became; one deleted isn't after.
	arrows_before: [dynamic]db.Arrow,
	arrows_after:  [dynamic]db.Arrow,
	// detached are the layer ids detaching gave, by frame, for the arrows into them.
	detached:      map[i64][dynamic]map[string]string,
	selection:     [dynamic]string,
	arena:         ^virtual.Arena,
}

tprintf :: proc(format: string, args: ..any) -> string {
	return fmt.aprintf(format, ..args, allocator = tick_alloc())
}

// frame_key is the renderer id of frame id's root, its document's root id.
frame_key :: proc(id: i64) -> string {
	return tprintf("%d-0", id)
}

// The frame id a renderer node id belongs to, 0 if none.
frame_of_node :: proc(node: string) -> i64 {
	ref, ok := render.node_ref(node)
	if !ok do return 0

	drawn_frame := &render.state.frames[ref.frame]
	key := render.frame_id(drawn_frame)
	id, _ := strconv.parse_i64(strings.truncate_to_byte(key, '-'))
	return id
}

is_root :: proc(node: string) -> bool {
	ref, ok := render.node_ref(node)
	return ok && ref.node == 0
}

frame_index :: proc(id: i64) -> int {
	for frame, i in app.frames {
		if frame.id == id do return i
	}

	return -1
}

toast :: proc(message: string) {
	app.toast = swap_clone(&app.toast_mem, message)
	app.toast_shown_at = now()
}

// db_saved says whether a database write worked, and toasts why it didn't. dsql has already
// logged the failure with its SQL.
db_saved :: proc(err: db.Error, what: string) -> bool {
	if err == nil do return true

	context.allocator = context.temp_allocator
	toast(tprintf("%s: %s", what, cli_db_error(err)))
	return false
}

// --- The renderer's scene.

design_alloc :: proc() -> runtime.Allocator {
	return virtual.arena_allocator(&app.designs_arena)
}

// load_project_designs reads the open project's frames afresh, dropping what was read before.
load_project_designs :: proc(project: i64) {
	app.frames = {}
	app.page_designs = 0
	loader_reset()
	context.allocator = arena.reset(&app.designs_arena)

	designs: ^Designs = nil
	if project != 0 do designs = load_designs(project)
	app.designs = designs

	cards_load(app.designs)
	page_frames()
}

page_frames :: proc() {
	app.frames = make([dynamic]^Design, design_alloc())
	app.page_designs = 0
	app.arrows, _ = db.arrow_list(app.page, design_alloc())
	arrow_routes_forget()
	if app.designs == nil do return

	for frame in app.designs.frames {
		if frame.page == app.page {
			append(&app.frames, frame)
			if is_design(frame) do app.page_designs += 1
		}
	}

	slice.sort_by(app.frames[:], proc(a, b: ^Design) -> bool {
		a_is_section := is_section(a)
		if a_is_section != is_section(b) do return a_is_section

		same_position := a.position == b.position
		return a.position < b.position || (same_position && a.id < b.id)
	})

	plain_keys := make([dynamic]string, tick_alloc())
	for frame in app.frames {
		if !is_design(frame) {
			append(&plain_keys, frame_key(frame.id))
		}
	}
	render.set_plain(plain_keys[:])
}

// order_scene paints the renderer's frames in the page's order.
order_scene :: proc() {
	keys := make([dynamic]string, 0, len(app.frames), tick_alloc())
	for frame in app.frames {
		append(&keys, frame_key(frame.id))
	}

	render.order_frames(keys[:])
}

// draw_frame draws frame on the canvas, its instances expanded. A frame not
// drawn yet, unless detail, starts as a stub sized from its view and is drawn when seen.
draw_frame :: proc(frame: ^Design, key := "", detail := false) {
	own_key := key == ""
	key := key
	if own_key do key = frame_key(frame.id)

	designs := app.designs
	root := frame_root(frame, key)

	may_place_card := own_key && !detail
	if may_place_card && !drawn_in_full(key) && card_place(designs, frame, root) {
		return
	}
	if draw_view(designs, frame, root) do return

	recorded_deps := Deps {
		files = make([dynamic]i64, tick_alloc()),
	}
	designs.deps_recorder = &recorded_deps
	scratch: virtual.Arena
	defer arena.destroy(&scratch)

	source_doc, read := peek_design(designs, frame, virtual.arena_allocator(&scratch))
	if !read {
		designs.deps_recorder = nil
		// A name it couldn't find may turn up.
		frame.drawn.names = names_hash(designs)
		return
	}

	context.allocator = tick_alloc()
	expanded_doc := design.expand_frame(source_doc, &designs.library)
	designs.deps_recorder = nil

	deps, uses_names := view_deps(designs, frame, &recorded_deps, tick_alloc())
	if !deps_edited(designs, deps) {
		names_version: i64 = 0
		if uses_names do names_version = names_hash(designs)
		root.version = view_version(deps, fonts.hash, names_version)
	}

	slot := render.put_frame(expanded_doc, root)
	frame_drawn(designs, frame, key, slot, deps, uses_names)
	if own_key do delete_key(&app.redraws, frame.id)
}

view_version :: proc(deps: [][2]i64, font_hash, names_version: i64) -> u64 {
	FNV_OFFSET_BASIS :: 14695981039346656037
	FNV_PRIME :: 1099511628211

	mix_in :: proc(hash: ^u64, value: i64) {
		remaining := u64(value)
		for _ in 0 ..< 8 {
			low_byte := remaining & 0xff
			hash^ = (hash^ ~ low_byte) * FNV_PRIME
			remaining >>= 8
		}
	}

	hash := u64(FNV_OFFSET_BASIS)
	for dep in deps {
		mix_in(&hash, dep[0])
		mix_in(&hash, dep[1])
	}
	mix_in(&hash, font_hash)
	mix_in(&hash, names_version)

	return (hash &~ render.VERSION_FRESH) | 1
}

frame_root :: proc(frame: ^Design, key: string) -> render.Frame_Root {
	root := render.Frame_Root {
		id   = key,
		name = frame.name,
		x    = frame.x,
		y    = frame.y,
	}
	return root
}

frame_drawn :: proc(
	designs: ^Designs,
	frame: ^Design,
	key: string,
	slot: int,
	deps: [][2]i64,
	uses_names: bool,
) {
	names_version: i64 = 0
	if uses_names do names_version = names_hash(designs)
	drawn_from(frame, deps, names_version)

	if deps_edited(designs, deps) {
		card_forget(frame)
		return
	}

	card_drawn(frame, deps, fonts.hash, names_version)

	views_allocator := views_mem()
	view := db.View {
		frame   = frame.id,
		version = render.VIEW_VERSION,
		fonts   = fonts.hash,
		names   = names_version,
		deps    = slice.clone(deps, views_allocator),
	}
	append(&app.pending_views, view)

	view_of := View_Of {
		key = strings.clone(key, views_allocator),
		uid = render.state.frames[slot].uid,
	}
	append(&app.pending_view_frames, view_of)
}

drawn_from :: proc(frame: ^Design, deps: [][2]i64, names: i64) {
	frame.drawn = Drawn {
		deps  = make([]i64, len(deps), design_alloc()),
		names = names,
	}
	for dep, i in deps {
		frame.drawn.deps[i] = dep[0]
	}
}

draw_view :: proc(designs: ^Designs, frame: ^Design, root: render.Frame_Root) -> bool {
	view, view_err := db.view_get(frame.id, tick_alloc())
	defer if done_err := db.view_done(); done_err != nil do log.warn("view read:", done_err)

	if view_err != nil || view.version != render.VIEW_VERSION || view.fonts != fonts.hash {
		return false
	}
	if view.names != 0 && view.names != names_hash(designs) {
		return false
	}
	if !render.view_has_root(view.bytes) || !deps_current(designs, view.deps) {
		return false
	}

	versioned_root := root
	versioned_root.version = view_version(view.deps, view.fonts, view.names)
	if !render.frame_decode(view.bytes, versioned_root) {
		return false
	}

	drawn_from(frame, view.deps, view.names)

	if !deps_edited(designs, view.deps) {
		card_drawn(frame, view.deps, view.fonts, view.names)
	}

	return true
}

drawn_in_full :: proc(key: string) -> bool {
	slot := render.frame_slot(key)
	return slot >= 0 && !render.frame_is_stub(slot)
}

// deps_edited says whether a frame drawn from deps shows changes that aren't saved.
deps_edited :: proc(designs: ^Designs, deps: [][2]i64) -> bool {
	return theme_drafted(designs) || frames_edited(designs, deps)
}

frames_edited :: proc(designs: ^Designs, deps: [][2]i64) -> bool {
	for dep in deps {
		dependency := find_design(designs, dep[0])
		if dependency != nil && dependency.edited {
			return true
		}
	}

	return false
}

place_frame :: proc(frame: ^Design) {
	root := frame_root(frame, frame_key(frame.id))
	if card_place(app.designs, frame, root) || loader_can_parse(frame) {
		return
	}

	draw_frame(frame)
}

SELECTED_FULL_PX :: 160
FULL_DRAW_WEIGHT :: 64

// load_frames fills in the stubs the renderer showed and wants, nearest the middle of the screen
// first: the parse threads read kept views or parse frames, and finished ones are put in while the
// frame has room. Frames the threads can't read are drawn here. Selected ones in view and big
// enough to work in load first and stay in full.
load_frames :: proc() {
	if app.designs == nil do return

	designs := app.designs

	parse_ids := make([dynamic]i64, tick_alloc())
	fresh: bool
	for id in app.selection {
		ref, found := render.node_ref(id)
		slot := int(ref.frame)
		if !found {
			slot = render.frame_slot(frame_key(key_frame(id)))
		}
		if slot < 0 do continue

		if !render.frame_is_stub(slot) {
			render.frame_set_lazy(slot, false)
			continue
		}
		if !frame_in_reach(slot) do continue

		key := render.frame_id(&render.state.frames[slot])
		frame := find_design(designs, key_frame(key))
		if frame == nil || frame.page != app.page {
			continue
		}

		if loader_can_parse(frame) {
			append(&parse_ids, frame.id)
			fresh = true
		} else if dui.sched_room(render.sched, render.unit_full, FULL_DRAW_WEIGHT) {
			dui.sched_unit_begin(render.sched, render.unit_full)
			draw_in_full(strings.clone(key, tick_alloc()), false)
			dui.sched_unit_end(render.sched, FULL_DRAW_WEIGHT)
		}
	}

	{
		prof.zone("wanted")
		wanted, built := render.take_wanted(tick_alloc())
		fresh ||= built
		for key in wanted {
			if len(parse_ids) >= LOAD_REQUEST_MAX do break

			slot := render.frame_slot(key)
			if !render.frame_is_stub(slot) do continue

			frame := find_design(designs, key_frame(key))
			if frame == nil || frame.page != app.page {
				continue
			}

			if loader_can_parse(frame) {
				append(&parse_ids, frame.id)
			} else if dui.sched_room(render.sched, render.unit_full, FULL_DRAW_WEIGHT) {
				dui.sched_unit_begin(render.sched, render.unit_full)
				draw_in_full(key, true)
				dui.sched_unit_end(render.sched, FULL_DRAW_WEIGHT)
			}
		}
	}

	if fresh {
		prof.zone("loader request")
		loader_request(designs, parse_ids[:])
	}

	if redraw_ids := redraws_due(); len(redraw_ids) > 0 {
		prof.zone("loader request")
		loader_request(designs, redraw_ids, more = true)
	}

	{
		prof.zone("cards install")
		cards_install(designs)
	}

	fit_settle()
	jump_settle()

	{
		prof.zone("theme")
		theme_stale_draw()
	}

	{
		prof.zone("loader install")
		loader_install(designs)
	}
}

frame_in_reach :: proc(slot: int) -> bool {
	bounds := render.state.frames[slot].nodes[0].bounds
	zoom := render.state.camera.zoom
	if f64(max(bounds.w, bounds.h)) * zoom < SELECTED_FULL_PX {
		return false
	}

	return frame_on_canvas(slot)
}

frame_on_canvas :: proc(slot: int) -> bool {
	drawn_frame := &render.state.frames[slot]
	bounds := drawn_frame.nodes[0].bounds
	zoom := render.state.camera.zoom
	w := f64(bounds.w) * zoom
	h := f64(bounds.h) * zoom

	x := (drawn_frame.x + f64(bounds.x) - render.state.camera.x) * zoom
	y := (drawn_frame.y + f64(bounds.y) - render.state.camera.y) * zoom
	canvas := canvas_rect()

	overlaps_x := x < f64(canvas.x + canvas.w) && x + w > f64(canvas.x)
	overlaps_y := y < f64(canvas.y + canvas.h) && y + h > f64(canvas.y)
	return overlaps_x && overlaps_y
}

// draw_in_full replaces the stub key with its frame drawn in full; lazy ones go back to a stub
// once the renderer has their picture.
draw_in_full :: proc(key: string, lazy: bool) {
	frame := find_design(app.designs, key_frame(key))
	if frame == nil || frame.page != app.page {
		return
	}

	draw_frame(frame, detail = true)

	slot := render.frame_slot(key)
	if render.frame_is_stub(slot) {
		render.remove_frames(key)
		return
	}

	render.frame_set_lazy(slot, lazy)
}

key_frame :: proc(key: string) -> i64 {
	id, _ := strconv.parse_i64(strings.truncate_to_byte(key, '-'))
	return id
}

// views_flush writes the views drawn since the last flush, laid out. A view whose layout has not
// settled (a font is still on its way) is written without it, and again with it once it settles.
views_flush :: proc(final := false) {
	fonts_moved := app.unsettled_loads != render.state.loads || final
	revisit := len(app.unsettled_views) > 0 && fonts_moved
	has_views := len(app.pending_views) > 0 || revisit
	nothing_pending := !has_views && len(app.pending_cards) == 0
	if nothing_pending || app.change_depth > 0 {
		return
	}

	if has_views do render.layout_dirty_frames()

	views_allocator := views_mem()
	views := make([dynamic]db.View, 0, len(app.pending_views), views_allocator)
	views_bytes := 0
	app.unsettled_loads = render.state.loads

	for i := len(app.unsettled_views) - 1; revisit && i >= 0; i -= 1 {
		unsettled := &app.unsettled_views[i]
		slot := view_slot(unsettled.of)
		layout := render.layout_state(slot)
		keep := slot >= 0 && layout != .Unsure && !final
		if keep && layout == .Settled {
			view := unsettled.view
			view.deps = slice.clone(view.deps, views_allocator)
			if laid_out := view_encode(&view, slot, views_allocator); laid_out {
				append(&views, view)
				views_bytes += len(view.bytes)
				keep = false
			}
		}

		if !keep {
			unsettled_free(unsettled^)
			unordered_remove(&app.unsettled_views, i)
		}
	}

	for &view, i in app.pending_views {
		view_of := app.pending_view_frames[i]
		slot := view_slot(view_of)
		if slot < 0 do continue

		laid_out := view_encode(&view, slot, views_allocator)
		append(&views, view)
		views_bytes += len(view.bytes)

		if !laid_out && render.layout_state(slot) == .Waiting && !final {
			heap := runtime.heap_allocator()
			unsettled := Unsettled_View {
				view = view,
				of = {key = strings.clone(view_of.key, heap), uid = view_of.uid},
			}
			unsettled.view.deps = slice.clone(view.deps, heap)
			unsettled.view.bytes = nil
			unsettled.view.card = nil
			append(&app.unsettled_views, unsettled)
		}
	}

	if len(views) == 0 && len(app.pending_cards) == 0 {
		clear(&app.pending_views)
		clear(&app.pending_view_frames)
		return
	}

	batch := View_Batch {
		arena = app.views_arena,
		views = views[:],
		cards = app.pending_cards[:],
		bytes = views_bytes,
	}
	app.pending_views = nil
	app.pending_view_frames = nil
	app.pending_cards = nil
	app.views_arena = nil

	if loader_ready() {
		views_send(batch)
	} else {
		if err := db.view_put(batch.views, batch.cards); err != nil do log.warn("view write:", err)
		batch_free(batch)
	}
}

@(private = "file")
view_slot :: proc(view_of: View_Of) -> int {
	slot := render.frame_slot(view_of.key)
	if slot < 0 do return -1

	drawn_frame := &render.state.frames[slot]
	if drawn_frame.uid != view_of.uid || drawn_frame.dirty || drawn_frame.stub {
		return -1
	}

	return slot
}

// view_encode fills in the view's bytes and card from the frame in slot, laid out.
@(private = "file")
view_encode :: proc(view: ^db.View, slot: int, allocator: runtime.Allocator) -> (laid_out: bool) {
	view.bytes, laid_out = render.frame_encode(slot, allocator)

	geometry, version, ok := render.card_of_frame(slot)
	if !ok || version != view_version(view.deps, view.fonts, view.names) {
		return laid_out
	}

	view.card = render.card_bytes(geometry, allocator)
	frame := find_design(app.designs, view.frame)
	if frame != nil && frame.card_src.ok {
		frame.card = {
			geometry = geometry,
			has_view = true,
			fonts    = view.fonts,
			names    = view.names,
			deps     = frame.card_src.deps,
			ok       = true,
		}
	}

	return laid_out
}

@(private = "file")
unsettled_free :: proc(unsettled: Unsettled_View) {
	heap := runtime.heap_allocator()
	delete(unsettled.view.deps, heap)
	delete(unsettled.of.key, heap)
}

// redraw draws again the page's frames of files and those placing them, however deep.
redraw :: proc(files: map[i64]bool) {
	context.allocator = tick_alloc()
	for frame in app.frames {
		uses := files[frame.id]
		for id in frame.drawn.deps {
			uses ||= files[id]
		}

		if uses do draw_frame(frame)
	}
}

clear_scene :: proc() {
	render.text_edit_stop()
	render.clear_frames()
}

// --- Screens.

// What the app remembers between runs besides the open project.
prefs_load :: proc() {
	sort_pref := db.pref_get("sort", tick_alloc()) or_else ""
	dashboard_state.sort = .Edited
	if sort_pref == "name" do dashboard_state.sort = .Name

	perf_load()
	canvas_color_load()
}

canvas_color_load :: proc() {
	render.state.background = look.rgb(DEFAULT_CANVAS)
	canvas_color_pref := db.pref_get("canvas_color", tick_alloc()) or_else ""
	if canvas_color, ok := strconv.parse_u64(canvas_color_pref, 16); ok {
		render.state.background = look.rgb(u32(canvas_color))
	}
}

open_dashboard :: proc() {
	nav_leave()
	save_camera_now()
	end_text_edit()
	app.screen = .Dashboard
	clear_selection()
	license_reload()

	app.projects, _ = db.project_list(
		sort = dashboard_state.sort,
		allocator = swap(&dashboard_state.projects_mem),
	)
	dashboard_reload()
	clear_scene()
	render.canvas_closed()
	load_project_designs(0)

	// Each project's card draws its first frame, live.
	for project in app.projects {
		if project.cover == 0 do continue

		{
			context.allocator = design_alloc()
			app.designs = load_designs(project.id)
		}

		cover := find_design(app.designs, project.cover)
		if cover != nil {
			draw_frame(cover, tprintf("cover%d", project.id))
		}
	}

	app.designs = nil
	db_saved(db.pref_set("project", ""), "Can't remember the project")
	nav.ready = true
}

open_project :: proc(id: i64, page: i64 = 0) {
	nav_leave()
	nav.inside += 1
	defer nav.inside -= 1

	for project in app.projects {
		if project.id == id {
			app.project = project
			app.project.name = swap_clone(&app.project_name, project.name)
		}
	}

	if app.project.id != id {
		if row, err := db.project_get(id, swap(&app.project_name)); err == nil {
			app.project = {}
			app.project.row = row
		}
	}

	reload_pages(id)
	if len(app.pages) == 0 {
		_, create_err := db.page_create(id, "Page 1")
		if !db_saved(create_err, "Can't create the page") do return
		reload_pages(id)
	}

	wanted_page := app.project.page
	if page != 0 do wanted_page = page

	target_page := app.pages[0].id
	for existing_page in app.pages {
		if existing_page.id == wanted_page do target_page = existing_page.id
	}

	app.screen = .Editor
	focus_pref := db.pref_get("focus", tick_alloc()) or_else ""
	sidebar_hidden_pref := db.pref_get("sidebar_hidden", tick_alloc()) or_else ""
	app.focus = focus_pref != ""
	app.sidebar_hidden = sidebar_hidden_pref != ""

	clear_history()
	load_project_designs(id)
	db_saved(db.pref_set("project", tprintf("%d", id)), "Can't remember the project")
	open_page(target_page)
}

open_page :: proc(page: i64) {
	prof.zone("open page")
	nav_leave()
	save_camera_now()
	end_text_edit()
	clear_selection()
	clear(&app.jump_frames)

	{
		prof.zone("cards snapshot")
		cards_snapshot()
	}

	app.page = page
	app.project.page = page
	db_saved(db.project_set_page(app.project.id, page), "Can't remember the page")

	{
		prof.zone("clear scene")
		clear_scene()
		clear(&theme_stale)
	}

	{
		prof.zone("page frames")
		page_frames()
	}

	seen := false
	for existing_page in app.pages {
		if existing_page.id == page {
			seen = existing_page.camera.z > 0
		}
	}

	wait_ms := CARDS_WAIT_MS
	if seen do wait_ms = CARDS_REVISIT_MS

	ready: bool
	{
		prof.zone("cards wait")
		ready = cards_wait(app.designs, wait_ms)
	}

	{
		prof.zone("place frames")
		for frame in app.frames {
			place_frame(frame)
		}
	}

	camera: [3]f64
	for existing_page in app.pages {
		if existing_page.id == page do camera = existing_page.camera
	}

	if camera.z > 0 {
		render.camera_set_view(camera.x, camera.y, camera.z)
	} else if len(app.frames) == 0 {
		canvas := canvas_rect()
		center_x := -f64(canvas.x + canvas.w / 2)
		center_y := -f64(canvas.y + canvas.h / 2)
		render.camera_set_view(center_x, center_y, 1)
	} else if ready {
		fit_view(glide = false)
	} else {
		fit_guess()
	}

	camera_glide.active = false
	camera_smooth = {}
	app.saved_camera = {render.state.camera.x, render.state.camera.y, render.state.camera.zoom}
	app.fit_pending = !ready && camera.z <= 0 && len(app.frames) > 0
	app.camera_before_fit = cam_now()
	nav.ready = true

	if app.designs != nil && !app.designs.far_cards_requested {
		prof.zone("cards request")
		cards_request(app.designs)
	}

	trace_visit(page)
}

FIT_GUESS_W :: 1440
FIT_GUESS_H :: 1024
FIT_GUESS_LABEL_H :: 24
FIT_PADDING :: 64

fit_guess :: proc() {
	size := [2]f64{FIT_GUESS_W, FIT_GUESS_H}
	for frame in app.frames {
		if !frame.card.ok do continue

		card_box := frame.card.geometry.box
		size = {f64(card_box.w), f64(card_box.h)}
		break
	}

	min_x := max(f64)
	min_y := max(f64)
	max_x := -max(f64)
	max_y := -max(f64)
	for frame in app.frames {
		w := size.x
		h := size.y
		if frame.card.ok {
			card_box := frame.card.geometry.box
			w = f64(card_box.w)
			h = f64(card_box.h)
		}

		if !render.finite(frame.x, frame.y, w, h) {
			continue
		}

		min_x = min(min_x, frame.x)
		min_y = min(min_y, frame.y - FIT_GUESS_LABEL_H)
		max_x = max(max_x, frame.x + w)
		max_y = max(max_y, frame.y + h)
	}

	render.state.css_w, render.state.css_h = canvas_size()
	render.camera_fit_box(min_x, min_y, max_x, max_y, FIT_PADDING)

	canvas := canvas_rect()
	render.state.camera.x -= f64(canvas.x) / render.state.camera.zoom
	render.state.camera.y -= f64(canvas.y) / render.state.camera.zoom

	render.state.css_w = platform.state.w
	render.state.css_h = platform.state.h
	render.state.dirty = true
}

fit_settle :: proc() {
	if !app.fit_pending do return

	for frame in app.frames {
		if frame.card_wait do return
	}

	app.fit_pending = false
	if cam_now() == app.camera_before_fit do fit_view()
}

// Jumping to a 32px icon shouldn't fill the screen with it.
JUMP_MAX_ZOOM :: 2

// jump_to_frames zooms to frames of the open page. Just after it opens they may still be loading:
// then the jump waits for them, unless the camera moves first.
jump_to_frames :: proc(frame_ids: ..i64) {
	clear(&app.jump_frames)
	append(&app.jump_frames, ..frame_ids)
	// The frame's end would unsnap it, which jump_settle would take for a move.
	render.camera_unsnap()
	app.camera_before_jump = cam_now()

	jump_settle()
}

jump_settle :: proc() {
	if len(app.jump_frames) == 0 do return

	if app.screen != .Editor || cam_now() != app.camera_before_jump {
		clear(&app.jump_frames)
		return
	}

	frame_keys := make([dynamic]string, tick_alloc())
	for id in app.jump_frames {
		frame := find_design(app.designs, id)
		if frame == nil || frame.page != app.page do continue

		key := strings.clone(frame_key(id), tick_alloc())
		if render.frame_slot(key) < 0 do return

		append(&frame_keys, key)
	}

	clear(&app.jump_frames)
	app.fit_pending = false
	zoom_to_nodes(frame_keys[:], JUMP_MAX_ZOOM)
}

fit_view :: proc(glide := true) {
	if len(render.state.frames) == 0 {
		return
	}

	before := cam_now()
	render.state.css_w, render.state.css_h = canvas_size()
	render.camera_fit_all(FIT_PADDING)

	// The fit sees a viewport the size of the canvas at the window's origin; move it between the panels.
	canvas := canvas_rect()
	render.state.camera.x -= f64(canvas.x) / render.state.camera.zoom
	render.state.camera.y -= f64(canvas.y) / render.state.camera.zoom

	render.state.css_w = platform.state.w
	render.state.css_h = platform.state.h
	render.state.dirty = true

	if glide do glide_from(before, FIT_GLIDE_S)
}

canvas_size :: proc() -> (f32, f32) {
	canvas := canvas_rect()
	return canvas.w, canvas.h
}

save_camera_now :: proc() {
	if app.screen != .Editor || app.page == 0 {
		return
	}

	camera := [3]f64{render.state.camera.x, render.state.camera.y, render.state.camera.zoom}
	if camera == app.saved_camera do return

	if err := db.page_save_camera(app.page, camera); err != nil do log.warn("camera not saved:", err)
	for &page in app.pages {
		if page.id == app.page {
			page.camera = camera
		}
	}

	app.saved_camera = camera
}

reload_pages :: proc(project: i64) {
	app.pages, _ = db.page_list(project, swap(&app.pages_mem))
}

// --- Selection.

clear_selection :: proc() {
	select_only()
}

// ids may be the selected ones themselves.
select_only :: proc(ids: ..string) {
	selection_allocator := swap(&app.selection_mem)
	clear(&app.selection)
	for id in ids {
		append(&app.selection, strings.clone(id, selection_allocator))
	}

	sync_selection()
}

toggle_selected :: proc(id: string) {
	for selected_id, i in app.selection {
		if selected_id == id {
			ordered_remove(&app.selection, i)
			sync_selection()
			return
		}
	}

	append(&app.selection, strings.clone(id, swap_alloc(&app.selection_mem)))
	sync_selection()
}

is_selected :: proc(id: string) -> bool {
	for selected_id in app.selection {
		if selected_id == id do return true
	}

	return false
}

sync_selection :: proc() {
	render.set_highlight_ids(1, strings.join(app.selection[:], "\n", tick_alloc()))
	sync_around()
}

// The sections holding the selection stay outlined. Hovering doesn't outline sections: it
// blinked on and off as the pointer crossed a section's frames and the gaps between them.
sync_around :: proc() {
	sections := make([dynamic]string, tick_alloc())
	for id in app.selection {
		frame := find_design(app.designs, frame_of_node(id))
		// Through what a caption, marker or pointer is attached to, up to its section.
		for depth := 0;
		    frame != nil && frame.parent != 0 && frame.parent != frame.id && depth < 16;
		    depth += 1 {
			frame = find_design(app.designs, frame.parent)
			if frame == nil || !is_section(frame) do continue
			key := frame_key(frame.id)
			if !slice.contains(sections[:], key) do append(&sections, key)
		}
	}

	ids := strings.join(sections[:], "\n", tick_alloc())
	if ids != string(render.state.around[:]) do render.set_highlight_ids(4, ids)
}

// Drops selected ids the scene no longer has.
prune_selection :: proc() {
	for i := len(app.selection) - 1; i >= 0; i -= 1 {
		if _, ok := render.node_ref(app.selection[i]); !ok {
			ordered_remove(&app.selection, i)
		}
	}

	sync_selection()
}

// --- Changes: every edit snapshots the frames it touches, saves them and can be undone.

// Changes nest: the outermost commit saves them all as one undo step.
tx_begin :: proc() {
	app.change_depth += 1
	if app.change_depth > 1 do return

	outside_refresh()

	change_arena, _ := virtual.arena_growing_bootstrap_new_by_offset(virtual.Arena, 0, 64 << 10)
	change_allocator := virtual.arena_allocator(change_arena)

	app.open_change = Change {
		page      = app.page,
		arena     = change_arena,
		before    = make([dynamic]Snap, change_allocator),
		after     = make([dynamic]Snap, change_allocator),
		selection = make([dynamic]string, change_allocator),
	}

	for selected_id in app.selection {
		append(&app.open_change.selection, strings.clone(selected_id, change_allocator))
	}
}

// Remembers frame id as it is before the change touches it.
tx_touch :: proc(id: i64) {
	for snap in app.open_change.before {
		if snap.id == id do return
	}

	append(&app.open_change.before, snap_of(&app.open_change, id))
}

// Remembers the layer ids detaching gave in the open change, for the arrows into them.
tx_detached :: proc(moved: map[i64][dynamic]map[string]string) {
	change := &app.open_change
	context.allocator = virtual.arena_allocator(change.arena)

	if change.detached == nil do change.detached = make(map[i64][dynamic]map[string]string)
	for frame_id, moves in moved {
		kept := make([dynamic]map[string]string)
		for ids in moves {
			copied := make(map[string]string)
			for old, new_id in ids {
				copied[strings.clone(old)] = strings.clone(new_id)
			}
			append(&kept, copied)
		}
		change.detached[frame_id] = kept
	}
}

// Remembers that the open change made frame id.
tx_made :: proc(id: i64) {
	append(&app.open_change.before, Snap{id = id})
}

snap_of :: proc(change: ^Change, id: i64) -> Snap {
	context.allocator = virtual.arena_allocator(change.arena)
	frame := find_design(app.designs, id)
	if frame == nil {
		return Snap{id = id}
	}

	load_stored(frame)

	snap := Snap {
		id       = id,
		page     = frame.page,
		position = frame.position,
		rev      = frame.rev,
		exists   = true,
		name     = strings.clone(frame.name),
		x        = frame.x,
		y        = frame.y,
		stored   = clone_stored(frame.stored),
		kind     = strings.clone(frame.kind),
		parent   = frame.parent,
	}
	return snap
}

clone_stored :: proc(
	src: design.Stored_Frame,
	allocator := context.allocator,
) -> design.Stored_Frame {
	cloned := src
	cloned.html = strings.clone(src.html, allocator)
	return cloned
}

tx_commit :: proc() {
	if app.change_depth == 0 do return

	app.change_depth -= 1
	if app.change_depth > 0 do return

	// Edits run with the designs' allocator; the history and app state must not.
	context.allocator = runtime.default_allocator()

	designs := app.designs
	changed := make([dynamic]^Design, tick_alloc())
	gone := make([dynamic]i64, tick_alloc())
	files := make(map[i64]bool, allocator = tick_alloc())

	// Frames an edit touched but left as they were (a failed or no-op edit) are no change.
	for i := len(app.open_change.before) - 1; i >= 0; i -= 1 {
		snap := app.open_change.before[i]
		frame := find_design(designs, snap.id)

		differs := false
		if frame != nil {
			moved :=
				frame.x != snap.x ||
				frame.y != snap.y ||
				frame.position != snap.position ||
				frame.page != snap.page ||
				frame.parent != snap.parent
			differs = frame.edited || !snap.exists || frame.name != snap.name || moved
		}

		switch {
		case frame == nil && snap.exists:
			append(&gone, snap.id)

		case differs:
			append(&changed, frame)

		case:
			ordered_remove(&app.open_change.before, i)
			continue
		}

		files[snap.id] = true
	}

	if len(app.open_change.before) == 0 {
		change_free(&app.open_change)
		return
	}

	if !db_saved(db.begin(), "Can't save") {
		apply_snaps(app.open_change.before[:])
		change_free(&app.open_change)
		return
	}

	for snap in app.open_change.before {
		if !snap.exists do continue

		rev, err := db.frame_rev(snap.id)
		if err == nil && rev == snap.rev {
			continue
		}

		db.rollback()
		toast(tprintf("%s changed meanwhile, so your edit was undone", snap.name))
		for touched in app.open_change.before {
			outside_note(touched.id, true)
		}
		change_free(&app.open_change)
		app.db_version = -1
		return
	}

	save_err: string
	{
		context.allocator = design_alloc()
		save_err = save_designs(designs, changed[:], gone[:])
	}
	if save_err == "" {
		if err := change_arrows(&app.open_change, gone[:]); err != nil do save_err = cli_db_error(err)
	}
	if save_err == "" {
		if err := db.commit(); err != nil do save_err = cli_db_error(err)
	}

	if save_err != "" {
		db.rollback()
		toast(tprintf("Can't save: %s", save_err))
		apply_snaps(app.open_change.before[:])
		change_free(&app.open_change)
		return
	}

	for snap in app.open_change.before {
		append(&app.open_change.after, snap_of(&app.open_change, snap.id))
	}
	append(&app.undo, app.open_change)

	for &change in app.redo {
		change_free(&change)
	}
	clear(&app.redo)

	app.open_change = {}
	after_change(files)

	// The frames just drawn show this change; an outside write that came before it mustn't prune it.
	for id in files {
		delete_key(&app.outside.files, id)
		delete_key(&app.outside.content, id)
	}
}

DESIGNS_RELOAD_BYTES :: 256 << 20

// after_change draws what a saved change touched, and reads the project afresh once edits have
// left much behind in the arena.
after_change :: proc(files: map[i64]bool) {
	for id in files {
		if find_design(app.designs, id) == nil {
			render.remove_frames(frame_key(id))
		}
	}

	if app.designs_arena.total_used > DESIGNS_RELOAD_BYTES {
		load_project_designs(app.project.id)
		for frame in app.frames {
			draw_frame(frame)
		}
	} else {
		page_frames()
		redraw(files)
	}
	order_scene()

	prune_selection()
}

change_free :: proc(change: ^Change) {
	if change.arena != nil do arena.destroy(change.arena)

	change^ = {}
}

clear_history :: proc() {
	for &change in app.undo {
		change_free(&change)
	}
	for &change in app.redo {
		change_free(&change)
	}

	clear(&app.undo)
	clear(&app.redo)

	// Nothing can be undone now, so only a paste may still need a picture no frame uses.
	kept := make([dynamic]string, tick_alloc())
	for clip_frame in clipboard.frames {
		append(&kept, ..db.image_names(clip_frame.stored.html))
	}
	if err := db.images_loose_clear(kept[:]); err != nil {
		log.warn("old images not let go:", err)
	}
}

// change_arrows deletes the arrows of the frames gone and points the ones into detached layers
// at the layers they became, keeping them as they were and became for undo.
change_arrows :: proc(change: ^Change, gone: []i64) -> db.Error {
	if len(gone) == 0 && len(change.detached) == 0 do return nil

	context.allocator = virtual.arena_allocator(change.arena)

	pages := make([dynamic]i64, tick_alloc())
	for snap in change.before {
		if snap.exists && !slice.contains(pages[:], snap.page) do append(&pages, snap.page)
	}

	for page in pages {
		arrows := db.arrow_list(page) or_return
		for arrow in arrows {
			if slice.contains(gone, arrow.from_frame) || slice.contains(gone, arrow.to_frame) {
				append(&change.arrows_before, arrow)
				db.arrow_delete(arrow.id) or_return
				continue
			}

			moved := arrow
			for ids in change.detached[arrow.to_frame] {
				moved.to_node, _ = design.detached_id(ids, moved.to_node)
			}
			if moved.to_node != arrow.to_node {
				append(&change.arrows_before, arrow)
				append(&change.arrows_after, moved)
				db.arrow_update(moved) or_return
			}
		}
	}
	return nil
}

// put_arrows makes the arrows of current what they are in arrows.
put_arrows :: proc(arrows, current: []db.Arrow) -> db.Error {
	outer: for arrow in current {
		for kept in arrows {
			if kept.id == arrow.id do continue outer
		}
		db.arrow_delete(arrow.id) or_return
	}

	for arrow in arrows {
		db.arrow_put(arrow) or_return
	}
	return nil
}

// Puts the frames of snaps back as they were, and arrows.
apply_snaps :: proc(
	snaps: []Snap,
	current: []Snap = nil,
	arrows: []db.Arrow = nil,
	current_arrows: []db.Arrow = nil,
) -> (
	applied: bool,
	err: string,
) {
	context.allocator = design_alloc()
	designs := app.designs
	files := make(map[i64]bool, allocator = tick_alloc())

	if begin_err := db.begin(); begin_err != nil do return false, cli_db_error(begin_err)
	defer if err != "" {
		db.rollback()
		load_project_designs(app.project.id)
	}

	for snap in current {
		rev, read_err := db.frame_rev(snap.id)
		exists := read_err == nil
		if exists != snap.exists || (exists && rev != snap.rev) {
			db.rollback()
			return false, ""
		}
	}

	for &snap in snaps {
		files[snap.id] = true
		frame := find_design(designs, snap.id)

		if !snap.exists {
			if frame != nil do drop_design(designs, snap.id)

			if delete_err := db.frame_delete(snap.id); delete_err != nil {
				return false, cli_db_error(delete_err)
			}
			continue
		}

		fresh := frame == nil
		if fresh do frame = new(Design)

		frame^ = {
			id       = snap.id,
			page     = snap.page,
			position = snap.position,
			name     = strings.clone(snap.name),
			x        = snap.x,
			y        = snap.y,
			kind     = strings.clone(snap.kind),
			parent   = snap.parent,
		}
		if fresh do add_design(designs, frame)

		frame.loaded = true
		frame.stored.html = strings.clone(snap.stored.html)
		frame.stored.next_id = snap.stored.next_id
		if write_err := write_design(frame); write_err != "" do return false, write_err
		relabel_history(snap.id, snap.rev, frame.rev)
		snap.rev = frame.rev
	}

	if arrows_err := put_arrows(arrows, current_arrows); arrows_err != nil {
		return false, cli_db_error(arrows_err)
	}
	if touch_err := db.project_touch(app.project.id); touch_err != nil {
		return false, cli_db_error(touch_err)
	}
	if commit_err := db.commit(); commit_err != nil do return false, cli_db_error(commit_err)

	after_change(files)
	return true, ""
}

// relabel_history gives the history's snaps of frame id at rev old the rev new. They hold the same
// frame, so the next undo or redo must not find it changed.
relabel_history :: proc(id, old, new: i64) {
	for stack in ([]^[dynamic]Change{&app.undo, &app.redo}) {
		for &change in stack^ {
			relabel_snaps(change.before[:], id, old, new)
			relabel_snaps(change.after[:], id, old, new)
		}
	}
}

relabel_snaps :: proc(snaps: []Snap, id, old, new: i64) {
	for &snap in snaps {
		if snap.id == id && snap.rev == old do snap.rev = new
	}
}

undo :: proc() {
	end_text_edit()
	outside_refresh()
	if len(app.undo) == 0 do return

	change := pop(&app.undo)
	undone_page, _ := db.page_get(change.page, tick_alloc())
	if undone_page.project != app.project.id {
		history_clash(&change, "undone")
		return
	}

	if change.page != app.page {
		open_page(change.page)
	}

	applied, err := apply_snaps(
		change.before[:],
		change.after[:],
		change.arrows_before[:],
		change.arrows_after[:],
	)
	if err != "" {
		toast(tprintf("Can't undo: %s", err))
		append(&app.undo, change)
		return
	}
	if !applied {
		history_clash(&change, "undone")
		return
	}

	select_only(..change.selection[:])
	prune_selection()

	append(&app.redo, change)
}

redo :: proc() {
	end_text_edit()
	outside_refresh()
	if len(app.redo) == 0 do return

	change := pop(&app.redo)
	redone_page, _ := db.page_get(change.page, tick_alloc())
	if redone_page.project != app.project.id {
		history_clash(&change, "redone")
		return
	}

	if change.page != app.page {
		open_page(change.page)
	}

	applied, err := apply_snaps(
		change.after[:],
		change.before[:],
		change.arrows_after[:],
		change.arrows_before[:],
	)
	if err != "" {
		toast(tprintf("Can't redo: %s", err))
		append(&app.redo, change)
		return
	}
	if !applied {
		history_clash(&change, "redone")
		return
	}

	prune_selection()

	append(&app.undo, change)
}

history_clash :: proc(change: ^Change, verb: string) {
	toast(tprintf("Changed meanwhile, so it can't be %s", verb))
	for snap in change.before {
		outside_note(snap.id, true)
	}
	change_free(change)
	app.db_version = -1
}

end_text_edit :: proc() {
	if !render.state.text_edit.active do return

	commit_text_edit()
	render.text_edit_stop()
}

// --- Writes from outside: the CLI, run by an agent, on the same database.

// Draws what the database holds now if another process wrote it, unless an edit is under way.
OUTSIDE_POLL_MS :: 50

outside_changes :: proc() -> bool {
	now_ms := render.real_ms()
	checked_recently :=
		now_ms - app.outside_checked_at < OUTSIDE_POLL_MS && now_ms >= app.outside_checked_at
	if !platform.state.notified && checked_recently {
		return false
	}

	app.outside_checked_at = now_ms
	platform.state.notified = false

	data_version, version_err := db.data_version()
	if version_err != nil do return false

	// The open dialog holds the page's reload back; the rules it shows are read here instead.
	if rules.editing && rules_changed() do return true

	if app.db_version == 0 {
		app.db_version = data_version
	}
	if data_version == app.db_version do return false

	if user_busy() do return false

	app.db_version = data_version
	defer outside_clear()

	license_reload()
	switch app.screen {
	case .Dashboard:
		open_dashboard()
	case .Editor:
		reload_page()
	case .Welcome:
	}

	render.scene_changed()
	return true
}

// True while a frame changing under the user would get in their way.
user_busy :: proc() -> bool {
	editing_text := dui_typing() || render.state.text_edit.active
	return(
		editing_text ||
		app.change_depth > 0 ||
		platform.state.down ||
		dialog_state.kind != .None ||
		rules.editing \
	)
}

// redraw_later leaves frame's old drawing up until the parse threads have read its new form, as
// reading a big one here would hold the frame up.
redraw_later :: proc(frame: ^Design, flash: bool) -> bool {
	if render.frame_slot(frame_key(frame.id)) < 0 || !loader_can_parse(frame) {
		return false
	}

	context.allocator = runtime.default_allocator()
	app.redraws[frame.id] = flash
	loader_skip_view(frame.id)
	return true
}

redraw_now :: proc(frame: ^Design) {
	render.flash_armed = app.redraws[frame.id]
	draw_frame(frame)
	render.flash_armed = false
	delete_key(&app.redraws, frame.id)
	prune_selection()
}

// redraws_due lists the frames of app.redraws to parse, and draws or drops the ones that can't be.
redraws_due :: proc() -> []i64 {
	if len(app.redraws) == 0 || user_busy() {
		return nil
	}

	due := make([dynamic]i64, tick_alloc())
	waiting, _ := slice.map_keys(app.redraws, tick_alloc())
	for id in waiting {
		frame := find_design(app.designs, id)
		gone := frame == nil || frame.page != app.page
		if gone || render.frame_slot(frame_key(id)) < 0 {
			delete_key(&app.redraws, id)
			continue
		}

		if loader_can_parse(frame) {
			append(&due, id)
		} else {
			redraw_now(frame)
		}
	}

	return due[:]
}

shown_page_gone :: proc() -> bool {
	page, _ := db.page_get(app.page, tick_alloc())
	if page.project == app.project.id {
		return false
	}

	reload_page()
	toast("The page you were on was deleted")
	return true
}

reload_page :: proc() {
	project, project_err := db.project_get(app.project.id, swap(&app.project_name))
	if project_err == .No_Rows {
		open_dashboard()
		return
	}

	page, page_err := db.page_get(app.page, tick_alloc())
	if page_err == .No_Rows || (page_err == nil && page.project != app.project.id) {
		open_project(app.project.id)
		return
	}

	rows, rows_err := db.frame_list(app.project.id, tick_alloc())
	if project_err != nil || page_err != nil || rows_err != nil {
		toast("Can't read the database; try again")
		return
	}

	app.project.name = project.name
	reload_pages(app.project.id)
	diff := outside_diff(rows[:])

	for id in app.outside.files {
		diff.files[id] = true
	}
	for id in app.outside.content {
		diff.content[id] = true
	}
	diff.order ||= app.outside.order

	for id in app.redraws {
		diff.files[id] = true
		diff.content[id] = true
	}
	clear(&app.redraws)

	drawn_before := make(map[i64]Drawn, allocator = tick_alloc())
	for frame in app.frames {
		// One still loading is asked for again.
		if frame.card_wait && render.frame_slot(frame_key(frame.id)) < 0 {
			continue
		}

		drawn_before[frame.id] = Drawn {
			deps  = slice.clone(frame.drawn.deps, tick_alloc()),
			names = frame.drawn.names,
		}
	}
	was_empty := len(app.frames) == 0

	theme_before: i64 = -1
	had_theme := false
	if app.designs != nil {
		theme_before = app.designs.theme_rev
		had_theme = app.designs.library.theme != nil
	}

	load_project_designs(app.project.id)

	has_theme := app.designs.library.theme != nil
	theme_changed := app.designs.theme_rev != theme_before || has_theme != had_theme
	if theme_changed {
		for frame in app.frames {
			diff.content[frame.id] = true
		}
	}

	kept := make(map[i64]bool, allocator = tick_alloc())
	for frame in app.frames {
		kept[frame.id] = true
	}
	for id in diff.files {
		if !kept[id] {
			render.remove_frames(frame_key(id))
		}
	}

	unplaced := false
	if diff.order {
		clear_scene()
		for frame in app.frames {
			place_frame(frame)
			unplaced ||= render.frame_slot(frame_key(frame.id)) < 0
		}
	} else {
		for frame in app.frames {
			before, had_before := drawn_before[frame.id]
			if !had_before {
				place_frame(frame)
				unplaced ||= render.frame_slot(frame_key(frame.id)) < 0
				continue
			}

			frame.drawn = Drawn {
				deps  = slice.clone(before.deps, design_alloc()),
				names = before.names,
			}

			content_changed := diff.content[frame.id] || content_of(diff, before.deps)
			names_changed := before.names != 0 && before.names != names_hash(app.designs)
			edited := diff.files[frame.id] || content_changed
			if !edited && !names_changed do continue

			if (content_changed || names_changed) && redraw_later(frame, edited) {
				continue
			}

			render.flash_armed = edited
			draw_frame(frame)
			render.flash_armed = false
		}
	}

	if unplaced do cards_request(app.designs, near_only = true)

	prune_history(diff.files)
	prune_selection()
	if was_empty && len(app.frames) > 0 {
		app.fit_pending = true
		app.camera_before_fit = cam_now()
	}
}

Outside_Diff :: struct {
	files:   map[i64]bool,
	content: map[i64]bool,
	order:   bool,
}

content_of :: proc(diff: Outside_Diff, ids: []i64) -> bool {
	for id in ids {
		if diff.content[id] do return true
	}

	return false
}

outside_diff :: proc(rows: []db.Frame) -> Outside_Diff {
	diff: Outside_Diff
	diff.files = make(map[i64]bool, allocator = tick_alloc())
	diff.content = make(map[i64]bool, allocator = tick_alloc())
	seen := make(map[i64]bool, allocator = tick_alloc())

	for row in rows {
		seen[row.id] = true
		frame := find_design(app.designs, row.id)

		if frame == nil {
			diff.files[row.id] = true
			diff.content[row.id] = true
			continue
		}

		if frame.rev != row.rev {
			diff.files[row.id] = true
			diff.content[row.id] = true
		}

		moved := frame.page != row.page || frame.x != row.x || frame.y != row.y
		if moved {
			diff.files[row.id] = true
		}

		reordered := frame.position != row.position || frame.page != row.page
		if reordered do diff.order = true
	}

	if app.designs != nil {
		for frame in app.designs.frames {
			if seen[frame.id] do continue

			diff.files[frame.id] = true
			diff.content[frame.id] = true
		}
	}

	return diff
}

outside_note :: proc(id: i64, content: bool) {
	context.allocator = runtime.default_allocator()
	app.outside.files[id] = true
	if content {
		app.outside.content[id] = true
	}
}

outside_clear :: proc() {
	clear(&app.outside.files)
	clear(&app.outside.content)
	app.outside.order = false
}

outside_refresh :: proc() {
	if app.screen != .Editor || app.designs == nil {
		return
	}

	data_version, version_err := db.data_version()
	if version_err != nil do return

	if data_version == app.db_version || data_version == app.outside_version {
		return
	}

	// A failed read would look like every frame deleted; try again next time instead.
	rows, err := db.frame_list(app.project.id, tick_alloc())
	if err != nil do return

	app.outside_version = data_version
	diff := outside_diff(rows[:])
	if len(diff.files) == 0 do return

	designs := app.designs
	context.allocator = design_alloc()
	app.outside.order ||= diff.order

	for row in rows {
		if !diff.files[row.id] {
			continue
		}

		content_changed := diff.content[row.id]
		outside_note(row.id, content_changed)

		frame := find_design(designs, row.id)
		if frame == nil {
			frame = new(Design)
			frame.id = row.id
			add_design(designs, frame)
		}

		frame.page = row.page
		frame.x = row.x
		frame.y = row.y
		frame.position = row.position
		frame.kind = strings.clone(row.kind)
		frame.parent = row.parent
		if !content_changed do continue

		frame.name = strings.clone(design.cap_name(row.name))
		names_gen += 1
		frame.rev = row.rev
		frame.stored = {
			next_id = row.next_id,
		}
		frame.loaded = false
		frame.read = .Unread
		frame.doc = {}
		uses_gen += 1
		frame.err = ""
		frame.edited = false
	}

	seen := make(map[i64]bool, allocator = tick_alloc())
	for row in rows {
		seen[row.id] = true
	}

	for i := len(designs.frames) - 1; i >= 0; i -= 1 {
		id := designs.frames[i].id
		if seen[id] do continue

		outside_note(id, true)
		drop_design(designs, id)
	}

	stale := make(map[i64]bool, allocator = tick_alloc())
	for id in diff.content {
		stale[id] = true
	}

	for spreading := true; spreading; {
		spreading = false
		for frame in designs.frames {
			if stale[frame.id] do continue

			for id in design_uses(frame, tick_alloc()) {
				if !stale[id] do continue

				stale[frame.id] = true
				spreading = true
				if frame.read == .Read {
					frame.read = .Unread
					frame.doc = {}
					uses_gen += 1
				}
				break
			}
		}
	}

	page_frames()
	prune_history(diff.files)
}

prune_history :: proc(files: map[i64]bool) {
	touches :: proc(change: Change, files: map[i64]bool) -> bool {
		for snap in change.before {
			if files[snap.id] do return true
		}
		for snap in change.after {
			if files[snap.id] do return true
		}

		return false
	}

	histories := []^[dynamic]Change{&app.undo, &app.redo}
	for history in histories {
		for i := len(history) - 1; i >= 0; i -= 1 {
			if !touches(history[i], files) {
				continue
			}

			change_free(&history[i])
			ordered_remove(history, i)
		}
	}
}

open_link :: proc(url: string) {
	if reference, ok := reference_parse(url, tick_alloc()); ok {
		open_reference(reference)
		return
	}

	rest := strings.trim_prefix(url, "designobo://")
	path, _, query := strings.partition(rest, "?")

	trimmed_path := strings.trim_suffix(path, "/")
	if !strings.has_prefix(path, "projects/") {
		toast("Can't open that link")
		return
	}

	project_text := strings.trim_prefix(trimmed_path, "projects/")
	if project_text == "" || strings.contains(project_text, "/") {
		toast("Can't open that link")
		return
	}

	project, ok := strconv.parse_i64(project_text)
	if ok {
		if _, err := db.project_get(project, tick_alloc()); err != nil {
			toast("That project isn't here")
			return
		}
	} else {
		decoded, decoded_ok := net.percent_decode(project_text, tick_alloc())
		if !decoded_ok {
			toast("Can't open that link")
			return
		}

		wanted_name := strings.to_lower(strings.trim_space(decoded), tick_alloc())
		projects, err := db.project_list(allocator = tick_alloc())
		if err != nil {
			toast("That project isn't here")
			return
		}

		found: i64
		for candidate in projects {
			if strings.to_lower(candidate.name, tick_alloc()) != wanted_name {
				continue
			}

			if found != 0 {
				toast("More than one project has that name")
				return
			}

			found = candidate.id
		}

		if found == 0 {
			toast("That project isn't here")
			return
		}

		project = found
	}

	frame_ids := make([dynamic]i64, tick_alloc())
	params := strings.split(query, "&", tick_alloc())
	for param in params {
		key, _, value := strings.partition(param, "=")
		if key != "frames" do continue

		id_texts := strings.split(value, ",", tick_alloc())
		for id_text in id_texts {
			id := strconv.parse_i64(id_text) or_continue
			append(&frame_ids, id)
		}
	}

	open_frames(project, 0, frame_ids[:])
}

// open_reference opens what a reference names; a layer opens its frame.
open_reference :: proc(reference: Reference) {
	reference := reference
	{
		context.allocator = tick_alloc()
		if reference_resolve(&reference) != "" {
			toast("That isn't here")
			return
		}
	}

	if _, err := db.project_get(reference.project, tick_alloc()); err != nil {
		toast("That project isn't here")
		return
	}

	frame_ids := make([dynamic]i64, tick_alloc())
	for item in reference.items {
		id := reference_item_frame(item) or_continue
		append(&frame_ids, id)
	}

	open_frames(reference.project, reference.page, frame_ids[:])
}

// open_frames opens project on the page of the first of frame_ids that is in it, or on page, and
// selects those on that page.
open_frames :: proc(project, page: i64, frame_ids: []i64) {
	page := page
	frame_keys := make([dynamic]string, tick_alloc())
	jump_ids := make([dynamic]i64, tick_alloc())
	for id in frame_ids {
		frame_project, frame_page := db.frame_place(id) or_continue

		on_other_page := len(frame_keys) > 0 && frame_page != page
		if frame_project != project || on_other_page {
			continue
		}

		page = frame_page
		append(&frame_keys, strings.clone(frame_key(id), tick_alloc()))
		append(&jump_ids, id)
	}

	project_open := app.screen == .Editor && app.project.id == project
	if !project_open {
		open_project(project, page)
	} else if page != 0 && app.page != page {
		open_page(page)
	}

	if len(frame_keys) == 0 do return

	nav_leave()
	select_only(..frame_keys[:])
	jump_to_frames(..jump_ids[:])
}

// Opens component's page, fits the view to it and selects node, one of its layers or its root.
go_to_component :: proc(component: i64, node: string) {
	node := strings.clone(node, tick_alloc())
	project, page, err := db.frame_place(component)
	if err != nil || project != app.project.id {
		toast("That component isn't here")
		return
	}

	nav_leave()
	if app.page != page do open_page(page)

	select_only(node)
	jump_to_frames(component)
}
