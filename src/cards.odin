package designobo

import "app:db"
import "app:design"
import "app:render"
import "base:runtime"
import "core:math"
import "core:slice"
import "core:sync"
import "core:time"
import "libs:dui"

Card :: struct {
	geometry: render.Card_Geometry,
	drawn:    bool, // of the frame as drawn, not of its HTML's first tag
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
}

Card_Got :: struct {
	generation: u64,
	id:         i64,
	rev:        i64,
	geometry:   render.Card_Geometry,
	ok:         bool,
}

FRAME_HEAD :: 4096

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

	if !card.drawn {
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

	return drawn_version(card.deps, card.fonts, card.names), true
}

card_place :: proc(designs: ^Designs, frame: ^Design, root: render.Frame_Root) -> bool {
	version := card_version(designs, frame) or_return

	root := root
	root.version = version
	if !render.put_card_geometry(frame.card.geometry, root) {
		return false
	}

	if frame.card.drawn {
		drawn_from(frame, frame.card.deps, frame.card.names)
	}

	return true
}

cards_snapshot :: proc() {
	render.main_only()

	if app.designs == nil do return

	for frame in app.frames {
		if !frame.card_src.ok || frame.edited {
			continue
		}

		card := &frame.card
		card_src := frame.card_src
		same_deps :=
			raw_data(card.deps) == raw_data(card_src.deps) && len(card.deps) == len(card_src.deps)
		same_source := card.fonts == card_src.fonts && card.names == card_src.names && same_deps
		card_is_current := card.ok && card.drawn && same_source
		if card_is_current do continue

		slot := render.frame_slot(frame_key(frame.id))
		geometry, version, ok := render.card_of_frame(slot)
		if !ok || version != drawn_version(card_src.deps, card_src.fonts, card_src.names) {
			continue
		}

		frame.card = Card {
			geometry = geometry,
			drawn    = true,
			fonts    = card_src.fonts,
			names    = card_src.names,
			deps     = card_src.deps,
			ok       = true,
		}
	}
}

// cards_request asks for the cards missing on the open page and, once, on the others too unless
// near_only.
cards_request :: proc(designs: ^Designs, near_only := false) {
	render.main_only()

	if designs == nil || !loader_ready() {
		return
	}

	centre_x, centre_y := view_centre()
	near := make([dynamic]^Design, tick_alloc())
	far := make([dynamic]^Design, tick_alloc())

	for frame in designs.frames {
		if frame.card_wait || frame.edited || frame.load_in_place {
			continue
		}

		on_open_page := frame.page == app.page
		if !on_open_page && (near_only || designs.far_cards_requested) {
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

	if !near_only do designs.far_cards_requested = true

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
	job := Card_Job {
		generation = loader.generation,
		id         = frame.id,
		rev        = frame.rev,
	}
	append(&loader.cards, job)

	frame.card_wait = true
}

CARDS_WAIT_MS :: 3.0
CARDS_REVISIT_MS :: 0.5

cards_wait :: proc(designs: ^Designs, timeout_ms: f64) -> bool {
	render.main_only()

	if designs == nil || !loader_ready() {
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
		if time_left <= 0 do return false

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
		}
		delete(arrived)

		if !loader.running do return true

		waiting = 0
		for frame in app.frames {
			if frame.card_wait do waiting += 1
		}
	}

	return true
}

view_centre :: proc() -> (f64, f64) {
	canvas := canvas_rect()
	camera := render.state.camera

	zoom: f64 = 1
	if camera.zoom > 0 do zoom = f64(camera.zoom)

	centre_x := camera.x + f64(canvas.x + canvas.w / 2) / zoom
	centre_y := camera.y + f64(canvas.y + canvas.h / 2) / zoom
	return centre_x, centre_y
}

cards_install :: proc(designs: ^Designs) {
	if !loader.running do return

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
	}

	if installed == len(arrived) do return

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
	frame := find_design(designs, got.id)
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

	frame.card = Card {
		geometry = got.geometry,
		rev      = got.rev,
		ok       = true,
	}
	if placed do return

	if _, ok := card_version(designs, frame); !ok {
		if frame.page == app.page do draw_frame(frame)
		return
	}

	if frame.page == app.page {
		root := frame_root(frame, frame_key(frame.id))
		card_place(designs, frame, root)
	}
}

card_work :: proc(job: Card_Job) -> Card_Got {
	result := Card_Got {
		generation = job.generation,
		id         = job.id,
		rev        = job.rev,
	}

	context.allocator = context.temp_allocator
	head, head_err := db.frame_head(job.id, FRAME_HEAD, context.temp_allocator)
	if head_err != nil || head == "" do return result

	width, height, background := design.frame_card(head)
	fill := render.Color{255, 255, 255, 255}
	background_color, color_ok := render.parse_color(background)
	if color_ok && background != "" do fill = background_color

	result.geometry = render.card_from_html(f32(width), f32(height), fill)
	result.ok = render.card_geometry_ok(result.geometry)
	return result
}

tints_apply :: proc() {
	tints := render.take_tints(tick_alloc())
	if len(tints) == 0 || app.designs == nil {
		return
	}

	designs := app.designs

	for tint in tints {
		frame := find_design(designs, key_frame(tint.key))
		if frame == nil || !frame.card.ok || !frame.card.drawn {
			continue
		}

		version, ok := card_version(designs, frame)
		if !ok || version != tint.version || frame.card.geometry.tint == tint.color {
			continue
		}

		frame.card.geometry.tint = tint.color
	}
}
