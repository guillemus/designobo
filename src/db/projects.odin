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
list_projects :: proc(
	sort := Project_Sort.Edited,
	favorites_only := false,
	allocator := context.allocator,
) -> [dynamic]Project {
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

	order :=
		favorites_only ? "v.position" : sort == .Name ? "p.name COLLATE NOCASE, p.id" : "p.updated_at DESC, p.id DESC"

	out := make([dynamic]Project, allocator)
	s := prepare(fmt.tprintf(query, favorites_only ? "" : "LEFT", order))
	defer sqlite3_finalize(s)

	for sqlite3_step(s) == SQLITE_ROW {
		append(
			&out,
			Project {
				col_int(s, 0),
				col_text(s, 1, allocator),
				col_int(s, 2),
				col_int(s, 3),
				int(col_int(s, 4)),
				col_int(s, 5),
				col_int(s, 6) != 0,
			},
		)
	}

	return out
}

get_project :: proc(id: i64, allocator := context.allocator) -> (Project, bool) {
	query :: `
		SELECT name, page
		FROM projects
		WHERE id = ?`

	s := prepare(query, id)
	defer sqlite3_finalize(s)
	if sqlite3_step(s) != SQLITE_ROW do return {}, false
	return Project{id = id, name = col_text(s, 0, allocator), page = col_int(s, 1)}, true
}

project_count :: proc() -> int {
	query :: `
		SELECT count(*)
		FROM projects`

	n, _ := one_int(query)
	return int(n)
}

create_project :: proc(name: string) -> (project, page: i64) {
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

	t := now_unix()
	project = insert(insert_project, name, t, t)
	page = insert(insert_page, project)
	exec(set_page, page, project)
	return
}

copy_project :: proc(id: i64) -> (project: i64, pages: map[i64]i64) {
	insert_project :: `
		INSERT INTO projects (name, created_at, updated_at, page)
		SELECT name || ' copy', ?, ?, 0
		FROM projects
		WHERE id = ?`
	insert_page :: `
		INSERT INTO pages (project, name, position, cam_x, cam_y, zoom)
		SELECT ?, name, position, cam_x, cam_y, zoom
		FROM pages
		WHERE id = ?`

	t := now_unix()
	project = insert(insert_project, t, t, id)
	pages = make(map[i64]i64)
	for pg in list_pages(id, context.temp_allocator) do pages[pg.id] = insert(insert_page, project, pg.id)
	return
}

set_cover :: proc(project, frame: i64) {
	query :: `
		UPDATE projects
		SET cover_frame = ?
		WHERE id = ?`

	exec(query, frame, project)
}

delete_project :: proc(id: i64) {
	delete_changes :: `
		DELETE FROM state_changes
		WHERE frame IN (SELECT f.id FROM frames f JOIN pages g ON g.id = f.page WHERE g.project = ?)`
	delete_states :: `
		DELETE FROM states
		WHERE frame IN (SELECT f.id FROM frames f JOIN pages g ON g.id = f.page WHERE g.project = ?)`
	delete_frames :: `
		DELETE FROM frames
		WHERE page IN (SELECT id FROM pages WHERE project = ?)`
	delete_arrows :: `
		DELETE FROM arrows
		WHERE page IN (SELECT id FROM pages WHERE project = ?)`
	delete_pages :: `
		DELETE FROM pages
		WHERE project = ?`
	delete_comments :: `
		DELETE FROM comments
		WHERE project = ?`
	delete_favorite :: `
		DELETE FROM favorites
		WHERE project = ?`
	delete_project :: `
		DELETE FROM projects
		WHERE id = ?`

	begin()
	exec(delete_changes, id)
	exec(delete_states, id)
	exec(delete_frames, id)
	exec(delete_arrows, id)
	exec(delete_pages, id)
	exec(delete_comments, id)
	exec(delete_favorite, id)
	exec(delete_project, id)
	commit()
}

rename_project :: proc(id: i64, name: string) {
	query :: `
		UPDATE projects
		SET name = ?
		WHERE id = ?`

	exec(query, name, id)
}

set_project_page :: proc(project, page: i64) {
	query :: `
		UPDATE projects
		SET page = ?
		WHERE id = ?`

	exec(query, page, project)
}

project_touch :: proc(project: i64) {
	query :: `
		UPDATE projects
		SET updated_at = ?
		WHERE id = ?`

	exec(query, now_unix(), project)
}

set_favorite :: proc(project: i64, on: bool) {
	add :: `
		INSERT OR IGNORE INTO favorites (project, position)
		SELECT ?, coalesce(max(position) + 1, 0)
		FROM favorites`
	remove :: `
		DELETE FROM favorites
		WHERE project = ?`

	exec(on ? add : remove, project)
}

// Puts favorite project at index to among the favorites.
move_favorite :: proc(project: i64, to: int) {
	others :: `
		SELECT project
		FROM favorites
		WHERE project != ?
		ORDER BY position`
	set_position :: `
		UPDATE favorites
		SET position = ?
		WHERE project = ?`

	ids := make([dynamic]i64, context.temp_allocator)
	s := prepare(others, project)
	for sqlite3_step(s) == SQLITE_ROW do append(&ids, col_int(s, 0))
	sqlite3_finalize(s)

	inject_at(&ids, clamp(to, 0, len(ids)), project)
	begin()
	for id, i in ids do exec(set_position, i, id)
	commit()
}
