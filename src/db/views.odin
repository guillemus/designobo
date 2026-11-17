package db

import "core:c"
import "core:mem"
import "core:slice"

View :: struct {
	frame:   i64,
	version: i64,
	fonts:   i64,
	names:   i64,
	deps:    [][2]i64,
	bytes:   []u8,
}

@(private)
view_stmt: ^Stmt

@(private)
head_stmt: ^Stmt

get_view :: proc(frame: i64, allocator := context.allocator) -> (View, bool) {
	query :: `
		SELECT version, fonts, names, deps, bytes
		FROM frame_views
		WHERE frame = ?`

	if view_stmt == nil do view_stmt = prepare(query)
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

	if head_stmt == nil do head_stmt = prepare(query)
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
	if sqlite3_blob_open(conn, "main", "frame_views", "bytes", frame, 0, &b) != SQLITE_OK {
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

put_views :: proc(views: []View) {
	query :: `
		INSERT OR REPLACE INTO frame_views (frame, version, fonts, names, deps, bytes)
		SELECT ?, ?, ?, ?, ?, ?
		WHERE EXISTS (SELECT 1 FROM frames WHERE id = ?)`

	if len(views) == 0 do return
	s := prepare(query)
	defer sqlite3_finalize(s)

	begin()
	for v in views {
		sqlite3_reset(s)
		bind(s, v.frame, v.version, v.fonts, v.names, Blob(slice.to_bytes(v.deps)), Blob(v.bytes), v.frame)
		sqlite3_step(s)
	}
	commit()
}
