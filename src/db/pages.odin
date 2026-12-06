package db

Page :: struct {
	id:     i64,
	name:   string,
	camera: [3]f64, // x, y, zoom; zoom 0 when never opened
}

page_list :: proc(
	project: i64,
	allocator := context.allocator,
) -> (
	pages: [dynamic]Page,
	err: Error,
) {
	query :: `
		SELECT id, name, coalesce(cam_x, 0), coalesce(cam_y, 0), coalesce(zoom, 0)
		FROM pages
		WHERE project = ?
		ORDER BY position, id`

	pages = make([dynamic]Page, allocator)
	stmt := prepare(query, project) or_return
	defer sqlite3_finalize(stmt)

	for row(stmt, &err) {
		id := col_int(stmt, 0)
		name := col_text(stmt, 1, allocator)
		camera := [3]f64{col_f64(stmt, 2), col_f64(stmt, 3), col_f64(stmt, 4)}
		append(&pages, Page{id = id, name = name, camera = camera})
	}

	return
}

page_project :: proc(page: i64) -> (i64, Error) {
	query :: `
		SELECT project
		FROM pages
		WHERE id = ?`

	return one_int(query, page)
}

page_create :: proc(project: i64, name: string) -> (page: i64, err: Error) {
	position :: `
		SELECT coalesce(max(position), -1) + 1
		FROM pages
		WHERE project = ?`
	query :: `
		INSERT INTO pages (project, name, position)
		VALUES (?, ?, ?)`

	next_position := one_int(position, project) or_return
	return insert(query, project, name, next_position)
}

page_rename :: proc(page: i64, name: string) -> Error {
	query :: `
		UPDATE pages
		SET name = ?
		WHERE id = ?`

	return exec(query, name, page)
}

page_delete :: proc(page: i64) -> (err: Error) {
	delete_frames :: `
		DELETE FROM frames
		WHERE page = ?`
	delete_arrows :: `
		DELETE FROM arrows
		WHERE page = ?`
	page_delete :: `
		DELETE FROM pages
		WHERE id = ?`

	exec(delete_arrows, page) or_return
	exec(delete_frames, page) or_return
	return exec(page_delete, page)
}

page_move :: proc(project, page: i64, to_index: int) -> (err: Error) {
	others :: `
		SELECT id
		FROM pages
		WHERE project = ? AND id != ?
		ORDER BY position, id`
	set_position :: `
		UPDATE pages
		SET position = ?
		WHERE id = ?`

	page_ids := make([dynamic]i64, context.temp_allocator)
	stmt := prepare(others, project, page) or_return
	for row(stmt, &err) {
		append(&page_ids, col_int(stmt, 0))
	}
	sqlite3_finalize(stmt)
	if err != nil do return

	insert_index := clamp(to_index, 0, len(page_ids))
	inject_at(&page_ids, insert_index, page)

	for page_id, position in page_ids {
		exec(set_position, position, page_id) or_return
	}

	return
}

page_save_camera :: proc(page: i64, camera: [3]f64) -> Error {
	query :: `
		UPDATE pages
		SET cam_x = ?, cam_y = ?, zoom = ?
		WHERE id = ?`

	return exec(query, camera.x, camera.y, camera.z, page)
}

Page_Find :: struct {
	page, project:      i64,
	name, project_name: string,
	edited:             i64,
	pages:              int,
}

page_find :: proc(allocator := context.allocator) -> (found: [dynamic]Page_Find, err: Error) {
	query :: `
		SELECT g.id, g.name, p.id, coalesce(nullif(p.name, ''), 'Untitled project'), p.updated_at,
			(SELECT count(*) FROM pages h WHERE h.project = p.id)
		FROM pages g
		JOIN projects p ON p.id = g.project
		ORDER BY p.updated_at DESC, g.position, g.id`

	found = make([dynamic]Page_Find, allocator)
	stmt := prepare(query) or_return
	defer sqlite3_finalize(stmt)

	for row(stmt, &err) {
		page_found := Page_Find {
			page         = col_int(stmt, 0),
			name         = col_text(stmt, 1, allocator),
			project      = col_int(stmt, 2),
			project_name = col_text(stmt, 3, allocator),
			edited       = col_int(stmt, 4),
			pages        = int(col_int(stmt, 5)),
		}
		append(&found, page_found)
	}

	return
}
