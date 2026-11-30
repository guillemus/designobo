package designobo

import "app:db"
import "app:design"
import "app:render"
import "base:runtime"
import "core:math"
import "core:mem/virtual"
import "core:slice"
import "core:sync"
import "core:time"
import "libs:dui"

Card :: struct {
	geometry: render.Card_Geometry,
	has_view: bool,
	fonts:    i64,
	names:    i64,
	rev:      i64,
	deps:     [][2]i64,
	ok:       bool,
}

Card_Src :: struct {
	fonts: i64,
	names: i64,
	deps:  [][2]i64,
	ok:    bool,
}

Card_Job :: struct {
	generation: u64,
	id:         i64,
	rev:        i64,
	fonts:      i64,
	html:       bool,
}

Card_Got :: struct {
	generation: u64,
	row:        db.Card_Row,
	ok:         bool,
}

FRAME_HEAD :: 4096

views_mem :: proc() -> runtime.Allocator {
	if app.views_arena == nil {
		app.views_arena = new(virtual.Arena, runtime.heap_allocator())
	}

	views_alloc := virtual.arena_allocator(app.views_arena)
	if app.pending_views == nil {
		app.pending_views = make([dynamic]db.View, views_alloc)
		app.pending_view_frames = make([dynamic]View_Of, views_alloc)
		app.pending_cards = make([dynamic]db.Card_Row, views_alloc)
	}

	return views_alloc
}

card_drawn :: proc(frame: ^Design, deps: [][2]i64, drawn_fonts, drawn_names: i64) {
	frame.card_src = Card_Src {
		fonts = drawn_fonts,
		names = drawn_names,
		deps  = slice.clone(deps, design_alloc()),
		ok    = true,
	}
}

card_forget :: proc(frame: ^Design) {
	frame.card_src = {}
}

card_version :: proc(designs: ^Designs, frame: ^Design) -> (u64, bool) {
	card := &frame.card
	if !card.ok || frame.edited {
		return 0, false
	}

	if !card.has_view {
		return 0, card.rev == frame.rev
	}

	if card.fonts != fonts.hash {
		return 0, false
	}

	if card.names != 0 && card.names != names_hash(designs) {
		return 0, false
	}

	if !deps_current(designs, card.deps) || deps_edited(designs, card.deps) {
		return 0, false
	}

	return view_version(card.deps, card.fonts, card.names), true
}

card_set :: proc(frame: ^Design, row: db.Card_Row) -> bool {
	geometry := render.card_read(row.card) or_return

	has_view := row.version != 0
	if has_view && row.version != render.VIEW_VERSION {
		return false
	}

	frame.card = Card {
		geometry = geometry,
		has_view = has_view,
		fonts    = row.fonts,
		names    = row.names,
		rev      = row.rev,
		deps     = slice.clone(row.deps, design_alloc()),
		ok       = true,
	}

	return true
}

card_place :: proc(designs: ^Designs, frame: ^Design, root: render.Frame_Root) -> bool {
	version := card_version(designs, frame) or_return

	root := root
	root.version = version
	if !render.put_card_geometry(frame.card.geometry, root) {
		return false
	}

	if frame.card.has_view {
		frame.drawn_deps = make([]i64, len(frame.card.deps), design_alloc())
		for dep, i in frame.card.deps {
			frame.drawn_deps[i] = dep[0]
		}
	}

	return true
}

cards_load :: proc(designs: ^Designs) {
	if designs == nil || app.bare || !loader_ready() {
		return
	}

	frame_ids := make([]i64, len(designs.frames), tick_alloc())
	for frame, i in designs.frames {
		frame_ids[i] = frame.id
	}

	rows := db.get_cards(frame_ids, tick_alloc())
	for row in rows {
		if frame := find_design(designs, row.frame); frame != nil {
			card_set(frame, row)
		}
	}
}

cards_snapshot :: proc() {
	if app.designs == nil || app.bare {
		return
	}

	for frame in app.frames {
		if !frame.card_src.ok || frame.edited {
			continue
		}

		card := &frame.card
		card_src := frame.card_src
		same_deps :=
			raw_data(card.deps) == raw_data(card_src.deps) && len(card.deps) == len(card_src.deps)
		same_source := card.fonts == card_src.fonts && card.names == card_src.names && same_deps
		card_is_current := card.ok && card.has_view && same_source
		if card_is_current {
			continue
		}

		slot := render.frame_slot(frame_key(frame.id))
		geometry, version, ok := render.card_of_frame(slot)
		if !ok || version != view_version(card_src.deps, card_src.fonts, card_src.names) {
			continue
		}

		frame.card = Card {
			geometry = geometry,
			has_view = true,
			fonts    = card_src.fonts,
			names    = card_src.names,
			deps     = card_src.deps,
			ok       = true,
		}
	}
}

cards_request :: proc(designs: ^Designs) {
	if designs == nil || app.bare || !loader_ready() {
		return
	}

	centre_x, centre_y := view_centre()
	near := make([dynamic]^Design, tick_alloc())
	far := make([dynamic]^Design, tick_alloc())
	hold_names(designs, true)
	defer hold_names(designs, false)

	for frame in designs.frames {
		if frame.card_wait || frame.edited || frame.load_in_place {
			continue
		}

		on_open_page := frame.page == app.page
		if !on_open_page && designs.far_cards_requested {
			continue
		}
		if on_open_page && render.frame_slot(frame_key(frame.id)) >= 0 {
			continue
		}
		if _, ok := card_version(designs, frame); ok {
			continue
		}

		if on_open_page {
			append(&near, frame)
		} else {
			append(&far, frame)
		}
	}

	designs.far_cards_requested = true

	Ranked :: struct {
		frame:    ^Design,
		distance: f64,
	}

	ranked := make([]Ranked, len(near), tick_alloc())
	for frame, i in near {
		distance := math.hypot(frame.x - centre_x, frame.y - centre_y)
		ranked[i] = Ranked {
			frame    = frame,
			distance = distance,
		}
	}

	closer_first :: proc(a, b: Ranked) -> bool {
		return a.distance < b.distance
	}
	slice.sort_by(ranked, closer_first)

	sync.lock(&loader.mutex)
	defer sync.unlock(&loader.mutex)

	#reverse for frame in far {
		card_push(frame)
	}
	#reverse for ranked_frame in ranked {
		card_push(ranked_frame.frame)
	}
	sync.cond_broadcast(&loader.work)
}

@(private = "file")
card_push :: proc(frame: ^Design) {
	with_html := frame.card.ok && frame.card.has_view
	job := Card_Job {
		generation = loader.generation,
		id         = frame.id,
		rev        = frame.rev,
		fonts      = fonts.hash,
		html       = with_html,
	}
	append(&loader.cards, job)

	frame.card_wait = true
}

CARDS_WAIT_MS :: 3.0
CARDS_REVISIT_MS :: 0.5

cards_wait :: proc(designs: ^Designs, timeout_ms: f64) -> bool {
	if designs == nil || app.bare || !loader_ready() {
		return true
	}

	waiting := 0
	sync.lock(&loader.mutex)
	for frame in app.frames {
		if !frame.card_wait {
			if frame.edited || frame.load_in_place {
				continue
			}
			if _, ok := card_version(designs, frame); ok {
				continue
			}
		}

		card_push(frame)
		waiting += 1
	}
	sync.cond_broadcast(&loader.work)
	sync.unlock(&loader.mutex)

	deadline := render.real_ms() + timeout_ms
	for waiting > 0 {
		time_left := deadline - render.real_ms()
		if time_left <= 0 {
			return false
		}

		sync.lock(&loader.mutex)
		if len(loader.cards_done) == 0 && loader.running {
			timeout := time.Duration(time_left * f64(time.Millisecond))
			sync.cond_wait_with_timeout(&loader.carded, &loader.mutex, timeout)
		}
		arrived := loader.cards_done
		loader.cards_done = make([dynamic]Card_Got, runtime.heap_allocator())
		sync.unlock(&loader.mutex)

		for got in arrived {
			card_arrived(designs, got, false)
			delete(got.row.deps, runtime.heap_allocator())
			delete(got.row.card, runtime.heap_allocator())
		}
		delete(arrived)

		if !loader.running {
			return true
		}

		waiting = 0
		for frame in app.frames {
			if frame.card_wait {
				waiting += 1
			}
		}
	}

	return true
}

view_centre :: proc() -> (f64, f64) {
	canvas := canvas_rect()
	camera := render.state.camera

	zoom: f64 = 1
	if camera.zoom > 0 {
		zoom = f64(camera.zoom)
	}

	centre_x := camera.x + f64(canvas.x + canvas.w / 2) / zoom
	centre_y := camera.y + f64(canvas.y + canvas.h / 2) / zoom
	return centre_x, centre_y
}

cards_install :: proc(designs: ^Designs) {
	if !loader.running {
		return
	}

	sync.lock(&loader.mutex)
	if len(loader.cards_done) == 0 {
		sync.unlock(&loader.mutex)
		return
	}
	arrived := loader.cards_done
	loader.cards_done = make([dynamic]Card_Got, runtime.heap_allocator())
	sync.unlock(&loader.mutex)
	defer delete(arrived)
	defer order_scene()

	installed := 0
	for ; installed < len(arrived) && dui.sched_room(render.sched, render.unit_card);
	    installed += 1 {
		got := arrived[installed]
		dui.sched_unit_begin(render.sched, render.unit_card)
		card_arrived(designs, got, true)
		dui.sched_unit_end(render.sched)
		delete(got.row.deps, runtime.heap_allocator())
		delete(got.row.card, runtime.heap_allocator())
	}

	if installed == len(arrived) {
		return
	}

	sync.lock(&loader.mutex)
	arrived_since := loader.cards_done
	left_count := len(arrived) - installed + len(arrived_since)
	loader.cards_done = make([dynamic]Card_Got, 0, left_count, runtime.heap_allocator())
	append(&loader.cards_done, ..arrived[installed:])
	append(&loader.cards_done, ..arrived_since[:])
	delete(arrived_since)
	sync.unlock(&loader.mutex)
}

@(private = "file")
card_arrived :: proc(designs: ^Designs, got: Card_Got, should_place: bool) {
	frame := find_design(designs, got.row.frame)
	if frame == nil || got.generation != loader.generation {
		return
	}

	frame.card_wait = false
	placed := !should_place || render.frame_slot(frame_key(frame.id)) >= 0

	if !got.ok {
		if frame.page == app.page && !placed {
			draw_frame(frame)
		}
		return
	}

	if !card_set(frame, got.row) {
		return
	}

	if _, ok := card_version(designs, frame); !ok {
		if frame.card.has_view {
			sync.lock(&loader.mutex)
			card_push(frame)
			sync.cond_broadcast(&loader.work)
			sync.unlock(&loader.mutex)
		} else if frame.page == app.page && !placed {
			draw_frame(frame)
		}
		return
	}

	views_alloc := views_mem()
	row := got.row
	row.deps = slice.clone(row.deps, views_alloc)
	row.card = slice.clone(row.card, views_alloc)
	append(&app.pending_cards, row)

	if frame.page == app.page && !placed {
		root := frame_root(frame, frame_key(frame.id))
		card_place(designs, frame, root)
	}
}

card_work :: proc(job: Card_Job) -> Card_Got {
	heap := runtime.heap_allocator()
	context.allocator = context.temp_allocator

	result := Card_Got {
		generation = job.generation,
		row = {frame = job.id},
	}

	if !job.html {
		view, view_ok := db.get_view_head(job.id, render.VIEW_CARD, context.temp_allocator)
		view_matches := view_ok && view.version == render.VIEW_VERSION && view.fonts == job.fonts
		if view_matches {
			if geometry, ok := render.card_from_view(view.bytes); ok {
				result.row.version = render.VIEW_VERSION
				result.row.fonts = view.fonts
				result.row.names = view.names
				result.row.deps = slice.clone(view.deps, heap)
				result.row.card = render.card_bytes(geometry, heap)
				result.ok = true
				return result
			}
		}
	}

	head := db.frame_head(job.id, FRAME_HEAD, context.temp_allocator)
	if head == "" {
		return result
	}

	width, height, background := design.frame_card(head)
	fill := render.Color{255, 255, 255, 255}
	background_color, color_ok := render.parse_color(background)
	if color_ok && background != "" {
		fill = background_color
	}

	card_geometry := render.card_from_html(f32(width), f32(height), fill)
	result.row.rev = job.rev
	result.row.card = render.card_bytes(card_geometry, heap)
	result.ok = true

	return result
}

tints_apply :: proc() {
	tints := render.take_tints(tick_alloc())
	if len(tints) == 0 || app.designs == nil || app.bare {
		return
	}

	designs := app.designs
	hold_names(designs, true)
	defer hold_names(designs, false)

	for tint in tints {
		frame := find_design(designs, key_frame(tint.key))
		if frame == nil || !frame.card.ok || !frame.card.has_view {
			continue
		}

		version, ok := card_version(designs, frame)
		if !ok || version != tint.version || frame.card.geometry.tint == tint.color {
			continue
		}

		frame.card.geometry.tint = tint.color

		views_alloc := views_mem()
		row := db.Card_Row {
			frame   = frame.id,
			version = render.VIEW_VERSION,
			fonts   = frame.card.fonts,
			names   = frame.card.names,
			deps    = slice.clone(frame.card.deps, views_alloc),
			rev     = frame.card.rev,
			card    = render.card_bytes(frame.card.geometry, views_alloc),
		}
		append(&app.pending_cards, row)
	}
}
