package db

import "core:fmt"

Project :: struct {
	id:         i64,
	name:       string,
	updated_at: i64,
	page:       i64,
	frames:     int,
	cover:      i64, // the chosen frame, else the first of the first page, 0 for none
	favorite:   bool,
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
	projects: [dynamic]Project,
	err: Error,
) {
	query :: `
		SELECT p.id, p.name, p.updated_at, p.page,
			(SELECT count(*) FROM frames f JOIN pages g ON g.id = f.page WHERE g.project = p.id),
			coalesce((SELECT f.id FROM frames f JOIN pages g ON g.id = f.page WHERE g.project = p.id
				AND f.id = p.cover_frame), (SELECT f.id FROM frames f JOIN pages g ON g.id = f.page
				WHERE g.project = p.id ORDER BY g.position, f.position, f.id LIMIT 1), 0),
			v.project IS NOT NULL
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

	projects = make([dynamic]Project, allocator)
	stmt := prepare(fmt.tprintf(query, favorites_join, order)) or_return
	defer sqlite3_finalize(stmt)

	for row(stmt, &err) {
		project := Project {
			id         = col_int(stmt, 0),
			name       = col_text(stmt, 1, allocator),
			updated_at = col_int(stmt, 2),
			page       = col_int(stmt, 3),
			frames     = int(col_int(stmt, 4)),
			cover      = col_int(stmt, 5),
			favorite   = col_int(stmt, 6) != 0,
		}
		append(&projects, project)
	}

	return
}

project_get :: proc(id: i64, allocator := context.allocator) -> (project: Project, err: Error) {
	query :: `
		SELECT name, page
		FROM projects
		WHERE id = ?`

	stmt := prepare(query, id) or_return
	defer sqlite3_finalize(stmt)

	first_row(stmt) or_return
	project = Project {
		id   = id,
		name = col_text(stmt, 0, allocator),
		page = col_int(stmt, 1),
	}

	return
}

project_count :: proc() -> int {
	query :: `
		SELECT count(*)
		FROM projects`

	count, _ := one_int(query)
	return int(count)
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
	project = insert(insert_project, name, now, now) or_return
	page = insert(insert_page, project) or_return
	err = exec(set_page, page, project)

	return
}

project_copy :: proc(id: i64) -> (project: i64, pages: map[i64]i64, err: Error) {
	insert_project :: `
		INSERT INTO projects (name, created_at, updated_at, page, rules, description)
		SELECT name || ' copy', ?, ?, 0, rules, description
		FROM projects
		WHERE id = ?`
	insert_page :: `
		INSERT INTO pages (project, name, position, cam_x, cam_y, zoom, rules, description)
		SELECT ?, name, position, cam_x, cam_y, zoom, rules, description
		FROM pages
		WHERE id = ?`

	now := now_unix()
	project = insert(insert_project, now, now, id) or_return
	source_pages := page_list(id, context.temp_allocator) or_return

	pages = make(map[i64]i64)
	for source_page in source_pages {
		pages[source_page.id] = insert(insert_page, project, source_page.id) or_return
	}

	return
}

project_set_cover :: proc(project, frame: i64) -> Error {
	query :: `
		UPDATE projects
		SET cover_frame = ?
		WHERE id = ?`

	return exec(query, frame, project)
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

	exec(delete_frames, id) or_return
	exec(delete_arrows, id) or_return
	exec(delete_pages, id) or_return
	exec(delete_favorite, id) or_return
	exec(project_delete, id) or_return
	return commit()
}

project_rename :: proc(id: i64, name: string) -> Error {
	query :: `
		UPDATE projects
		SET name = ?
		WHERE id = ?`

	return exec(query, name, id)
}

project_set_page :: proc(project, page: i64) -> Error {
	query :: `
		UPDATE projects
		SET page = ?
		WHERE id = ?`

	return exec(query, page, project)
}

project_touch :: proc(project: i64) -> Error {
	query :: `
		UPDATE projects
		SET updated_at = ?
		WHERE id = ?`

	return exec(query, now_unix(), project)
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

	return exec(fmt.tprintf(query, table, column), id)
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
	stmt := prepare(fmt.tprintf(others, table, column), id) or_return
	for row(stmt, &err) {
		append(&ids, col_int(stmt, 0))
	}
	sqlite3_finalize(stmt)
	if err != nil do return

	insert_index := clamp(to_index, 0, len(ids))
	inject_at(&ids, insert_index, id)

	update := fmt.tprintf(set_position, table, column)
	begin() or_return
	defer if err != nil do rollback()

	for listed_id, position in ids {
		exec(update, position, listed_id) or_return
	}

	return commit()
}
