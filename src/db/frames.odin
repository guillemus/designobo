package db


Frame :: struct {
	id, page:      i64,
	name:          string,
	x, y:          f64,
	position, rev: i64,
	next_id:       int,
	kind:          string,
	parent:        i64,
}

frame_list :: proc(project: i64, allocator := context.allocator) -> [dynamic]Frame {
	query :: `
		SELECT f.id, f.page, f.name, f.x, f.y, f.position, f.rev, f.next_id, f.kind, coalesce(f.parent, 0)
		FROM frames f
		JOIN pages g ON g.id = f.page
		WHERE g.project = ?
		ORDER BY g.position, f.position, f.id`

	frames := make([dynamic]Frame, allocator)
	stmt := prepare(query, project)
	defer sqlite3_finalize(stmt)

	for sqlite3_step(stmt) == SQLITE_ROW {
		frame := Frame {
			id       = col_int(stmt, 0),
			page     = col_int(stmt, 1),
			name     = col_text(stmt, 2, allocator),
			x        = col_f64(stmt, 3),
			y        = col_f64(stmt, 4),
			position = col_int(stmt, 5),
			rev      = col_int(stmt, 6),
			next_id  = int(col_int(stmt, 7)),
			kind     = col_text(stmt, 8, allocator),
			parent   = col_int(stmt, 9),
		}
		append(&frames, frame)
	}

	return frames
}

// frame_list_placing lists the frames of project whose stored HTML holds text, such as of="12-0".
frame_list_placing :: proc(
	project: i64,
	text: string,
	allocator := context.allocator,
) -> [dynamic]i64 {
	query :: `
		SELECT f.id
		FROM frames f
		JOIN pages g ON g.id = f.page
		WHERE g.project = ? AND instr(f.html, ?) > 0`

	ids := make([dynamic]i64, allocator)
	stmt := prepare(query, project, text)
	defer sqlite3_finalize(stmt)

	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&ids, col_int(stmt, 0))
	}

	return ids
}

// frame_each_html calls visit with the id and stored HTML of each frame of project that holds
// text, the HTML only valid during the call: one pass over the project, however much it holds.
frame_each_html :: proc(
	project: i64,
	text: string,
	data: rawptr,
	visit: proc(data: rawptr, id: i64, html: string),
) {
	query :: `
		SELECT f.id, f.html
		FROM frames f
		JOIN pages g ON g.id = f.page
		WHERE g.project = ? AND instr(f.html, ?) > 0`

	stmt := prepare(query, project, text)
	defer sqlite3_finalize(stmt)

	for sqlite3_step(stmt) == SQLITE_ROW {
		html := sqlite3_column_text(stmt, 1)
		byte_count := sqlite3_column_bytes(stmt, 1)
		if html == nil do continue

		visit(data, col_int(stmt, 0), string(html[:byte_count]))
	}
}

frame_html :: proc(id: i64, allocator := context.allocator) -> (string, bool) {
	query :: `
		SELECT html
		FROM frames
		WHERE id = ?`

	stmt := prepare(query, id)
	defer sqlite3_finalize(stmt)

	if sqlite3_step(stmt) != SQLITE_ROW do return "", false

	return col_text(stmt, 0, allocator), true
}

Frame_Stored :: struct {
	html:    string,
	next_id: int,
	rev:     i64,
	name:    string,
}

frame_stored :: proc(id: i64, allocator := context.allocator) -> (Frame_Stored, bool) {
	query :: `
		SELECT html, next_id, rev, name
		FROM frames
		WHERE id = ?`

	stmt := prepare(query, id)
	defer sqlite3_finalize(stmt)

	if sqlite3_step(stmt) != SQLITE_ROW do return {}, false

	stored := Frame_Stored {
		html    = col_text(stmt, 0, allocator),
		next_id = int(col_int(stmt, 1)),
		rev     = col_int(stmt, 2),
		name    = col_text(stmt, 3, allocator),
	}

	return stored, true
}

frame_head :: proc(id: i64, max_bytes: int, allocator := context.allocator) -> string {
	head, _ := blob_head(conn, "frames", "html", id, max_bytes, allocator)
	return string(head)
}

frame_place :: proc(id: i64) -> (project, page: i64, ok: bool) {
	query :: `
		SELECT g.project, f.page
		FROM frames f
		JOIN pages g ON g.id = f.page
		WHERE f.id = ?`

	stmt := prepare(query, id)
	defer sqlite3_finalize(stmt)

	if sqlite3_step(stmt) != SQLITE_ROW do return 0, 0, false

	return col_int(stmt, 0), col_int(stmt, 1), true
}

frame_insert :: proc(
	page: i64,
	name: string,
	x, y: f64,
	kind := "design",
	parent: i64 = 0,
) -> Frame {
	query :: `
		INSERT INTO frames (page, name, x, y, position, html, next_id, updated_at, rev, kind, parent)
		VALUES (?, ?, ?, ?, (SELECT coalesce(max(position), -1) + 1 FROM frames WHERE page = ?), '', 1, ?, ?, ?, nullif(?, 0))
		RETURNING id, position`

	rev := next_rev()
	stmt := prepare(query, page, name, x, y, page, now_unix(), rev, kind, parent)
	defer sqlite3_finalize(stmt)

	if sqlite3_step(stmt) != SQLITE_ROW do return {}

	frame := Frame {
		id       = col_int(stmt, 0),
		page     = page,
		name     = name,
		x        = x,
		y        = y,
		position = col_int(stmt, 1),
		rev      = rev,
		next_id  = 1,
		kind     = kind,
		parent   = parent,
	}

	return frame
}

frame_write :: proc(frame: Frame, html: string) -> i64 {
	same :: `
		SELECT rev
		FROM frames
		WHERE id = ? AND html = ? AND name = ? AND next_id = ? AND kind = ? AND coalesce(parent, 0) = ?`
	upsert :: `
		INSERT INTO frames (id, page, name, x, y, position, html, next_id, updated_at, rev, kind, parent)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, nullif(?, 0))
		ON CONFLICT (id) DO UPDATE
		SET page = excluded.page, name = excluded.name, x = excluded.x, y = excluded.y,
			position = excluded.position, html = excluded.html, next_id = excluded.next_id,
			updated_at = excluded.updated_at, rev = excluded.rev, kind = excluded.kind,
			parent = excluded.parent`

	kind := "design"
	if frame.kind != "" do kind = frame.kind

	rev :=
		one_int(
			same,
			frame.id,
			html,
			frame.name,
			frame.next_id,
			kind,
			frame.parent,
		) or_else next_rev()

	exec(
		upsert,
		frame.id,
		frame.page,
		frame.name,
		frame.x,
		frame.y,
		frame.position,
		html,
		frame.next_id,
		now_unix(),
		rev,
		kind,
		frame.parent,
	)

	return rev
}

frame_rev :: proc(id: i64) -> (i64, bool) {
	query :: `
		SELECT rev
		FROM frames
		WHERE id = ?`

	return one_int(query, id)
}

frame_delete :: proc(id: i64) {
	query :: `
		DELETE FROM frames
		WHERE id = ?`

	exec(query, id)
}

Frame_Find :: struct {
	frame, page, project:          i64,
	name, page_name, project_name: string,
	edited:                        i64,
	pages:                         int,
}

frame_find :: proc(allocator := context.allocator) -> [dynamic]Frame_Find {
	query :: `
		SELECT f.id, f.name, g.id, g.name, p.id, coalesce(nullif(p.name, ''), 'Untitled project'), p.updated_at,
			(SELECT count(*) FROM pages h WHERE h.project = p.id)
		FROM frames f
		JOIN pages g ON g.id = f.page
		JOIN projects p ON p.id = g.project
		ORDER BY p.updated_at DESC, g.position, f.position, f.id`

	found := make([dynamic]Frame_Find, allocator)
	stmt := prepare(query)
	defer sqlite3_finalize(stmt)

	for sqlite3_step(stmt) == SQLITE_ROW {
		frame_found := Frame_Find {
			frame        = col_int(stmt, 0),
			name         = col_text(stmt, 1, allocator),
			page         = col_int(stmt, 2),
			page_name    = col_text(stmt, 3, allocator),
			project      = col_int(stmt, 4),
			project_name = col_text(stmt, 5, allocator),
			edited       = col_int(stmt, 6),
			pages        = int(col_int(stmt, 7)),
		}
		append(&found, frame_found)
	}

	return found
}
