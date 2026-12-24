package db

import "core:fmt"
import "libs:dsql"

// A project's row with what the projects page shows about it.
Project :: struct {
	using row: Project_Row,
	frames:    int,
	cover:     i64, // the chosen frame, else the first of the first page, 0 for none
	favorite:  bool,
}

Project_Sort :: enum {
	Edited,
	Name,
}

// Projects by sort; favorites_only gives the starred ones in their dragged order.
project_list :: proc(
	sort := Project_Sort.Edited,
	favorites_only := false,
	allocator := context.allocator,
) -> (
	[dynamic]Project,
	Error,
) {
	query :: `
		SELECT p.id, p.name, p.created_at, p.updated_at, p.page, p.cover_frame, p.theme, p.rules,
			p.description,
			(SELECT count(*) FROM frames f JOIN pages g ON g.id = f.page WHERE g.project = p.id) AS frames,
			coalesce((SELECT f.id FROM frames f JOIN pages g ON g.id = f.page WHERE g.project = p.id
				AND f.id = p.cover_frame), (SELECT f.id FROM frames f JOIN pages g ON g.id = f.page
				WHERE g.project = p.id ORDER BY g.position, f.position, f.id LIMIT 1), 0) AS cover,
			v.project IS NOT NULL AS favorite
		FROM projects p
		%s JOIN favorites v ON v.project = p.id
		ORDER BY %s`

	order := "p.updated_at DESC, p.id DESC"
	if favorites_only {
		order = "v.position"
	} else if sort == .Name {
		order = "p.name COLLATE NOCASE, p.id"
	}

	favorites_join := "LEFT"
	if favorites_only do favorites_join = ""

	projects := make([dynamic]Project, allocator)
	err := dsql.select(conn, &projects, fmt.tprintf(query, favorites_join, order))
	return projects, err
}

project_get :: proc(id: i64, allocator := context.allocator) -> (Project_Row, Error) {
	query :: `
		SELECT id, name, created_at, updated_at, page, cover_frame, theme, rules, description
		FROM projects
		WHERE id = ?`

	project: Project_Row
	err := dsql.get(conn, &project, query, id, allocator = allocator)
	return project, err
}

project_create :: proc(name: string) -> (project, page: i64, err: Error) {
	insert_project :: `
		INSERT INTO projects (name, created_at, updated_at, page)
		VALUES (?, ?, ?, 0)`
	insert_page :: `
		INSERT INTO pages (project, name, position)
		VALUES (?, 'Page 1', 0)`
	set_page :: `
		UPDATE projects
		SET page = ?
		WHERE id = ?`

	now := now_unix()
	project = dsql.insert(conn, insert_project, name, now, now) or_return
	page = dsql.insert(conn, insert_page, project) or_return
	dsql.exec(conn, set_page, page, project) or_return

	return project, page, nil
}

project_copy :: proc(id: i64) -> (project: i64, pages: map[i64]i64, err: Error) {
	insert_project :: `
		INSERT INTO projects (name, created_at, updated_at, page, theme, rules, description)
		SELECT name || ' copy', ?, ?, 0, theme, rules, description
		FROM projects
		WHERE id = ?`
	insert_page :: `
		INSERT INTO pages (project, name, position, cam_x, cam_y, zoom, rules, description)
		SELECT ?, name, position, cam_x, cam_y, zoom, rules, description
		FROM pages
		WHERE id = ?`

	_ = project_get(id, context.temp_allocator) or_return

	now := now_unix()
	project = dsql.insert(conn, insert_project, now, now, id) or_return
	source_pages := page_list(id, context.temp_allocator) or_return

	pages = make(map[i64]i64)
	for source_page in source_pages {
		pages[source_page.id] = dsql.insert(conn, insert_page, project, source_page.id) or_return
	}

	return project, pages, nil
}

project_set_cover :: proc(project, frame: i64) -> Error {
	query :: `
		UPDATE projects
		SET cover_frame = ?
		WHERE id = ?`

	return dsql.exec(conn, query, frame, project)
}

project_delete :: proc(id: i64) -> (err: Error) {
	delete_frames :: `
		DELETE FROM frames
		WHERE page IN (SELECT id FROM pages WHERE project = ?)`
	delete_arrows :: `
		DELETE FROM arrows
		WHERE page IN (SELECT id FROM pages WHERE project = ?)`
	delete_pages :: `
		DELETE FROM pages
		WHERE project = ?`
	delete_favorite :: `
		DELETE FROM favorites
		WHERE project = ?`
	project_delete :: `
		DELETE FROM projects
		WHERE id = ?`

	begin() or_return
	defer if err != nil do rollback()

	pages := page_list(id, context.temp_allocator) or_return
	for page in pages {
		page_drop_images(page.id) or_return
		page_drop_links(page.id) or_return
		page_drop_videos(page.id) or_return
	}

	dsql.exec(conn, delete_frames, id) or_return
	dsql.exec(conn, delete_arrows, id) or_return
	dsql.exec(conn, delete_pages, id) or_return
	dsql.exec(conn, delete_favorite, id) or_return
	dsql.exec(conn, project_delete, id) or_return
	return commit()
}

project_rename :: proc(id: i64, name: string) -> Error {
	query :: `
		UPDATE projects
		SET name = ?
		WHERE id = ?`

	return dsql.exec(conn, query, name, id)
}

project_set_page :: proc(project, page: i64) -> Error {
	query :: `
		UPDATE projects
		SET page = ?
		WHERE id = ?`

	return dsql.exec(conn, query, page, project)
}

project_touch :: proc(project: i64) -> Error {
	query :: `
		UPDATE projects
		SET updated_at = ?
		WHERE id = ?`

	return dsql.exec(conn, query, now_unix(), project)
}

project_set_favorite :: proc(project: i64, on: bool) -> Error {
	return set_in_order("favorites", "project", project, on)
}

@(private)
set_in_order :: proc(table, column: string, id: i64, on: bool) -> Error {
	add :: `
		INSERT OR IGNORE INTO %[0]s (%[1]s, position)
		SELECT ?, coalesce(max(position) + 1, 0)
		FROM %[0]s`
	remove :: `
		DELETE FROM %[0]s
		WHERE %[1]s = ?`

	query := remove
	if on do query = add

	return dsql.exec(conn, fmt.tprintf(query, table, column), id)
}

// Puts favorite project at index to_index among the favorites.
project_move_favorite :: proc(project: i64, to_index: int) -> Error {
	return move_in_order("favorites", "project", project, to_index)
}

@(private)
move_in_order :: proc(table, column: string, id: i64, to_index: int) -> (err: Error) {
	others :: `
		SELECT %[1]s
		FROM %[0]s
		WHERE %[1]s != ?
		ORDER BY position`
	set_position :: `
		UPDATE %[0]s
		SET position = ?
		WHERE %[1]s = ?`

	ids := make([dynamic]i64, context.temp_allocator)
	dsql.select(conn, &ids, fmt.tprintf(others, table, column), id) or_return

	insert_index := clamp(to_index, 0, len(ids))
	inject_at(&ids, insert_index, id)

	update := fmt.tprintf(set_position, table, column)
	begin() or_return
	defer if err != nil do rollback()

	for listed_id, position in ids {
		dsql.exec(conn, update, position, listed_id) or_return
	}

	return commit()
}
