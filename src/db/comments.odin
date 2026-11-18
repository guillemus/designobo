package db

Comment :: struct {
	id, frame:   i64,
	node:        string,
	x, y:        f64,
	body:        string,
	author:      string,
	created_at:  i64,
	resolved_at: i64, // 0 while open
	resolution:  string,
	page:        i64, // the frame's page, 0 when the frame is gone
	frame_name:  string,
}

list_comments :: proc(project: i64, allocator := context.allocator) -> [dynamic]Comment {
	query :: `
		SELECT c.id, c.frame, c.node, c.x, c.y, c.body, c.author, c.created_at,
			coalesce(c.resolved_at, 0), c.resolution, coalesce(f.page, 0), coalesce(f.name, '')
		FROM comments c
		LEFT JOIN frames f ON f.id = c.frame
		WHERE c.project = ?
		ORDER BY c.created_at DESC, c.id DESC`

	out := make([dynamic]Comment, allocator)
	s := prepare(query, project)
	defer sqlite3_finalize(s)

	for sqlite3_step(s) == SQLITE_ROW {
		append(
			&out,
			Comment {
				id = col_int(s, 0),
				frame = col_int(s, 1),
				node = col_text(s, 2, allocator),
				x = col_f64(s, 3),
				y = col_f64(s, 4),
				body = col_text(s, 5, allocator),
				author = col_text(s, 6, allocator),
				created_at = col_int(s, 7),
				resolved_at = col_int(s, 8),
				resolution = col_text(s, 9, allocator),
				page = col_int(s, 10),
				frame_name = col_text(s, 11, allocator),
			},
		)
	}

	return out
}

open_comment_counts :: proc(project: i64, allocator := context.allocator) -> map[i64]i64 {
	query :: `
		SELECT frame, count(*)
		FROM comments
		WHERE project = ? AND resolved_at IS NULL
		GROUP BY frame`

	out := make(map[i64]i64, allocator)
	s := prepare(query, project)
	defer sqlite3_finalize(s)

	for sqlite3_step(s) == SQLITE_ROW do out[col_int(s, 0)] = col_int(s, 1)
	return out
}

add_comment :: proc(project, frame: i64, node: string, x, y: f64, body: string) -> i64 {
	query :: `
		INSERT INTO comments (project, frame, node, x, y, body, author, created_at, resolution)
		VALUES (?, ?, ?, ?, ?, ?, 'you', ?, '')`

	return insert(query, project, frame, node, x, y, body, now_unix())
}

delete_comment :: proc(id: i64) {
	query :: `
		DELETE FROM comments
		WHERE id = ?`

	exec(query, id)
}

resolve_comment :: proc(id: i64, note := "") -> bool {
	query :: `
		UPDATE comments
		SET resolved_at = ?, resolution = ?
		WHERE id = ?`

	exec(query, now_unix(), note, id)
	return changes() > 0
}

reopen_comment :: proc(id: i64) {
	query :: `
		UPDATE comments
		SET resolved_at = NULL, resolution = ''
		WHERE id = ?`

	exec(query, id)
}
