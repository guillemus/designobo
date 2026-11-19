package designobo

import "base:runtime"
import "core:math"
import "core:mem/virtual"
import "core:slice"
import "core:sync"
import "core:time"
import "db"
import d "design"
import r "render"

Card :: struct {
	geo:   r.Card_Geo,
	view:  bool,
	fonts: i64,
	names: i64,
	rev:   i64,
	deps:  [][2]i64,
	ok:    bool,
}

Card_Src :: struct {
	fonts: i64,
	names: i64,
	deps:  [][2]i64,
	ok:    bool,
}

Card_Job :: struct {
	gen:   u64,
	id:    i64,
	rev:   i64,
	fonts: i64,
	html:  bool,
}

Card_Got :: struct {
	gen: u64,
	row: db.Card_Row,
	ok:  bool,
}

FRAME_HEAD :: 4096

views_mem :: proc() -> runtime.Allocator {
	if app.views_arena == nil do app.views_arena = new(virtual.Arena, runtime.heap_allocator())
	va := virtual.arena_allocator(app.views_arena)
	if app.views_out == nil {
		app.views_out = make([dynamic]db.View, va)
		app.views_of = make([dynamic]View_Of, va)
		app.cards_out = make([dynamic]db.Card_Row, va)
	}
	return va
}

card_drawn :: proc(f: ^Design, deps: [][2]i64, fonts, names: i64) {
	f.card_src = {fonts, names, slice.clone(deps, design_alloc()), true}
}

card_forget :: proc(f: ^Design) {
	f.card_src = {}
}

card_version :: proc(p: ^Designs, f: ^Design) -> (u64, bool) {
	c := &f.card
	if !c.ok || f.edited do return 0, false
	if !c.view do return 0, c.rev == f.rev
	if c.fonts != fonts.hash || c.names != 0 && c.names != names_hash(p) do return 0, false
	if !deps_current(p, c.deps) || deps_edited(p, c.deps) do return 0, false
	return view_version(c.deps, c.fonts, c.names), true
}

card_set :: proc(f: ^Design, row: db.Card_Row) -> bool {
	geo, ok := r.card_read(row.card)
	if !ok do return false
	view := row.version != 0
	if view && row.version != r.VIEW_VERSION do return false
	f.card = {
		geo   = geo,
		view  = view,
		fonts = row.fonts,
		names = row.names,
		rev   = row.rev,
		deps  = slice.clone(row.deps, design_alloc()),
		ok    = true,
	}
	return true
}

card_place :: proc(p: ^Designs, f: ^Design, root: r.Frame_Root) -> bool {
	version, ok := card_version(p, f)
	if !ok do return false
	root := root
	root.version = version
	if !r.put_card_geo(f.card.geo, root) do return false
	if f.card.view {
		f.drawn = make([]i64, len(f.card.deps), design_alloc())
		for dep, k in f.card.deps do f.drawn[k] = dep[0]
	}
	return true
}

cards_load :: proc(p: ^Designs) {
	if p == nil || app.bare || !loader_ready() do return
	ids := make([]i64, len(p.frames), frame_alloc())
	for f, k in p.frames do ids[k] = f.id
	for row in db.get_cards(ids, frame_alloc()) {
		if f := find_design(p, row.frame); f != nil do card_set(f, row)
	}
}

cards_snapshot :: proc() {
	if app.designs == nil || app.bare do return
	for f in app.frames {
		if !f.card_src.ok || f.edited do continue
		src := f.card_src
		if f.card.ok && f.card.view && f.card.fonts == src.fonts && f.card.names == src.names && raw_data(f.card.deps) == raw_data(src.deps) && len(f.card.deps) == len(src.deps) do continue
		i := r.frame_slot(frame_key(f.id))
		geo, version, ok := r.card_of_frame(i)
		if !ok || version != view_version(src.deps, src.fonts, src.names) do continue
		f.card = {
			geo   = geo,
			view  = true,
			fonts = src.fonts,
			names = src.names,
			deps  = src.deps,
			ok    = true,
		}
	}
}

cards_request :: proc(p: ^Designs) {
	if p == nil || app.bare || !loader_ready() do return
	cx, cy := view_centre()
	near := make([dynamic]^Design, frame_alloc())
	far := make([dynamic]^Design, frame_alloc())
	hold_names(p, true)
	defer hold_names(p, false)
	for f in p.frames {
		if f.card_wait || f.edited || f.sync do continue
		here := f.page == app.page
		if !here && p.far_done do continue
		if here && r.frame_slot(frame_key(f.id)) >= 0 do continue
		if _, ok := card_version(p, f); ok do continue
		if here do append(&near, f)
		else do append(&far, f)
	}
	p.far_done = true
	Ranked :: struct {
		f: ^Design,
		d: f64,
	}
	ranked := make([]Ranked, len(near), frame_alloc())
	for f, k in near do ranked[k] = {f, math.hypot(f.x - cx, f.y - cy)}
	slice.sort_by(ranked, proc(a, b: Ranked) -> bool {return a.d < b.d})

	sync.lock(&load.mu)
	defer sync.unlock(&load.mu)
	#reverse for f in far do card_push(f)
	#reverse for x in ranked do card_push(x.f)
	sync.cond_broadcast(&load.work)
}

@(private = "file")
card_push :: proc(f: ^Design) {
	append(
		&load.cards,
		Card_Job{gen = load.gen, id = f.id, rev = f.rev, fonts = fonts.hash, html = f.card.ok && f.card.view},
	)
	f.card_wait = true
}

CARDS_WAIT_MS :: 3.0
CARDS_REVISIT_MS :: 0.5

cards_wait :: proc(p: ^Designs, ms: f64) -> bool {
	if p == nil || app.bare || !loader_ready() do return true
	waiting := 0
	sync.lock(&load.mu)
	for f in app.frames {
		if !f.card_wait {
			if f.edited || f.sync || app.shown[f.id] != "" do continue
			if _, ok := card_version(p, f); ok do continue
		}
		card_push(f)
		waiting += 1
	}
	sync.cond_broadcast(&load.work)
	sync.unlock(&load.mu)

	until := r.real_ms() + ms
	for waiting > 0 {
		left := until - r.real_ms()
		if left <= 0 do return false
		sync.lock(&load.mu)
		if len(load.cards_done) == 0 && load.on do sync.cond_wait_with_timeout(&load.carded, &load.mu, time.Duration(left * f64(time.Millisecond)))
		got := load.cards_done
		load.cards_done = make([dynamic]Card_Got, runtime.heap_allocator())
		sync.unlock(&load.mu)
		for g in got {
			card_arrived(p, g, false)
			delete(g.row.deps, runtime.heap_allocator())
			delete(g.row.card, runtime.heap_allocator())
		}
		delete(got)
		if !load.on do return true
		waiting = 0
		for f in app.frames do if f.card_wait do waiting += 1
	}
	return true
}

view_centre :: proc() -> (f64, f64) {
	c := canvas_rect()
	z := r.st.cam.zoom > 0 ? f64(r.st.cam.zoom) : 1
	return r.st.cam.x + f64(c.x + c.w / 2) / z, r.st.cam.y + f64(c.y + c.h / 2) / z
}

cards_install :: proc(p: ^Designs) {
	if !load.on do return
	sync.lock(&load.mu)
	if len(load.cards_done) == 0 {
		sync.unlock(&load.mu)
		return
	}
	got := load.cards_done
	load.cards_done = make([dynamic]Card_Got, runtime.heap_allocator())
	sync.unlock(&load.mu)
	defer delete(got)

	k := 0
	for ; k < len(got) && r.sched_room(.Card); k += 1 {
		r.sched_unit_begin(.Card)
		card_arrived(p, got[k], true)
		r.sched_unit_end()
		delete(got[k].row.deps, runtime.heap_allocator())
		delete(got[k].row.card, runtime.heap_allocator())
	}
	if k == len(got) do return
	sync.lock(&load.mu)
	rest := load.cards_done
	load.cards_done = make([dynamic]Card_Got, 0, len(got) - k + len(rest), runtime.heap_allocator())
	append(&load.cards_done, ..got[k:])
	append(&load.cards_done, ..rest[:])
	delete(rest)
	sync.unlock(&load.mu)
}

@(private = "file")
card_arrived :: proc(p: ^Designs, got: Card_Got, place: bool) {
	f := find_design(p, got.row.frame)
	if f == nil || got.gen != load.gen do return
	f.card_wait = false
	placed := !place || r.frame_slot(frame_key(f.id)) >= 0
	if !got.ok {
		if f.page == app.page && !placed do draw_frame(f)
		return
	}
	if !card_set(f, got.row) do return
	if _, ok := card_version(p, f); !ok {
		if f.card.view {
			sync.lock(&load.mu)
			card_push(f)
			sync.cond_broadcast(&load.work)
			sync.unlock(&load.mu)
		} else if f.page == app.page && !placed {
			draw_frame(f)
		}
		return
	}

	va := views_mem()
	row := got.row
	row.deps = slice.clone(row.deps, va)
	row.card = slice.clone(row.card, va)
	append(&app.cards_out, row)
	if f.page == app.page && !placed do card_place(p, f, frame_root(f, frame_key(f.id)))
}

card_work :: proc(job: Card_Job) -> Card_Got {
	heap := runtime.heap_allocator()
	context.allocator = context.temp_allocator
	out := Card_Got {
		gen = job.gen,
		row = {frame = job.id},
	}
	if !job.html {
		if v, ok := db.get_view_head(job.id, r.VIEW_HEAD, context.temp_allocator);
		   ok && v.version == r.VIEW_VERSION && v.fonts == job.fonts {
			if g, ok := r.card_from_view(v.bytes); ok {
				out.row.version = r.VIEW_VERSION
				out.row.fonts = v.fonts
				out.row.names = v.names
				out.row.deps = slice.clone(v.deps, heap)
				out.row.card = r.card_bytes(g, heap)
				out.ok = true
				return out
			}
		}
	}
	head := db.frame_head(job.id, FRAME_HEAD, context.temp_allocator)
	if head == "" do return out
	w, h, background := d.frame_card(head)
	fill := r.Color{255, 255, 255, 255}
	if c, ok := r.parse_color(background); ok && background != "" do fill = c
	out.row.rev = job.rev
	out.row.card = r.card_bytes(r.card_from_html(f32(w), f32(h), fill), heap)
	out.ok = true
	return out
}
