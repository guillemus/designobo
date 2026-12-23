package db

import "libs:dsql"

// A page's row with its camera, ready to use.
Page :: struct {
	using row: Page_Row,
	camera:    [3]f64 `db:"-"`, // x, y, zoom; zoom 0 when never opened
}

page_list :: proc(project: i64, allocator := context.allocator) -> ([dynamic]Page, Error) {
	query :: `
		SELECT id, project, name, position, cam_x, cam_y, zoom, rules, description, opened_at
		FROM pages
		WHERE project = ?
		ORDER BY position, id`

	pages := make([dynamic]Page, allocator)
	err := dsql.select(conn, &pages, query, project)
	for &page in pages {
		x := page.cam_x.? or_else 0
		y := page.cam_y.? or_else 0
		zoom := page.zoom.? or_else 0
		page.camera = {x, y, zoom}
	}

	return pages, err
}

page_get :: proc(id: i64, allocator := context.allocator) -> (Page_Row, Error) {
	query :: `
		SELECT id, project, name, position, cam_x, cam_y, zoom, rules, description, opened_at
		FROM pages
		WHERE id = ?`

	page: Page_Row
	err := dsql.get(conn, &page, query, id, allocator = allocator)
	return page, err
}

page_create :: proc(project: i64, name: string) -> (page: i64, err: Error) {
	position :: `
		SELECT coalesce(max(position), -1) + 1
		FROM pages
		WHERE project = ?`
	query :: `
		INSERT INTO pages (project, name, position)
		VALUES (?, ?, ?)`

	next_position: i64
	dsql.get(conn, &next_position, position, project) or_return
	return dsql.insert(conn, query, project, name, next_position)
}

page_rename :: proc(page: i64, name: string) -> Error {
	query :: `
		UPDATE pages
		SET name = ?
		WHERE id = ?`

	return dsql.exec(conn, query, name, page)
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

	opened := begin_unless_open() or_return
	defer if err != nil && opened do rollback()

	dsql.exec(conn, delete_arrows, page) or_return
	page_drop_images(page) or_return
	page_drop_links(page) or_return
	page_drop_videos(page) or_return
	dsql.exec(conn, delete_frames, page) or_return
	dsql.exec(conn, page_delete, page) or_return

	if opened do commit() or_return
	return nil
}

page_move :: proc(project, page: i64, to_index: int) -> Error {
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
	dsql.select(conn, &page_ids, others, project, page) or_return

	insert_index := clamp(to_index, 0, len(page_ids))
	inject_at(&page_ids, insert_index, page)

	for page_id, position in page_ids {
		dsql.exec(conn, set_position, position, page_id) or_return
	}

	return nil
}

page_save_camera :: proc(page: i64, camera: [3]f64) -> Error {
	query :: `
		UPDATE pages
		SET cam_x = ?, cam_y = ?, zoom = ?
		WHERE id = ?`

	return dsql.exec(conn, query, camera.x, camera.y, camera.z, page)
}

// Later than every other page, so pages opened within a second keep their order.
page_set_opened :: proc(page: i64) -> Error {
	query :: `
		UPDATE pages
		SET opened_at = max(?, (SELECT coalesce(max(opened_at), 0) + 1 FROM pages))
		WHERE id = ?`

	return dsql.exec(conn, query, now_unix(), page)
}

Page_Find :: struct {
	page, project:      i64,
	name, project_name: string,
	opened:             bool,
	pages:              int, // in its project
}

// Every page of every project, the last opened first.
page_find :: proc(allocator := context.allocator) -> ([dynamic]Page_Find, Error) {
	query :: `
		SELECT g.id AS page, g.name AS name, p.id AS project,
			coalesce(nullif(p.name, ''), 'Untitled project') AS project_name,
			g.opened_at IS NOT NULL AS opened,
			(SELECT count(*) FROM pages h WHERE h.project = p.id) AS pages
		FROM pages g
		JOIN projects p ON p.id = g.project
		ORDER BY g.opened_at DESC NULLS LAST, p.updated_at DESC, g.position, g.id`

	found := make([dynamic]Page_Find, allocator)
	err := dsql.select(conn, &found, query)
	return found, err
}
