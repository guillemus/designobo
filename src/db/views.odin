package db

import "core:c"
import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"

View :: struct {
	frame:   i64,
	version: i64,
	fonts:   i64,
	names:   i64,
	deps:    [][2]i64,
	bytes:   []u8,
	card:    []u8,
}

Card_Row :: struct {
	frame:   i64,
	version: i64,
	fonts:   i64,
	names:   i64,
	deps:    [][2]i64,
	rev:     i64,
	card:    []u8,
}

@(private, thread_local)
views_conn: ^Sqlite

@(private, thread_local)
views_tried: bool

@(private, thread_local)
views_linked: bool

@(private, thread_local)
view_stmt: ^Stmt

@(private, thread_local)
head_stmt: ^Stmt

@(private)
views_open :: proc() -> bool {
	if views_tried do return views_conn != nil
	views_tried = true
	if library == "" || library == ":memory:" do return false

	file := fmt.tprintf("%s.views", library)
	if sqlite3_open(strings.clone_to_cstring(file, context.temp_allocator), &views_conn) != SQLITE_OK {
		fmt.eprintln("designobo: can't open", file, sqlite3_errmsg(views_conn))
		sqlite3_close(views_conn)
		views_conn = nil
		return false
	}

	create :: `
		CREATE TABLE IF NOT EXISTS frame_views (
			frame INTEGER PRIMARY KEY,
			version INTEGER NOT NULL,
			fonts INTEGER NOT NULL,
			names INTEGER NOT NULL,
			deps BLOB NOT NULL,
			bytes BLOB NOT NULL
		)`

	cards :: `
		CREATE TABLE IF NOT EXISTS frame_cards (
			frame INTEGER PRIMARY KEY,
			version INTEGER NOT NULL,
			fonts INTEGER NOT NULL,
			names INTEGER NOT NULL,
			deps BLOB NOT NULL,
			rev INTEGER NOT NULL,
			card BLOB NOT NULL
		)`

	sqlite3_busy_timeout(views_conn, 2000)
	exec_on(views_conn, `PRAGMA journal_mode = WAL`)
	exec_on(views_conn, `PRAGMA synchronous = NORMAL`)
	exec_on(views_conn, create)
	exec_on(views_conn, cards)
	return true
}

@(private)
views_close :: proc() {
	if view_stmt != nil do sqlite3_finalize(view_stmt)
	view_stmt = nil
	if head_stmt != nil do sqlite3_finalize(head_stmt)
	head_stmt = nil
	if views_conn != nil do sqlite3_close(views_conn)
	views_conn = nil
	views_tried, views_linked = false, false
}

@(private = "file")
views_link :: proc() -> bool {
	if !views_open() do return false
	if views_linked do return true

	prune :: `
		DELETE FROM frame_views
		WHERE frame NOT IN (SELECT id FROM lib.frames);
		DELETE FROM frame_cards
		WHERE frame NOT IN (SELECT id FROM lib.frames)`

	if !exec_on(views_conn, `ATTACH DATABASE ? AS lib`, library) do return false
	views_linked = true
	exec_on(views_conn, prune)
	return true
}

get_view :: proc(frame: i64, allocator := context.allocator) -> (View, bool) {
	query :: `
		SELECT version, fonts, names, deps, bytes
		FROM frame_views
		WHERE frame = ?`

	if !views_open() do return {}, false
	if view_stmt == nil do view_stmt = prepare_on(views_conn, query)
	s := view_stmt
	if s == nil do return {}, false
	sqlite3_reset(s)
	bind(s, frame)
	if sqlite3_step(s) != SQLITE_ROW do return {}, false

	deps := deps_of(col_bytes(s, 3), allocator)

	return View {
			frame = frame,
			version = col_int(s, 0),
			fonts = col_int(s, 1),
			names = col_int(s, 2),
			deps = deps,
			bytes = col_bytes(s, 4),
		},
		true
}

// get_view_head is frame's view with only the first n bytes of its scene, read without the rest.
get_view_head :: proc(frame: i64, n: int, allocator := context.allocator) -> (View, bool) {
	query :: `
		SELECT version, fonts, names, deps
		FROM frame_views
		WHERE frame = ?`

	if !views_open() do return {}, false
	if head_stmt == nil do head_stmt = prepare_on(views_conn, query)
	s := head_stmt
	if s == nil do return {}, false
	sqlite3_reset(s)
	defer sqlite3_reset(s)
	bind(s, frame)
	if sqlite3_step(s) != SQLITE_ROW do return {}, false

	v := View {
		frame   = frame,
		version = col_int(s, 0),
		fonts   = col_int(s, 1),
		names   = col_int(s, 2),
		deps    = deps_of(col_bytes(s, 3), allocator),
	}

	b: ^Blob_Handle
	if sqlite3_blob_open(views_conn, "main", "frame_views", "bytes", frame, 0, &b) != SQLITE_OK {
		sqlite3_blob_close(b)
		return {}, false
	}
	defer sqlite3_blob_close(b)
	size := min(n, int(sqlite3_blob_bytes(b)))
	v.bytes = make([]u8, size, allocator)
	if sqlite3_blob_read(b, raw_data(v.bytes), c.int(size), 0) != SQLITE_OK do return {}, false
	return v, true
}

@(private)
deps_of :: proc(raw: []u8, allocator := context.allocator) -> [][2]i64 {
	deps := make([][2]i64, len(raw) / size_of([2]i64), allocator)
	mem.copy(raw_data(deps), raw_data(raw), len(deps) * size_of([2]i64))
	return deps
}

view_done :: proc() {
	if view_stmt != nil do sqlite3_reset(view_stmt)
}

put_views :: proc(views: []View, cards: []Card_Row) {
	query :: `
		INSERT OR REPLACE INTO frame_views (frame, version, fonts, names, deps, bytes)
		SELECT ?, ?, ?, ?, ?, ?
		WHERE EXISTS (SELECT 1 FROM lib.frames WHERE id = ?)`
	card_query :: `
		INSERT OR REPLACE INTO frame_cards (frame, version, fonts, names, deps, rev, card)
		SELECT ?, ?, ?, ?, ?, ?, ?
		WHERE EXISTS (SELECT 1 FROM lib.frames WHERE id = ?)`

	if len(views) == 0 && len(cards) == 0 || !views_link() do return
	s := prepare_on(views_conn, query)
	if s == nil do return
	defer sqlite3_finalize(s)
	cs := prepare_on(views_conn, card_query)
	if cs == nil do return
	defer sqlite3_finalize(cs)

	exec_on(views_conn, `BEGIN`)
	for v in views {
		sqlite3_reset(s)
		bind(s, v.frame, v.version, v.fonts, v.names, Blob(slice.to_bytes(v.deps)), Blob(v.bytes), v.frame)
		sqlite3_step(s)
		if v.card == nil do continue
		sqlite3_reset(cs)
		bind(cs, v.frame, v.version, v.fonts, v.names, Blob(slice.to_bytes(v.deps)), 0, Blob(v.card), v.frame)
		sqlite3_step(cs)
	}
	for c in cards {
		sqlite3_reset(cs)
		bind(cs, c.frame, c.version, c.fonts, c.names, Blob(slice.to_bytes(c.deps)), c.rev, Blob(c.card), c.frame)
		sqlite3_step(cs)
	}
	sqlite3_reset(s)
	sqlite3_reset(cs)
	exec_on(views_conn, `COMMIT`)
}

get_cards :: proc(frames: []i64, allocator := context.allocator) -> [dynamic]Card_Row {
	query :: `
		SELECT frame, version, fonts, names, deps, rev, card
		FROM frame_cards
		WHERE frame IN (SELECT value FROM json_each(?))`

	out := make([dynamic]Card_Row, 0, len(frames), allocator)
	if len(frames) == 0 || !views_open() do return out
	ids := strings.builder_make(0, len(frames) * 8, context.temp_allocator)
	strings.write_byte(&ids, '[')
	for id, k in frames {
		if k > 0 do strings.write_byte(&ids, ',')
		strings.write_i64(&ids, id)
	}
	strings.write_byte(&ids, ']')

	s := prepare_on(views_conn, query)
	if s == nil do return out
	defer sqlite3_finalize(s)
	bind(s, strings.to_string(ids))
	for sqlite3_step(s) == SQLITE_ROW {
		append(
			&out,
			Card_Row {
				frame = col_int(s, 0),
				version = col_int(s, 1),
				fonts = col_int(s, 2),
				names = col_int(s, 3),
				deps = deps_of(col_bytes(s, 4), allocator),
				rev = col_int(s, 5),
				card = col_blob(s, 6, allocator),
			},
		)
	}
	return out
}
