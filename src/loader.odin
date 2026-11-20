package designobo

import ar "arena"
import "base:runtime"
import "core:mem/virtual"
import "core:os"
import "core:sync"
import "core:thread"
import "db"
import d "design"
import "prof"
import r "render"

LOAD_THREADS_MAX :: 8
LOAD_REQUEST_MAX :: 512
LOAD_DONE_MAX :: 64
VIEWS_BACKLOG_MAX :: 128 << 20

Frame_Entry :: struct {
	id, rev:   i64,
	name, key: string,
	broken:    bool,
}

Frame_Index :: struct {
	arena:  virtual.Arena,
	refs:   int,
	hash:   i64,
	frames: []Frame_Entry,
	by_id:  map[i64]int,
	by_key: map[string][dynamic]int,
	names:  []string,
}

Parsed :: struct {
	arena:  virtual.Arena,
	gen:    u64,
	id:     i64,
	fonts:  i64,
	names:  i64,
	doc:    d.Document,
	deps:   [dynamic][2]i64,
	named:  bool,
	ok:     bool,
	view:   []u8,
	vdeps:  [][2]i64,
	vnames: i64,
}

Parse_Job :: struct {
	gen:     u64,
	id:      i64,
	fonts:   i64,
	index:   ^Frame_Index,
	no_view: bool,
}

Parse_Ctx :: struct {
	out:     ^Parsed,
	index:   ^Frame_Index,
	docs:    map[i64]d.Document,
	failed:  map[i64]bool,
	reading: map[i64]bool,
	lib:     d.Library,
}

View_Batch :: struct {
	arena: ^virtual.Arena,
	views: []db.View,
	cards: []db.Card_Row,
	bytes: int,
}

Loader :: struct {
	mu:         sync.Mutex,
	work:       sync.Cond,
	written:    sync.Cond,
	tried:      bool,
	on:         bool,
	stop:       bool,
	threads:    []^thread.Thread,
	writer:     ^thread.Thread,
	gen:        u64,
	fonts:      i64,
	index:      ^Frame_Index,
	pending:    [dynamic]i64,
	busy:       map[i64]bool,
	done:       [dynamic]^Parsed,
	batches:    [dynamic]View_Batch,
	backlog:    int,
	no_view:    map[i64]bool,
	rank:       map[i64]int,
	carded:     sync.Cond,
	cards:      [dynamic]Card_Job,
	cards_done: [dynamic]Card_Got,
	cards_busy: int,
}

load: Loader

loader_ready :: proc() -> bool {
	if load.tried do return load.on
	load.tried = true
	if !db.can_share() do return false

	context.allocator = runtime.heap_allocator()
	load.pending = make([dynamic]i64)
	load.busy = make(map[i64]bool)
	load.done = make([dynamic]^Parsed)
	load.batches = make([dynamic]View_Batch)
	load.no_view = make(map[i64]bool)
	load.rank = make(map[i64]int)
	load.cards = make([dynamic]Card_Job)
	load.cards_done = make([dynamic]Card_Got)
	load.gen = 1

	n := clamp(os.get_processor_core_count() - 2, 1, LOAD_THREADS_MAX)
	load.threads = make([]^thread.Thread, n)
	for &t in load.threads do t = thread.create_and_start(parse_worker)
	load.writer = thread.create_and_start(views_worker)
	load.on = true
	return true
}

loader_stop :: proc() {
	if !load.on do return
	sync.lock(&load.mu)
	load.stop = true
	sync.cond_broadcast(&load.work)
	sync.cond_broadcast(&load.written)
	sync.unlock(&load.mu)
	for t in load.threads do thread.join(t)
	thread.join(load.writer)
	load.on = false
}

loader_can_parse :: proc(f: ^Design) -> bool {
	if app.bare || f.sync || f.loaded || f.edited || f.read != .Unread do return false
	return app.shown[f.id] == "" && loader_ready()
}

loader_reset :: proc() {
	if !load.on do return
	sync.lock(&load.mu)
	load.gen += 1
	clear(&load.pending)
	clear(&load.busy)
	for p in load.done do parsed_free(p)
	clear(&load.done)
	index_release(load.index)
	load.index = nil
	clear(&load.no_view)
	clear(&load.rank)
	clear(&load.cards)
	for got in load.cards_done {
		delete(got.row.deps, runtime.heap_allocator())
		delete(got.row.card, runtime.heap_allocator())
	}
	clear(&load.cards_done)
	sync.unlock(&load.mu)
}

loader_pending :: proc() -> bool {
	if !load.on do return false
	sync.lock(&load.mu)
	defer sync.unlock(&load.mu)
	return(
		len(load.pending) > 0 ||
		len(load.busy) > 0 ||
		len(load.cards) > 0 ||
		len(load.cards_done) > 0 ||
		load.cards_busy > 0 \
	)
}

loader_request :: proc(p: ^Designs, ids: []i64) {
	if !load.on do return
	index: ^Frame_Index
	hash: i64
	if len(ids) > 0 {
		{
			prof.zone("names hash")
			hash = names_hash(p)
		}
		sync.lock(&load.mu)
		fresh := load.index != nil && load.index.hash == hash
		sync.unlock(&load.mu)
		if !fresh {
			prof.zone("index build")
			index = index_build(p, hash)
		}
	}

	{
		prof.zone("loader lock")
		sync.lock(&load.mu)
	}
	defer sync.unlock(&load.mu)
	if index != nil {
		index_release(load.index)
		load.index = index
	}
	load.fonts = fonts.hash
	clear(&load.pending)
	clear(&load.rank)
	for id, k in ids do load.rank[id] = k
	#reverse for id in ids do if id not_in load.busy do append(&load.pending, id)
	sync.cond_broadcast(&load.work)
}

@(private = "file")
loader_rank :: proc(id: i64) -> int {
	if k, ok := load.rank[id]; ok do return k
	return max(int)
}

@(private = "file")
parsed_weight :: proc(res: ^Parsed) -> int {
	if res.view != nil do return len(res.view) >> 10 + 1
	return len(res.doc.source) >> 10 + 1
}

loader_install :: proc(p: ^Designs) {
	if !load.on do return

	for {
		sync.lock(&load.mu)
		if len(load.done) == 0 || load.backlog > VIEWS_BACKLOG_MAX {
			sync.unlock(&load.mu)
			return
		}
		best := 0
		for res, k in load.done do if loader_rank(res.id) < loader_rank(load.done[best].id) do best = k
		res := load.done[best]
		if !r.sched_room(res.view != nil ? .View : .Install, parsed_weight(res)) {
			sync.unlock(&load.mu)
			return
		}
		ordered_remove(&load.done, best)
		delete_key(&load.busy, res.id)
		sync.cond_broadcast(&load.work)
		sync.unlock(&load.mu)

		r.sched_unit_begin(res.view != nil ? .View : .Install)
		install_parsed(p, res)
		r.sched_unit_end(parsed_weight(res))
		parsed_free(res)
	}
}

@(private = "file")
install_parsed :: proc(p: ^Designs, res: ^Parsed) {
	f := find_design(p, res.id)
	if f == nil || f.page != app.page do return
	key := frame_key(f.id)
	if !r.frame_is_stub(r.frame_slot(key)) do return

	if res.view != nil {
		if install_view(p, f, key, res) do return
		sync.lock(&load.mu)
		load.no_view[f.id] = true
		sync.unlock(&load.mu)
		return
	}

	current :=
		res.ok &&
		res.fonts == fonts.hash &&
		app.shown[f.id] == "" &&
		deps_current(p, res.deps[:]) &&
		!deps_edited(p, res.deps[:]) &&
		(!res.named || res.names == names_hash(p))
	if !current {
		f.sync = true
		return
	}

	root := frame_root(f, key)
	root.version = view_version(res.deps[:], res.fonts, res.named ? res.names : 0)
	i := r.put_frame(res.doc, root)
	frame_drawn(p, f, key, i, res.deps[:], res.named, true)
	r.frame_set_lazy(i, true)
	r.layout_one(i)
	sync.lock(&load.mu)
	delete_key(&load.no_view, f.id)
	sync.unlock(&load.mu)
}

@(private = "file")
install_view :: proc(p: ^Designs, f: ^Design, key: string, res: ^Parsed) -> bool {
	if res.fonts != fonts.hash || app.shown[f.id] != "" do return false
	if res.vnames != 0 && res.vnames != names_hash(p) do return false
	if !r.view_has_root(res.view) || !deps_current(p, res.vdeps) do return false
	root := frame_root(f, key)
	root.version = view_version(res.vdeps, res.fonts, res.vnames)
	if !r.frame_decode(res.view, root) do return false

	f.drawn = make([]i64, len(res.vdeps), design_alloc())
	for dep, k in res.vdeps do f.drawn[k] = dep[0]
	card_drawn(f, res.vdeps, res.fonts, res.vnames)
	i := r.frame_slot(key)
	r.frame_set_lazy(i, true)
	r.layout_one(i)
	return true
}

views_backlogged :: proc() -> bool {
	sync.lock(&load.mu)
	defer sync.unlock(&load.mu)
	return load.backlog > VIEWS_BACKLOG_MAX
}

views_send :: proc(batch: View_Batch) {
	sync.lock(&load.mu)
	defer sync.unlock(&load.mu)
	append(&load.batches, batch)
	load.backlog += batch.bytes
	sync.cond_broadcast(&load.written)
}

batch_free :: proc(batch: View_Batch) {
	ar.destroy(batch.arena)
	free(batch.arena, runtime.heap_allocator())
}

@(private = "file")
index_build :: proc(p: ^Designs, hash: i64) -> ^Frame_Index {
	index := new(Frame_Index, runtime.heap_allocator())
	context.allocator = virtual.arena_allocator(&index.arena)
	index.refs, index.hash = 1, hash
	index.frames = make([]Frame_Entry, len(p.frames))
	index.by_id = make(map[i64]int, len(p.frames))
	index.by_key = make(map[string][dynamic]int, len(p.frames))
	names := make([dynamic]string, 0, len(p.frames))

	for f, i in p.frames {
		e := Frame_Entry {
			id     = f.id,
			rev    = f.rev,
			name   = clone(f.name),
			key    = clone(design_key(p, f)),
			broken = f.read == .Broken,
		}
		index.frames[i] = e
		index.by_id[f.id] = i
		if e.key not_in index.by_key do index.by_key[e.key] = make([dynamic]int)
		append(&index.by_key[e.key], i)
		if !e.broken do append(&names, e.name)
	}

	index.names = names[:]
	return index
}

@(private = "file")
clone :: proc(s: string) -> string {
	out := make([]u8, len(s))
	copy(out, s)
	return string(out)
}

@(private = "file")
index_release :: proc(index: ^Frame_Index) {
	if index == nil do return
	index.refs -= 1
	if index.refs > 0 do return
	r.bury_call(proc(data: rawptr) {
			index := (^Frame_Index)(data)
			ar.destroy(&index.arena)
			free(index, runtime.heap_allocator())
		}, index)
}

@(private = "file")
parsed_free :: proc(p: ^Parsed) {
	r.bury_call(proc(data: rawptr) {
			p := (^Parsed)(data)
			ar.destroy(&p.arena)
			free(p, runtime.heap_allocator())
		}, p)
}

@(private = "file")
parse_worker :: proc() {
	prof.thread_label("parse")
	reader := db.open_reader()
	defer db.close()

	for {
		sync.lock(&load.mu)
		for !load.stop && len(load.cards) == 0 && (len(load.pending) == 0 || len(load.done) >= LOAD_DONE_MAX) {
			sync.cond_wait(&load.work, &load.mu)
		}
		if load.stop {
			sync.unlock(&load.mu)
			return
		}
		if len(load.cards) > 0 {
			cj := pop(&load.cards)
			load.cards_busy += 1
			sync.unlock(&load.mu)
			got := reader ? card_work(cj) : Card_Got{gen = cj.gen, row = {frame = cj.id}}
			sync.lock(&load.mu)
			load.cards_busy -= 1
			if got.gen == load.gen {
				append(&load.cards_done, got)
				sync.cond_broadcast(&load.carded)
			} else {
				delete(got.row.deps, runtime.heap_allocator())
				delete(got.row.card, runtime.heap_allocator())
			}
			sync.unlock(&load.mu)
			free_all(context.temp_allocator)
			continue
		}

		job := Parse_Job {
			gen   = load.gen,
			id    = pop(&load.pending),
			fonts = load.fonts,
			index = load.index,
		}
		job.no_view = job.id in load.no_view
		load.busy[job.id] = true
		if job.index != nil do job.index.refs += 1
		sync.unlock(&load.mu)

		res := parse_frame(job, reader && job.index != nil)

		sync.lock(&load.mu)
		index_release(job.index)
		if res.gen == load.gen {
			append(&load.done, res)
		} else {
			parsed_free(res)
		}
		sync.unlock(&load.mu)
		free_all(context.temp_allocator)
	}
}

@(private = "file")
parse_frame :: proc(job: Parse_Job, can_read: bool) -> ^Parsed {
	out := new(Parsed, runtime.heap_allocator())
	out.gen, out.id, out.fonts = job.gen, job.id, job.fonts
	if !can_read do return out

	mem := virtual.arena_allocator(&out.arena)
	context.allocator = mem
	context.temp_allocator = mem
	if !job.no_view && read_view(out, job) do return out
	out.names = job.index.hash
	out.deps = make([dynamic][2]i64)

	ctx := new(Parse_Ctx)
	ctx.out, ctx.index = out, job.index
	ctx.docs = make(map[i64]d.Document)
	ctx.failed = make(map[i64]bool)
	ctx.reading = make(map[i64]bool)
	ctx.lib = d.Library {
		data      = ctx,
		component = lib_component,
		named     = lib_named,
		names     = lib_names,
	}

	db.read_begin()
	defer db.read_end()

	ctx.reading[job.id] = true
	src, ok := parse_stored(ctx, job.id)
	delete_key(&ctx.reading, job.id)
	if !ok do return out

	ctx.docs[job.id] = src
	out.doc = d.expand_state(src, "", &ctx.lib)
	out.doc.lib = nil
	out.ok = true
	return out
}

@(private = "file")
read_view :: proc(out: ^Parsed, job: Parse_Job) -> bool {
	v, ok := db.get_view(job.id, context.allocator)
	defer db.view_done()
	if !ok || v.version != r.VIEW_VERSION || v.fonts != job.fonts || len(v.bytes) == 0 do return false
	out.view = make([]u8, len(v.bytes))
	copy(out.view, v.bytes)
	out.vdeps = v.deps
	out.vnames = v.names
	out.ok = true
	return true
}

@(private = "file")
parse_stored :: proc(ctx: ^Parse_Ctx, id: i64) -> (d.Document, bool) {
	row, found := db.frame_stored(id)
	if !found {
		dep_add(ctx, id, -1)
		return {}, false
	}

	dep_add(ctx, id, row.rev)
	stored := d.Stored_Frame {
		html    = row.html,
		next_id = row.next_id,
		states  = db.frame_states(id),
		changes = transmute([dynamic]d.Change_Row)db.frame_state_changes(id),
	}
	doc, err := d.load_stored(stored, &ctx.lib)
	if err != "" do return {}, false
	doc.root.name = row.name
	return doc, true
}

@(private = "file")
dep_add :: proc(ctx: ^Parse_Ctx, id, rev: i64) {
	for dep in ctx.out.deps do if dep[0] == id do return
	append(&ctx.out.deps, [2]i64{id, rev})
}

@(private = "file")
lib_component :: proc(data: rawptr, file: i64) -> (d.Component, bool) {
	ctx := (^Parse_Ctx)(data)
	k, known := ctx.index.by_id[file]
	if !known {
		dep_add(ctx, file, -1)
		return {}, false
	}

	name := ctx.index.frames[k].name
	if doc, ok := ctx.docs[file]; ok do return d.Component{file = file, name = name, doc = doc}, true
	if ctx.failed[file] || ctx.reading[file] {
		dep_add(ctx, file, ctx.index.frames[k].rev)
		return {}, false
	}

	ctx.reading[file] = true
	doc, ok := parse_stored(ctx, file)
	delete_key(&ctx.reading, file)
	if !ok {
		ctx.failed[file] = true
		return {}, false
	}

	ctx.docs[file] = doc
	return d.Component{file = file, name = name, doc = doc}, true
}

@(private = "file")
lib_named :: proc(data: rawptr, key: string) -> []i64 {
	ctx := (^Parse_Ctx)(data)
	ctx.out.named = true
	found, ok := ctx.index.by_key[key]
	if !ok do return nil

	out := make([dynamic]i64, 0, len(found))
	for k in found {
		e := ctx.index.frames[k]
		dep_add(ctx, e.id, e.rev)
		if !e.broken do append(&out, e.id)
	}
	return out[:]
}

@(private = "file")
lib_names :: proc(data: rawptr) -> []string {
	return (^Parse_Ctx)(data).index.names
}

@(private = "file")
views_worker :: proc() {
	prof.thread_label("views")
	defer db.close()

	for {
		sync.lock(&load.mu)
		for !load.stop && len(load.batches) == 0 do sync.cond_wait(&load.written, &load.mu)
		if len(load.batches) == 0 {
			sync.unlock(&load.mu)
			return
		}
		batch := load.batches[0]
		ordered_remove(&load.batches, 0)
		sync.unlock(&load.mu)

		db.put_views(batch.views, batch.cards)
		bytes := batch.bytes
		batch_free(batch)

		sync.lock(&load.mu)
		load.backlog -= bytes
		sync.unlock(&load.mu)
		free_all(context.temp_allocator)
	}
}
