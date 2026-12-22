package designobo

import "app:applog"
import "app:arena"
import "app:db"
import "app:design"
import "app:prof"
import "app:render"
import "base:runtime"
import "core:log"
import "core:mem/virtual"
import "core:os"
import "core:slice"
import "core:sync"
import "core:thread"
import "libs:dui"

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
	arena:     virtual.Arena,
	ref_count: int,
	hash:      i64,
	frames:    []Frame_Entry,
	by_id:     map[i64]int,
	by_key:    map[string][dynamic]int,
	names:     []string,
	theme:     ^design.Theme,
	theme_rev: i64,
}

Parsed :: struct {
	arena:       virtual.Arena,
	generation:  u64,
	id:          i64,
	fonts:       i64,
	names:       i64,
	doc:         design.Document,
	deps:        [dynamic][2]i64,
	named:       bool,
	ok:          bool,
	view:        []u8,
	view_deps:   [][2]i64,
	view_names:  i64,
	view_decode: render.View_Decode,
}

Parse_Job :: struct {
	generation: u64,
	id:         i64,
	fonts:      i64,
	index:      ^Frame_Index,
	no_view:    bool,
}

Parse_Ctx :: struct {
	parsed:  ^Parsed,
	index:   ^Frame_Index,
	docs:    map[i64]design.Document,
	failed:  map[i64]bool,
	reading: map[i64]bool,
	library: design.Library,
}

View_Batch :: struct {
	arena: ^virtual.Arena,
	views: []db.View,
	cards: []db.Card_Row,
	bytes: int,
}

Loader :: struct {
	mutex:      sync.Mutex,
	work:       sync.Cond,
	written:    sync.Cond,
	tried:      bool,
	running:    bool,
	stop:       bool,
	threads:    []^thread.Thread,
	writer:     ^thread.Thread,
	generation: u64,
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

loader: Loader

loader_ready :: proc() -> bool {
	if loader.tried do return loader.running

	loader.tried = true
	if !db.can_share() do return false

	context.allocator = runtime.heap_allocator()
	loader.pending = make([dynamic]i64)
	loader.busy = make(map[i64]bool)
	loader.done = make([dynamic]^Parsed)
	loader.batches = make([dynamic]View_Batch)
	loader.no_view = make(map[i64]bool)
	loader.rank = make(map[i64]int)
	loader.cards = make([dynamic]Card_Job)
	loader.cards_done = make([dynamic]Card_Got)
	loader.generation = 1

	thread_count := clamp(os.get_processor_core_count() - 2, 1, LOAD_THREADS_MAX)
	loader.threads = make([]^thread.Thread, thread_count)
	for &worker in loader.threads {
		worker = thread.create_and_start(parse_worker, applog.thread_context())
	}
	loader.writer = thread.create_and_start(views_worker, applog.thread_context())
	loader.running = true

	return true
}

loader_stop :: proc() {
	if !loader.running do return

	sync.lock(&loader.mutex)
	loader.stop = true
	sync.cond_broadcast(&loader.work)
	sync.cond_broadcast(&loader.written)
	sync.unlock(&loader.mutex)

	for worker in loader.threads {
		thread.join(worker)
	}
	thread.join(loader.writer)
	loader.running = false

	sync.lock(&loader.mutex)
	for parsed in loader.done {
		parsed_free(parsed)
	}
	clear(&loader.done)
	sync.unlock(&loader.mutex)
}

loader_can_parse :: proc(frame: ^Design) -> bool {
	already_handled := frame.load_in_place || frame.loaded || frame.edited || frame.read != .Unread
	if already_handled do return false

	return loader_ready()
}

loader_reset :: proc() {
	if !loader.running do return

	sync.lock(&loader.mutex)
	loader.generation += 1
	clear(&loader.pending)
	clear(&loader.busy)
	for parsed in loader.done {
		parsed_free(parsed)
	}
	clear(&loader.done)
	index_release(loader.index)
	loader.index = nil
	clear(&loader.no_view)
	clear(&loader.rank)
	clear(&loader.cards)
	for card_got in loader.cards_done {
		delete(card_got.row.deps, runtime.heap_allocator())
		delete(card_got.row.card, runtime.heap_allocator())
	}
	clear(&loader.cards_done)
	sync.unlock(&loader.mutex)
}

loader_pending :: proc() -> bool {
	if !loader.running do return false

	sync.lock(&loader.mutex)
	defer sync.unlock(&loader.mutex)
	return(
		len(loader.pending) > 0 ||
		len(loader.busy) > 0 ||
		len(loader.cards) > 0 ||
		len(loader.cards_done) > 0 ||
		loader.cards_busy > 0 \
	)
}

// loader_skip_view has frame id parsed, its kept view being of an older form.
loader_skip_view :: proc(id: i64) {
	sync.lock(&loader.mutex)
	defer sync.unlock(&loader.mutex)
	loader.no_view[id] = true
}

// loader_request has the threads read these frames, in this order, and no longer the ones asked
// for before unless more.
loader_request :: proc(designs: ^Designs, ids: []i64, more := false) {
	if !loader.running do return

	new_index: ^Frame_Index
	current_names_hash: i64
	if len(ids) > 0 {
		{
			prof.zone("names hash")
			current_names_hash = names_hash(designs)
		}

		sync.lock(&loader.mutex)
		index_is_fresh :=
			loader.index != nil &&
			loader.index.hash == current_names_hash &&
			loader.index.theme_rev == designs.theme_rev &&
			(loader.index.theme != nil) == (designs.library.theme != nil)
		sync.unlock(&loader.mutex)

		if !index_is_fresh {
			prof.zone("index build")
			new_index = index_build(designs, current_names_hash)
		}
	}

	{
		prof.zone("loader lock")
		sync.lock(&loader.mutex)
	}
	defer sync.unlock(&loader.mutex)

	if new_index != nil {
		index_release(loader.index)
		loader.index = new_index
	}

	loader.fonts = fonts.hash
	if !more {
		clear(&loader.pending)
		clear(&loader.rank)
	}
	for id, rank in ids {
		loader.rank[id] = rank
	}
	#reverse for id in ids {
		asked := id in loader.busy || (more && slice.contains(loader.pending[:], id))
		if !asked do append(&loader.pending, id)
	}

	sync.cond_broadcast(&loader.work)
}

@(private = "file")
loader_rank :: proc(id: i64) -> int {
	rank := loader.rank[id] or_else max(int)
	return rank
}

@(private = "file")
parsed_weight :: proc(parsed: ^Parsed) -> int {
	if parsed.view != nil {
		return len(parsed.view) >> 10 + 1
	}

	return len(parsed.doc.source) >> 10 + 1
}

@(private = "file")
parsed_unit_kind :: proc(parsed: ^Parsed) -> dui.Unit_Kind {
	if parsed.view != nil do return render.unit_view

	return render.unit_install
}

loader_install :: proc(designs: ^Designs) {
	if !loader.running do return

	removed := false
	for {
		sync.lock(&loader.mutex)
		if len(loader.done) == 0 || loader.backlog > VIEWS_BACKLOG_MAX {
			if removed do sync.cond_broadcast(&loader.work)
			sync.unlock(&loader.mutex)
			return
		}

		best := 0
		best_rank := loader_rank(loader.done[0].id)
		for i in 1 ..< len(loader.done) {
			rank := loader_rank(loader.done[i].id)
			if rank < best_rank {
				best = i
				best_rank = rank
			}
		}

		parsed := loader.done[best]
		if !dui.sched_room(render.sched, parsed_unit_kind(parsed), parsed_weight(parsed)) {
			if removed do sync.cond_broadcast(&loader.work)
			sync.unlock(&loader.mutex)
			return
		}

		ordered_remove(&loader.done, best)
		delete_key(&loader.busy, parsed.id)
		removed = true
		sync.unlock(&loader.mutex)

		dui.sched_unit_begin(render.sched, parsed_unit_kind(parsed))
		install_parsed(designs, parsed)
		dui.sched_unit_end(render.sched, parsed_weight(parsed))
		parsed_free(parsed)
	}
}

@(private = "file")
install_parsed :: proc(designs: ^Designs, parsed: ^Parsed) {
	frame := find_design(designs, parsed.id)
	if frame == nil || frame.page != app.page {
		return
	}

	key := frame_key(frame.id)
	slot := render.frame_slot(key)
	flash, redraw := app.redraws[frame.id]
	if redraw && user_busy() do return
	if !redraw && !render.frame_is_stub(slot) do return

	if parsed.view != nil {
		if install_view(designs, frame, key, parsed) {
			return
		}

		sync.lock(&loader.mutex)
		loader.no_view[frame.id] = true
		sync.unlock(&loader.mutex)
		return
	}

	current :=
		parsed.ok &&
		parsed.fonts == fonts.hash &&
		deps_current(designs, parsed.deps[:]) &&
		!frames_edited(designs, parsed.deps[:]) &&
		(!parsed.named || parsed.names == names_hash(designs))
	if !current {
		frame.load_in_place = true
		if redraw do redraw_now(frame)
		return
	}

	names_version: i64 = 0
	if parsed.named do names_version = parsed.names

	root := frame_root(frame, key)
	if !theme_drafted(designs) {
		root.version = view_version(parsed.deps[:], parsed.fonts, names_version)
	}
	root.lazy = render.frame_is_stub(slot) || render.state.frames[slot].lazy
	render.flash_armed = flash
	drawn_slot := render.put_frame(parsed.doc, root)
	render.flash_armed = false
	frame_drawn(designs, frame, key, drawn_slot, parsed.deps[:], parsed.named)
	render.frame_set_lazy(drawn_slot, root.lazy)
	render.layout_one(drawn_slot)
	if redraw {
		delete_key(&app.redraws, frame.id)
		prune_selection()
	}

	sync.lock(&loader.mutex)
	delete_key(&loader.no_view, frame.id)
	sync.unlock(&loader.mutex)
}

@(private = "file")
install_view :: proc(designs: ^Designs, frame: ^Design, key: string, parsed: ^Parsed) -> bool {
	if parsed.fonts != fonts.hash {
		return false
	}
	if parsed.view_names != 0 && parsed.view_names != names_hash(designs) {
		return false
	}
	if !render.view_has_root(parsed.view) || !deps_current(designs, parsed.view_deps) {
		return false
	}

	prof.zone("install view")
	root := frame_root(frame, key)
	root.version = view_version(parsed.view_deps, parsed.fonts, parsed.view_names)
	root.lazy = true
	started_at := render.host_now()
	if !render.view_decode_finish(&parsed.view_decode, parsed.view, root, started_at) {
		return false
	}

	drawn_from(frame, parsed.view_deps, parsed.view_names)
	card_drawn(frame, parsed.view_deps, parsed.fonts, parsed.view_names)

	slot := render.frame_slot(key)
	render.frame_set_lazy(slot, true)
	render.layout_one(slot)

	return true
}

views_backlogged :: proc() -> bool {
	sync.lock(&loader.mutex)
	defer sync.unlock(&loader.mutex)
	return loader.backlog > VIEWS_BACKLOG_MAX
}

views_send :: proc(batch: View_Batch) {
	sync.lock(&loader.mutex)
	defer sync.unlock(&loader.mutex)
	append(&loader.batches, batch)
	loader.backlog += batch.bytes
	sync.cond_broadcast(&loader.written)
}

batch_free :: proc(batch: View_Batch) {
	arena.destroy(batch.arena)
	free(batch.arena, runtime.heap_allocator())
}

@(private = "file")
index_build :: proc(designs: ^Designs, hash: i64) -> ^Frame_Index {
	index := new(Frame_Index, runtime.heap_allocator())
	context.allocator = virtual.arena_allocator(&index.arena)

	frame_count := len(designs.frames)
	index.ref_count = 1
	index.hash = hash
	index.frames = make([]Frame_Entry, frame_count)
	index.by_id = make(map[i64]int, frame_count)
	index.by_key = make(map[string][dynamic]int, frame_count)
	names := make([dynamic]string, 0, frame_count)

	for frame, i in designs.frames {
		entry := Frame_Entry {
			id     = frame.id,
			rev    = frame.rev,
			name   = clone(frame.name),
			key    = clone(design_key(designs, frame)),
			broken = frame.read == .Broken,
		}
		index.frames[i] = entry
		index.by_id[frame.id] = i

		if entry.key not_in index.by_key {
			index.by_key[entry.key] = make([dynamic]int)
		}
		append(&index.by_key[entry.key], i)

		if !entry.broken do append(&names, entry.name)
	}

	index.names = names[:]
	if designs.library.theme != nil {
		theme := new(design.Theme)
		theme.name = clone(designs.library.theme.name)
		theme.vars = make(map[string]design.Theme_Var, len(designs.library.theme.vars))
		for name, value in designs.library.theme.vars {
			theme.vars[clone(name)] = {clone(value.light), clone(value.dark)}
		}
		index.theme = theme
		index.theme_rev = designs.theme_rev
	}

	return index
}

@(private = "file")
clone :: proc(text: string) -> string {
	bytes := make([]u8, len(text))
	copy(bytes, text)
	return string(bytes)
}

@(private = "file")
index_release :: proc(index: ^Frame_Index) {
	if index == nil do return

	index.ref_count -= 1
	if index.ref_count > 0 do return

	render.bury_call(proc(data: rawptr) {
			index := (^Frame_Index)(data)
			arena.destroy(&index.arena)
			free(index, runtime.heap_allocator())
		}, index)
}

@(private = "file")
parsed_free :: proc(parsed: ^Parsed) {
	render.bury_call(proc(data: rawptr) {
			parsed := (^Parsed)(data)
			render.view_decode_free(&parsed.view_decode)
			arena.destroy(&parsed.arena)
			free(parsed, runtime.heap_allocator())
		}, parsed)
}

@(private = "file")
parse_worker :: proc() {
	prof.thread_label("parse")
	reader_open := db.open_reader() == nil
	defer db.close()

	for {
		sync.lock(&loader.mutex)
		for {
			nothing_to_parse := len(loader.pending) == 0 || len(loader.done) >= LOAD_DONE_MAX
			idle := !loader.stop && len(loader.cards) == 0 && nothing_to_parse
			if !idle do break

			sync.cond_wait(&loader.work, &loader.mutex)
		}

		if loader.stop {
			sync.unlock(&loader.mutex)
			return
		}

		if len(loader.cards) > 0 {
			card_job := pop(&loader.cards)
			loader.cards_busy += 1
			sync.unlock(&loader.mutex)

			card_got := Card_Got {
				generation = card_job.generation,
				row = {frame = card_job.id},
			}
			if reader_open do card_got = card_work(card_job)

			sync.lock(&loader.mutex)
			loader.cards_busy -= 1
			if card_got.generation == loader.generation {
				append(&loader.cards_done, card_got)
				sync.cond_broadcast(&loader.carded)
			} else {
				delete(card_got.row.deps, runtime.heap_allocator())
				delete(card_got.row.card, runtime.heap_allocator())
			}
			sync.unlock(&loader.mutex)

			free_all(context.temp_allocator)
			continue
		}

		job := Parse_Job {
			generation = loader.generation,
			id         = pop(&loader.pending),
			fonts      = loader.fonts,
			index      = loader.index,
		}
		job.no_view = job.id in loader.no_view
		loader.busy[job.id] = true
		if job.index != nil do job.index.ref_count += 1
		sync.unlock(&loader.mutex)

		parsed := parse_frame(job, reader_open && job.index != nil)

		sync.lock(&loader.mutex)
		index_release(job.index)
		if parsed.generation == loader.generation {
			append(&loader.done, parsed)
		} else {
			parsed_free(parsed)
		}
		sync.unlock(&loader.mutex)

		free_all(context.temp_allocator)
	}
}

@(private = "file")
parse_frame :: proc(job: Parse_Job, can_read: bool) -> ^Parsed {
	parsed := new(Parsed, runtime.heap_allocator())
	parsed.generation = job.generation
	parsed.id = job.id
	parsed.fonts = job.fonts
	if !can_read do return parsed

	parsed_allocator := virtual.arena_allocator(&parsed.arena)
	context.allocator = parsed_allocator
	context.temp_allocator = parsed_allocator
	if !job.no_view && read_view(parsed, job) {
		return parsed
	}

	parsed.names = job.index.hash
	parsed.deps = make([dynamic][2]i64)

	ctx := new(Parse_Ctx)
	ctx.parsed = parsed
	ctx.index = job.index
	ctx.docs = make(map[i64]design.Document)
	ctx.failed = make(map[i64]bool)
	ctx.reading = make(map[i64]bool)
	ctx.library = design.Library {
		data      = ctx,
		component = lib_component,
		named     = lib_named,
		names     = lib_names,
		theme     = job.index.theme,
	}
	if job.index.theme != nil {
		dep_add(ctx, THEME_DEP, job.index.theme_rev)
	}

	if err := db.read_begin(); err != nil do return parsed
	defer db.read_end()

	ctx.reading[job.id] = true
	stored_doc, ok := parse_stored(ctx, job.id)
	delete_key(&ctx.reading, job.id)
	if !ok do return parsed

	ctx.docs[job.id] = stored_doc
	parsed.doc = design.expand_frame(stored_doc, &ctx.library)
	parsed.doc.lib = nil
	parsed.ok = true

	return parsed
}

@(private = "file")
read_view :: proc(parsed: ^Parsed, job: Parse_Job) -> bool {
	view, view_err := db.view_get(job.id, context.allocator)
	defer if done_err := db.view_done(); done_err != nil do log.warn("view read:", done_err)

	view_is_current :=
		view.version == render.VIEW_VERSION && view.fonts == job.fonts && len(view.bytes) > 0
	if view_err != nil || !view_is_current do return false

	parsed.view = make([]u8, len(view.bytes))
	copy(parsed.view, view.bytes)
	parsed.view_deps = view.deps
	parsed.view_names = view.names
	parsed.ok = true
	if render.view_has_root(parsed.view) {
		parsed.view_decode = render.view_decode_prepare(parsed.view)
	}

	return true
}

@(private = "file")
parse_stored :: proc(ctx: ^Parse_Ctx, id: i64) -> (design.Document, bool) {
	row, row_err := db.frame_stored(id)
	if row_err != nil {
		dep_add(ctx, id, -1)
		return {}, false
	}

	dep_add(ctx, id, row.rev)

	stored := design.Stored_Frame {
		html    = row.html,
		next_id = row.next_id,
	}
	doc, err := design.load_stored(stored, &ctx.library)
	if err != "" do return {}, false

	doc.root.name = design.cap_name(row.name)
	return doc, true
}

@(private = "file")
dep_add :: proc(ctx: ^Parse_Ctx, id, rev: i64) {
	for dep in ctx.parsed.deps {
		if dep[0] == id do return
	}

	append(&ctx.parsed.deps, [2]i64{id, rev})
}

@(private = "file")
lib_component :: proc(data: rawptr, file: i64) -> (design.Component, bool) {
	ctx := (^Parse_Ctx)(data)
	frame_idx, known := ctx.index.by_id[file]
	if !known {
		dep_add(ctx, file, -1)
		return {}, false
	}

	entry := ctx.index.frames[frame_idx]
	if doc, ok := ctx.docs[file]; ok {
		component := design.Component {
			file = file,
			name = entry.name,
			doc  = doc,
		}
		return component, true
	}

	if ctx.failed[file] || ctx.reading[file] || len(ctx.reading) >= design.MAX_READ_DEPTH {
		dep_add(ctx, file, entry.rev)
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

	component := design.Component {
		file = file,
		name = entry.name,
		doc  = doc,
	}
	return component, true
}

@(private = "file")
lib_named :: proc(data: rawptr, key: string) -> []i64 {
	ctx := (^Parse_Ctx)(data)
	ctx.parsed.named = true

	frame_indices, ok := ctx.index.by_key[key]
	if !ok do return nil

	ids := make([dynamic]i64, 0, len(frame_indices))
	for i in frame_indices {
		entry := ctx.index.frames[i]
		dep_add(ctx, entry.id, entry.rev)
		if !entry.broken do append(&ids, entry.id)
	}

	return ids[:]
}

@(private = "file")
lib_names :: proc(data: rawptr) -> []string {
	ctx := (^Parse_Ctx)(data)
	return ctx.index.names
}

@(private = "file")
views_worker :: proc() {
	prof.thread_label("views")
	defer db.close()

	for {
		sync.lock(&loader.mutex)
		for !loader.stop && len(loader.batches) == 0 {
			sync.cond_wait(&loader.written, &loader.mutex)
		}
		if len(loader.batches) == 0 {
			sync.unlock(&loader.mutex)
			return
		}

		batch := loader.batches[0]
		ordered_remove(&loader.batches, 0)
		sync.unlock(&loader.mutex)

		if err := db.view_put(batch.views, batch.cards); err != nil do log.warn("view write:", err)
		batch_bytes := batch.bytes
		batch_free(batch)

		sync.lock(&loader.mutex)
		loader.backlog -= batch_bytes
		sync.unlock(&loader.mutex)

		free_all(context.temp_allocator)
	}
}
