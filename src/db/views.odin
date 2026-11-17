package db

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

	raw := col_bytes(s, 3)
	deps := make([][2]i64, len(raw) / size_of([2]i64), allocator)
	mem.copy(raw_data(deps), raw_data(raw), len(deps) * size_of([2]i64))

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
