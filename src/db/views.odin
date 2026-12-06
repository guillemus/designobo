package db

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"
import "libs:dsql"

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

// This thread's connection to <database>.views; nil for a database in memory, which has none.
@(private, thread_local)
views_conn: ^dsql.DB

@(private, thread_local)
views_tried: bool

// Why opening the views file failed, returned by every later try on this thread.
@(private, thread_local)
views_open_err: Error

@(private, thread_local)
views_linked: bool

// The read behind the last view_get, whose bytes point into it until view_done.
@(private, thread_local)
view_rows: dsql.Rows

@(private)
views_open :: proc() -> Error {
	if views_tried do return views_open_err

	views_tried = true
	if db_file == "" || db_file == ":memory:" do return nil

	views_open_err = views_open_file()
	return views_open_err
}

@(private = "file")
views_open_file :: proc() -> Error {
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

	file := fmt.tprintf("%s.views", db_file)
	opened := dsql.open(
		file,
		busy_ms = BUSY_TIMEOUT_MS,
		allocator = runtime.heap_allocator(),
	) or_return

	setup_err := views_setup(opened, create_views, create_cards)
	if setup_err != nil {
		dsql.close(opened)
		return setup_err
	}

	views_conn = opened
	return nil
}

@(private = "file")
views_setup :: proc(opened: ^dsql.DB, create_views, create_cards: string) -> Error {
	dsql.exec(opened, `PRAGMA journal_mode = WAL`) or_return
	dsql.exec(opened, `PRAGMA synchronous = NORMAL`) or_return
	dsql.exec(opened, create_views) or_return
	return dsql.exec(opened, create_cards)
}

@(private)
views_close :: proc() -> Error {
	rows_err := dsql.rows_close(&view_rows)
	close_err := dsql.close(views_conn)
	views_conn = nil

	views_tried = false
	views_open_err = nil
	views_linked = false

	if rows_err != nil do return rows_err

	return close_err
}

// Attaches the database as lib, so writes can skip frames that are gone, and prunes the rows of
// the ones deleted since.
@(private = "file")
views_link :: proc() -> Error {
	views_open() or_return
	if views_conn == nil || views_linked do return nil

	prune :: `
		DELETE FROM frame_views
		WHERE frame NOT IN (SELECT id FROM lib.frames);
		DELETE FROM frame_cards
		WHERE frame NOT IN (SELECT id FROM lib.frames)`

	dsql.exec(views_conn, `ATTACH DATABASE ? AS lib`, db_file) or_return
	views_linked = true

	return dsql.exec_script(views_conn, prune)
}

// view_get is frame's view, .No_Rows when none is kept. Its bytes point into the database until
// view_done or the next view_get.
view_get :: proc(frame: i64, allocator := context.allocator) -> (view: View, err: Error) {
	query :: `
		SELECT version, fonts, names, deps, bytes
		FROM frame_views
		WHERE frame = ?`

	views_open() or_return
	if views_conn == nil do return {}, .No_Rows

	dsql.rows_close(&view_rows) or_return
	view_rows = dsql.rows_open(views_conn, query, frame) or_return

	if !dsql.rows_next(&view_rows) {
		rows_err := dsql.rows_close(&view_rows)
		if rows_err != nil do return {}, rows_err

		return {}, .No_Rows
	}

	row: struct {
		version, fonts, names: i64,
		deps, bytes:           []u8,
	}
	if scan_err := dsql.rows_scan(&view_rows, &row); scan_err != nil {
		dsql.rows_close(&view_rows)
		return {}, scan_err
	}

	view = View {
		frame   = frame,
		version = row.version,
		fonts   = row.fonts,
		names   = row.names,
		deps    = view_deps(row.deps, allocator),
		bytes   = row.bytes,
	}

	return view, nil
}

// view_get_head is frame's view with only the first max_bytes bytes of its scene, read without the rest.
view_get_head :: proc(
	frame: i64,
	max_bytes: int,
	allocator := context.allocator,
) -> (
	view: View,
	err: Error,
) {
	query :: `
		SELECT version, fonts, names, deps
		FROM frame_views
		WHERE frame = ?`

	views_open() or_return
	if views_conn == nil do return {}, .No_Rows

	row: struct {
		version, fonts, names: i64,
		deps:                  []u8,
	}
	dsql.get(views_conn, &row, query, frame, allocator = context.temp_allocator) or_return
	bytes := dsql.blob_read(
		views_conn,
		"frame_views",
		"bytes",
		frame,
		max_bytes,
		allocator = allocator,
	) or_return

	view = View {
		frame   = frame,
		version = row.version,
		fonts   = row.fonts,
		names   = row.names,
		deps    = view_deps(row.deps, allocator),
		bytes   = bytes,
	}

	return view, nil
}

@(private)
view_deps :: proc(raw: []u8, allocator := context.allocator) -> [][2]i64 {
	dep_count := len(raw) / size_of([2]i64)
	deps := make([][2]i64, dep_count, allocator)
	mem.copy(raw_data(deps), raw_data(raw), len(deps) * size_of([2]i64))
	return deps
}

view_done :: proc() -> Error {
	return dsql.rows_close(&view_rows)
}

// Keeps views and cards for frames that still exist, all or none.
view_put :: proc(views: []View, cards: []Card_Row) -> Error {
	if len(views) == 0 && len(cards) == 0 do return nil

	views_link() or_return
	if views_conn == nil do return nil

	dsql.exec(views_conn, `BEGIN`) or_return
	if put_err := view_put_rows(views, cards); put_err != nil {
		dsql.exec(views_conn, `ROLLBACK`)
		return put_err
	}

	return dsql.exec(views_conn, `COMMIT`)
}

@(private = "file")
view_put_rows :: proc(views: []View, cards: []Card_Row) -> Error {
	query :: `
		INSERT OR REPLACE INTO frame_views (frame, version, fonts, names, deps, bytes)
		SELECT ?, ?, ?, ?, ?, ?
		WHERE EXISTS (SELECT 1 FROM lib.frames WHERE id = ?)`
	card_query :: `
		INSERT OR REPLACE INTO frame_cards (frame, version, fonts, names, deps, rev, card)
		SELECT ?, ?, ?, ?, ?, ?, ?
		WHERE EXISTS (SELECT 1 FROM lib.frames WHERE id = ?)`

	for view in views {
		deps := slice.to_bytes(view.deps)
		dsql.exec(
			views_conn,
			query,
			view.frame,
			view.version,
			view.fonts,
			view.names,
			deps,
			view.bytes,
			view.frame,
		) or_return

		if view.card == nil do continue

		dsql.exec(
			views_conn,
			card_query,
			view.frame,
			view.version,
			view.fonts,
			view.names,
			deps,
			0,
			view.card,
			view.frame,
		) or_return
	}

	for card in cards {
		dsql.exec(
			views_conn,
			card_query,
			card.frame,
			card.version,
			card.fonts,
			card.names,
			slice.to_bytes(card.deps),
			card.rev,
			card.card,
			card.frame,
		) or_return
	}

	return nil
}

card_list :: proc(
	frames: []i64,
	allocator := context.allocator,
) -> (
	cards: [dynamic]Card_Row,
	err: Error,
) {
	query :: `
		SELECT frame, version, fonts, names, deps, rev, card
		FROM frame_cards
		WHERE frame IN (SELECT value FROM json_each(?))`

	cards = make([dynamic]Card_Row, 0, len(frames), allocator)
	if len(frames) == 0 do return cards, nil

	views_open() or_return
	if views_conn == nil do return cards, nil

	frame_ids_json := strings.builder_make(0, len(frames) * 8, context.temp_allocator)
	strings.write_byte(&frame_ids_json, '[')
	for frame_id, i in frames {
		if i > 0 do strings.write_byte(&frame_ids_json, ',')

		strings.write_i64(&frame_ids_json, frame_id)
	}
	strings.write_byte(&frame_ids_json, ']')

	rows := dsql.rows_open(views_conn, query, strings.to_string(frame_ids_json)) or_return
	defer dsql.rows_close(&rows)

	row: struct {
		frame, version, fonts, names, rev: i64,
		deps, card:                        []u8,
	}
	for dsql.rows_next(&rows) {
		dsql.rows_scan(&rows, &row) or_break

		card := Card_Row {
			frame   = row.frame,
			version = row.version,
			fonts   = row.fonts,
			names   = row.names,
			deps    = view_deps(row.deps, allocator),
			rev     = row.rev,
			card    = slice.clone(row.card, allocator),
		}
		append(&cards, card)
	}

	return cards, rows.err
}
