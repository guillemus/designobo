package db

import "core:c"

Frame :: struct {
	id, page:      i64,
	name:          string,
	x, y:          f64,
	position, rev: i64,
	next_id:       int,
	kind:          string,
	parent:        i64,
}


State_Change :: struct {
	owner, layer, kind, key, value: string,
}

project_frames :: proc(project: i64, allocator := context.allocator) -> [dynamic]Frame {
	query :: `
		SELECT f.id, f.page, f.name, f.x, f.y, f.position, f.rev, f.next_id, f.kind, coalesce(f.parent, 0)
		FROM frames f
		JOIN pages g ON g.id = f.page
		WHERE g.project = ?
		ORDER BY g.position, f.position, f.id`

	out := make([dynamic]Frame, allocator)
	s := prepare(query, project)
	defer sqlite3_finalize(s)

	for sqlite3_step(s) == SQLITE_ROW {
		append(
			&out,
			Frame {
				id = col_int(s, 0),
				page = col_int(s, 1),
				name = col_text(s, 2, allocator),
				x = col_f64(s, 3),
				y = col_f64(s, 4),
				position = col_int(s, 5),
				rev = col_int(s, 6),
				next_id = int(col_int(s, 7)),
				kind = col_text(s, 8, allocator),
				parent = col_int(s, 9),
			},
		)
	}

	return out
}

frame_states :: proc(frame: i64, allocator := context.allocator) -> [dynamic]string {
	query :: `
		SELECT name
		FROM states
		WHERE frame = ?
		ORDER BY position`

	out := make([dynamic]string, allocator)
	s := prepare(query, frame)
	defer sqlite3_finalize(s)

	for sqlite3_step(s) == SQLITE_ROW do append(&out, col_text(s, 0, allocator))
	return out
}

frame_state_changes :: proc(frame: i64, allocator := context.allocator) -> [dynamic]State_Change {
	query :: `
		SELECT state, layer, kind, key, value
		FROM state_changes
		WHERE frame = ?`

	out := make([dynamic]State_Change, allocator)
	s := prepare(query, frame)
	defer sqlite3_finalize(s)

	for sqlite3_step(s) == SQLITE_ROW {
		append(
			&out,
			State_Change {
				col_text(s, 0, allocator),
				col_text(s, 1, allocator),
				col_text(s, 2, allocator),
				col_text(s, 3, allocator),
				col_text(s, 4, allocator),
			},
		)
	}

	return out
}

frame_html :: proc(id: i64, allocator := context.allocator) -> (string, bool) {
	query :: `
		SELECT html
		FROM frames
		WHERE id = ?`

	s := prepare(query, id)
	defer sqlite3_finalize(s)
	if sqlite3_step(s) != SQLITE_ROW do return "", false
	return col_text(s, 0, allocator), true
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

	s := prepare(query, id)
	defer sqlite3_finalize(s)
	if sqlite3_step(s) != SQLITE_ROW do return {}, false
	return Frame_Stored {
			html = col_text(s, 0, allocator),
			next_id = int(col_int(s, 1)),
			rev = col_int(s, 2),
			name = col_text(s, 3, allocator),
		},
		true
}

frame_head :: proc(id: i64, n: int, allocator := context.allocator) -> string {
	b: ^Blob_Handle
	if sqlite3_blob_open(conn, "main", "frames", "html", id, 0, &b) != SQLITE_OK {
		sqlite3_blob_close(b)
		return ""
	}
	defer sqlite3_blob_close(b)

	size := min(n, int(sqlite3_blob_bytes(b)))
	out := make([]u8, size, allocator)
	if sqlite3_blob_read(b, raw_data(out), c.int(size), 0) != SQLITE_OK do return ""
	return string(out)
}

frame_place :: proc(id: i64) -> (project, page: i64, ok: bool) {
	query :: `
		SELECT g.project, f.page
		FROM frames f
		JOIN pages g ON g.id = f.page
		WHERE f.id = ?`

	s := prepare(query, id)
	defer sqlite3_finalize(s)
	if sqlite3_step(s) != SQLITE_ROW do return
	return col_int(s, 0), col_int(s, 1), true
}

insert_frame :: proc(page: i64, name: string, x, y: f64, kind := "design", parent: i64 = 0) -> Frame {
	query :: `
		INSERT INTO frames (page, name, x, y, position, html, next_id, updated_at, rev, kind, parent)
		VALUES (?, ?, ?, ?, (SELECT coalesce(max(position), -1) + 1 FROM frames WHERE page = ?), '', 1, ?, ?, ?, nullif(?, 0))
		RETURNING id, position`

	rev := next_rev()
	s := prepare(query, page, name, x, y, page, now_unix(), rev, kind, parent)
	defer sqlite3_finalize(s)
	if sqlite3_step(s) != SQLITE_ROW do return {}
	return {
		id = col_int(s, 0),
		page = page,
		name = name,
		x = x,
		y = y,
		position = col_int(s, 1),
		rev = rev,
		next_id = 1,
		kind = kind,
		parent = parent,
	}
}

write_frame :: proc(f: Frame, html: string, states: []string, rows: []State_Change, changed: bool) -> i64 {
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
	delete_changes :: `
		DELETE FROM state_changes
		WHERE frame = ?`
	delete_states :: `
		DELETE FROM states
		WHERE frame = ?`
	insert_state :: `
		INSERT INTO states (frame, name, position)
		VALUES (?, ?, ?)`
	insert_change :: `
		INSERT INTO state_changes (frame, state, layer, kind, key, value)
		VALUES (?, ?, ?, ?, ?, ?)`

	kind := f.kind != "" ? f.kind : "design"
	rev, kept := one_int(same, f.id, html, f.name, f.next_id, kind, f.parent)
	if changed || !kept do rev = next_rev()

	exec(upsert, f.id, f.page, f.name, f.x, f.y, f.position, html, f.next_id, now_unix(), rev, kind, f.parent)
	if !changed && kept do return rev

	exec(delete_changes, f.id)
	exec(delete_states, f.id)
	for name, i in states do exec(insert_state, f.id, name, i)
	for r in rows do exec(insert_change, f.id, r.owner, r.layer, r.kind, r.key, r.value)
	return rev
}

frame_rev :: proc(id: i64) -> (i64, bool) {
	query :: `
		SELECT rev
		FROM frames
		WHERE id = ?`

	return one_int(query, id)
}

delete_frame :: proc(id: i64) {
	delete_changes :: `
		DELETE FROM state_changes
		WHERE frame = ?`
	delete_states :: `
		DELETE FROM states
		WHERE frame = ?`
	delete_frame :: `
		DELETE FROM frames
		WHERE id = ?`

	exec(delete_changes, id)
	exec(delete_states, id)
	exec(delete_frame, id)
}

// The names of every frame's states on a page, by frame id.
page_state_names :: proc(page: i64, allocator := context.allocator) -> map[i64][dynamic]string {
	query :: `
		SELECT st.frame, st.name
		FROM states st
		JOIN frames f ON f.id = st.frame
		WHERE f.page = ?
		ORDER BY st.frame, st.position`

	out := make(map[i64][dynamic]string, allocator)
	s := prepare(query, page)
	defer sqlite3_finalize(s)

	for sqlite3_step(s) == SQLITE_ROW {
		id := col_int(s, 0)
		if id not_in out do out[id] = make([dynamic]string, allocator)
		append(&out[id], col_text(s, 1, allocator))
	}

	return out
}

Frame_Find :: struct {
	frame, page, project:          i64,
	name, page_name, project_name: string,
	edited:                        i64,
	pages:                         int,
}

find_frames :: proc(allocator := context.allocator) -> [dynamic]Frame_Find {
	query :: `
		SELECT f.id, f.name, g.id, g.name, p.id, coalesce(nullif(p.name, ''), 'Untitled project'), p.updated_at,
			(SELECT count(*) FROM pages h WHERE h.project = p.id)
		FROM frames f
		JOIN pages g ON g.id = f.page
		JOIN projects p ON p.id = g.project
		ORDER BY p.updated_at DESC, g.position, f.position, f.id`

	out := make([dynamic]Frame_Find, allocator)
	s := prepare(query)
	defer sqlite3_finalize(s)

	for sqlite3_step(s) == SQLITE_ROW {
		append(
			&out,
			Frame_Find {
				frame = col_int(s, 0),
				name = col_text(s, 1, allocator),
				page = col_int(s, 2),
				page_name = col_text(s, 3, allocator),
				project = col_int(s, 4),
				project_name = col_text(s, 5, allocator),
				edited = col_int(s, 6),
				pages = int(col_int(s, 7)),
			},
		)
	}

	return out
}
