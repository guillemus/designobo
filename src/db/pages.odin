package db

Page :: struct {
	id:   i64,
	name: string,
	cam:  [3]f64, // x, y, zoom; zoom 0 when never opened
}

list_pages :: proc(project: i64, allocator := context.allocator) -> [dynamic]Page {
	query :: `
		SELECT id, name, coalesce(cam_x, 0), coalesce(cam_y, 0), coalesce(zoom, 0)
		FROM pages
		WHERE project = ?
		ORDER BY position, id`

	out := make([dynamic]Page, allocator)
	s := prepare(query, project)
	defer sqlite3_finalize(s)

	for sqlite3_step(s) == SQLITE_ROW {
		append(&out, Page{col_int(s, 0), col_text(s, 1, allocator), {col_f64(s, 2), col_f64(s, 3), col_f64(s, 4)}})
	}

	return out
}

page_project :: proc(page: i64) -> (i64, bool) {
	query :: `
		SELECT project
		FROM pages
		WHERE id = ?`

	return one_int(query, page)
}

create_page :: proc(project: i64, name: string) -> i64 {
	position :: `
		SELECT coalesce(max(position), -1) + 1
		FROM pages
		WHERE project = ?`
	query :: `
		INSERT INTO pages (project, name, position)
		VALUES (?, ?, ?)`

	pos, _ := one_int(position, project)
	return insert(query, project, name, pos)
}

rename_page :: proc(page: i64, name: string) {
	query :: `
		UPDATE pages
		SET name = ?
		WHERE id = ?`

	exec(query, name, page)
}

delete_page :: proc(page: i64) {
	delete_changes :: `
		DELETE FROM state_changes
		WHERE frame IN (SELECT id FROM frames WHERE page = ?)`
	delete_states :: `
		DELETE FROM states
		WHERE frame IN (SELECT id FROM frames WHERE page = ?)`
	delete_views :: `
		DELETE FROM frame_views
		WHERE frame IN (SELECT id FROM frames WHERE page = ?)`
	delete_frames :: `
		DELETE FROM frames
		WHERE page = ?`
	delete_page :: `
		DELETE FROM pages
		WHERE id = ?`

	begin()
	exec(delete_changes, page)
	exec(delete_states, page)
	exec(delete_views, page)
	exec(delete_frames, page)
	exec(delete_page, page)
	commit()
}

move_page :: proc(project, page: i64, to: int) {
	others :: `
		SELECT id
		FROM pages
		WHERE project = ? AND id != ?
		ORDER BY position, id`
	set_position :: `
		UPDATE pages
		SET position = ?
		WHERE id = ?`

	ids := make([dynamic]i64, context.temp_allocator)
	s := prepare(others, project, page)
	for sqlite3_step(s) == SQLITE_ROW do append(&ids, col_int(s, 0))
	sqlite3_finalize(s)

	inject_at(&ids, clamp(to, 0, len(ids)), page)
	begin()
	for id, i in ids do exec(set_position, i, id)
	commit()
}

save_camera :: proc(page: i64, cam: [3]f64) {
	query :: `
		UPDATE pages
		SET cam_x = ?, cam_y = ?, zoom = ?
		WHERE id = ?`

	exec(query, cam.x, cam.y, cam.z, page)
}

Page_Find :: struct {
	page, project:      i64,
	name, project_name: string,
	edited:             i64,
	pages:              int,
}

find_pages :: proc(allocator := context.allocator) -> [dynamic]Page_Find {
	query :: `
		SELECT g.id, g.name, p.id, coalesce(nullif(p.name, ''), 'Untitled project'), p.updated_at,
			(SELECT count(*) FROM pages h WHERE h.project = p.id)
		FROM pages g
		JOIN projects p ON p.id = g.project
		ORDER BY p.updated_at DESC, g.position, g.id`

	out := make([dynamic]Page_Find, allocator)
	s := prepare(query)
	defer sqlite3_finalize(s)

	for sqlite3_step(s) == SQLITE_ROW {
		append(
			&out,
			Page_Find {
				page = col_int(s, 0),
				name = col_text(s, 1, allocator),
				project = col_int(s, 2),
				project_name = col_text(s, 3, allocator),
				edited = col_int(s, 4),
				pages = int(col_int(s, 5)),
			},
		)
	}

	return out
}
