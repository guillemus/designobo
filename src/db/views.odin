package db

import "core:c"
import "core:fmt"
import "core:log"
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
	if views_tried {
		return views_conn != nil
	}

	views_tried = true
	if db_file == "" || db_file == ":memory:" {
		return false
	}

	file := fmt.tprintf("%s.views", db_file)
	file_cstring := strings.clone_to_cstring(file, context.temp_allocator)
	if sqlite3_open(file_cstring, &views_conn) != SQLITE_OK {
		log.error("can't open", file, sqlite3_errmsg(views_conn))
		sqlite3_close(views_conn)
		views_conn = nil
		return false
	}

	create_views :: `
		CREATE TABLE IF NOT EXISTS frame_views (
			frame INTEGER PRIMARY KEY,
			version INTEGER NOT NULL,
			fonts INTEGER NOT NULL,
			names INTEGER NOT NULL,
			deps BLOB NOT NULL,
			bytes BLOB NOT NULL
		)`

	create_cards :: `
		CREATE TABLE IF NOT EXISTS frame_cards (
			frame INTEGER PRIMARY KEY,
			version INTEGER NOT NULL,
			fonts INTEGER NOT NULL,
			names INTEGER NOT NULL,
			deps BLOB NOT NULL,
			rev INTEGER NOT NULL,
			card BLOB NOT NULL
		)`

	sqlite3_busy_timeout(views_conn, BUSY_TIMEOUT_MS)
	exec_on(views_conn, `PRAGMA journal_mode = WAL`)
	exec_on(views_conn, `PRAGMA synchronous = NORMAL`)
	exec_on(views_conn, create_views)
	exec_on(views_conn, create_cards)

	return true
}

@(private)
views_close :: proc() {
	if view_stmt != nil {
		sqlite3_finalize(view_stmt)
	}
	view_stmt = nil

	if head_stmt != nil {
		sqlite3_finalize(head_stmt)
	}
	head_stmt = nil

	if views_conn != nil {
		sqlite3_close(views_conn)
	}
	views_conn = nil

	views_tried = false
	views_linked = false
}

@(private = "file")
views_link :: proc() -> bool {
	if !views_open() {
		return false
	}

	if views_linked {
		return true
	}

	prune :: `
		DELETE FROM frame_views
		WHERE frame NOT IN (SELECT id FROM lib.frames);
		DELETE FROM frame_cards
		WHERE frame NOT IN (SELECT id FROM lib.frames)`

	if !exec_on(views_conn, `ATTACH DATABASE ? AS lib`, db_file) {
		return false
	}

	views_linked = true
	exec_on(views_conn, prune)
	return true
}

get_view :: proc(frame: i64, allocator := context.allocator) -> (View, bool) {
	query :: `
		SELECT version, fonts, names, deps, bytes
		FROM frame_views
		WHERE frame = ?`

	if !views_open() {
		return {}, false
	}

	if view_stmt == nil {
		view_stmt = prepare_on(views_conn, query)
	}

	stmt := view_stmt
	if stmt == nil {
		return {}, false
	}

	sqlite3_reset(stmt)
	bind(stmt, frame)
	if sqlite3_step(stmt) != SQLITE_ROW {
		return {}, false
	}

	deps := deps_of(col_bytes(stmt, 3), allocator)

	view := View {
		frame   = frame,
		version = col_int(stmt, 0),
		fonts   = col_int(stmt, 1),
		names   = col_int(stmt, 2),
		deps    = deps,
		bytes   = col_bytes(stmt, 4),
	}

	return view, true
}

// get_view_head is frame's view with only the first max_bytes bytes of its scene, read without the rest.
get_view_head :: proc(frame: i64, max_bytes: int, allocator := context.allocator) -> (View, bool) {
	query :: `
		SELECT version, fonts, names, deps
		FROM frame_views
		WHERE frame = ?`

	if !views_open() {
		return {}, false
	}

	if head_stmt == nil {
		head_stmt = prepare_on(views_conn, query)
	}

	stmt := head_stmt
	if stmt == nil {
		return {}, false
	}

	sqlite3_reset(stmt)
	defer sqlite3_reset(stmt)
	bind(stmt, frame)
	if sqlite3_step(stmt) != SQLITE_ROW {
		return {}, false
	}

	view := View {
		frame   = frame,
		version = col_int(stmt, 0),
		fonts   = col_int(stmt, 1),
		names   = col_int(stmt, 2),
		deps    = deps_of(col_bytes(stmt, 3), allocator),
	}

	bytes_blob: ^Blob_Handle
	if sqlite3_blob_open(views_conn, "main", "frame_views", "bytes", frame, 0, &bytes_blob) != SQLITE_OK {
		sqlite3_blob_close(bytes_blob)
		return {}, false
	}
	defer sqlite3_blob_close(bytes_blob)

	stored_size := int(sqlite3_blob_bytes(bytes_blob))
	size := min(max_bytes, stored_size)
	view.bytes = make([]u8, size, allocator)
	if sqlite3_blob_read(bytes_blob, raw_data(view.bytes), c.int(size), 0) != SQLITE_OK {
		return {}, false
	}

	return view, true
}

@(private)
deps_of :: proc(raw: []u8, allocator := context.allocator) -> [][2]i64 {
	dep_count := len(raw) / size_of([2]i64)
	deps := make([][2]i64, dep_count, allocator)
	mem.copy(raw_data(deps), raw_data(raw), len(deps) * size_of([2]i64))
	return deps
}

view_done :: proc() {
	if view_stmt != nil {
		sqlite3_reset(view_stmt)
	}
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

	nothing_to_put := len(views) == 0 && len(cards) == 0
	if nothing_to_put || !views_link() {
		return
	}

	view_insert := prepare_on(views_conn, query)
	if view_insert == nil {
		return
	}
	defer sqlite3_finalize(view_insert)

	card_insert := prepare_on(views_conn, card_query)
	if card_insert == nil {
		return
	}
	defer sqlite3_finalize(card_insert)

	exec_on(views_conn, `BEGIN`)

	for view in views {
		view_deps := Blob(slice.to_bytes(view.deps))

		sqlite3_reset(view_insert)
		bind(view_insert, view.frame, view.version, view.fonts, view.names, view_deps, Blob(view.bytes), view.frame)
		sqlite3_step(view_insert)

		if view.card == nil {
			continue
		}

		sqlite3_reset(card_insert)
		bind(card_insert, view.frame, view.version, view.fonts, view.names, view_deps, 0, Blob(view.card), view.frame)
		sqlite3_step(card_insert)
	}

	for card in cards {
		card_deps := Blob(slice.to_bytes(card.deps))

		sqlite3_reset(card_insert)
		bind(
			card_insert,
			card.frame,
			card.version,
			card.fonts,
			card.names,
			card_deps,
			card.rev,
			Blob(card.card),
			card.frame,
		)
		sqlite3_step(card_insert)
	}

	sqlite3_reset(view_insert)
	sqlite3_reset(card_insert)
	exec_on(views_conn, `COMMIT`)
}

get_cards :: proc(frames: []i64, allocator := context.allocator) -> [dynamic]Card_Row {
	query :: `
		SELECT frame, version, fonts, names, deps, rev, card
		FROM frame_cards
		WHERE frame IN (SELECT value FROM json_each(?))`

	cards := make([dynamic]Card_Row, 0, len(frames), allocator)
	if len(frames) == 0 || !views_open() {
		return cards
	}

	frame_ids_json := strings.builder_make(0, len(frames) * 8, context.temp_allocator)
	strings.write_byte(&frame_ids_json, '[')
	for frame_id, i in frames {
		if i > 0 {
			strings.write_byte(&frame_ids_json, ',')
		}

		strings.write_i64(&frame_ids_json, frame_id)
	}
	strings.write_byte(&frame_ids_json, ']')

	stmt := prepare_on(views_conn, query)
	if stmt == nil {
		return cards
	}
	defer sqlite3_finalize(stmt)

	bind(stmt, strings.to_string(frame_ids_json))
	for sqlite3_step(stmt) == SQLITE_ROW {
		card := Card_Row {
			frame   = col_int(stmt, 0),
			version = col_int(stmt, 1),
			fonts   = col_int(stmt, 2),
			names   = col_int(stmt, 3),
			deps    = deps_of(col_bytes(stmt, 4), allocator),
			rev     = col_int(stmt, 5),
			card    = col_blob(stmt, 6, allocator),
		}
		append(&cards, card)
	}

	return cards
}
