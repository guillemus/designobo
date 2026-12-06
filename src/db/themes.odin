package db

import "core:fmt"

Theme :: struct {
	id, rev, updated_at: i64,
	name:                string,
	guidelines:          string,
	projects:            int,
	favorite:            bool,
}

Theme_Var :: struct {
	name, light, dark: string,
}

theme_list :: proc(
	sort := Project_Sort.Name,
	favorites_only := false,
	allocator := context.allocator,
) -> [dynamic]Theme {
	query :: `
		SELECT t.id, t.name, t.rev, t.updated_at, t.guidelines,
			(SELECT count(*) FROM projects p WHERE p.theme = t.id),
			v.theme IS NOT NULL
		FROM themes t
		%s JOIN theme_favorites v ON v.theme = t.id
		ORDER BY %s`

	order := "t.name COLLATE NOCASE, t.id"
	if favorites_only {
		order = "v.position"
	} else if sort == .Edited {
		order = "t.updated_at DESC, t.id DESC"
	}

	favorites_join := "LEFT"
	if favorites_only do favorites_join = ""

	themes := make([dynamic]Theme, allocator)
	stmt := prepare(fmt.tprintf(query, favorites_join, order))
	defer sqlite3_finalize(stmt)

	for sqlite3_step(stmt) == SQLITE_ROW {
		row := theme_row(stmt, allocator)
		row.projects = int(col_int(stmt, 5))
		row.favorite = col_int(stmt, 6) != 0
		append(&themes, row)
	}

	return themes
}

theme_get :: proc(id: i64, allocator := context.allocator) -> (Theme, bool) {
	query :: `
		SELECT id, name, rev, updated_at, guidelines
		FROM themes
		WHERE id = ?`

	stmt := prepare(query, id)
	defer sqlite3_finalize(stmt)

	if sqlite3_step(stmt) == SQLITE_ROW do return theme_row(stmt, allocator), true

	return {}, false
}

theme_named :: proc(name: string, allocator := context.allocator) -> (Theme, bool) {
	query :: `
		SELECT id, name, rev, updated_at, guidelines
		FROM themes
		WHERE name = ? COLLATE NOCASE
		ORDER BY id
		LIMIT 1`

	stmt := prepare(query, name)
	defer sqlite3_finalize(stmt)

	if sqlite3_step(stmt) == SQLITE_ROW do return theme_row(stmt, allocator), true

	return {}, false
}

@(private = "file")
theme_row :: proc(stmt: ^Stmt, allocator := context.allocator) -> Theme {
	return Theme {
		id = col_int(stmt, 0),
		name = col_text(stmt, 1, allocator),
		rev = col_int(stmt, 2),
		updated_at = col_int(stmt, 3),
		guidelines = col_text(stmt, 4, allocator),
	}
}

theme_vars :: proc(theme: i64, allocator := context.allocator) -> [dynamic]Theme_Var {
	query :: `
		SELECT name, light, dark
		FROM theme_vars
		WHERE theme = ?
		ORDER BY name`

	vars := make([dynamic]Theme_Var, allocator)
	stmt := prepare(query, theme)
	defer sqlite3_finalize(stmt)

	for sqlite3_step(stmt) == SQLITE_ROW {
		value := Theme_Var {
			name  = col_text(stmt, 0, allocator),
			light = col_text(stmt, 1, allocator),
			dark  = col_text(stmt, 2, allocator),
		}
		append(&vars, value)
	}

	return vars
}

theme_create :: proc(name: string, vars: []Theme_Var, guidelines := "") -> i64 {
	query :: `
		INSERT INTO themes (name, rev, updated_at, guidelines)
		VALUES (?, ?, ?, ?)`

	id := insert(query, name, next_rev(), now_unix(), guidelines)
	for value in vars {
		theme_put_var(id, value)
	}

	return id
}

theme_rename :: proc(id: i64, name: string) {
	query :: `
		UPDATE themes
		SET name = ?
		WHERE id = ?`

	exec(query, name, id)
	theme_touch(id)
}

theme_set_guidelines :: proc(id: i64, guidelines: string) {
	query :: `
		UPDATE themes
		SET guidelines = ?
		WHERE id = ?`

	exec(query, guidelines, id)
	theme_touch(id)
}

theme_set_var :: proc(theme: i64, value: Theme_Var) {
	theme_put_var(theme, value)
	theme_touch(theme)
}

theme_delete_var :: proc(theme: i64, name: string) {
	query :: `
		DELETE FROM theme_vars
		WHERE theme = ? AND name = ?`

	exec(query, theme, name)
	theme_touch(theme)
}

theme_delete :: proc(id: i64) {
	unset_projects :: `
		UPDATE projects
		SET theme = NULL
		WHERE theme = ?`
	delete_vars :: `
		DELETE FROM theme_vars
		WHERE theme = ?`
	delete_favorite :: `
		DELETE FROM theme_favorites
		WHERE theme = ?`
	theme_delete :: `
		DELETE FROM themes
		WHERE id = ?`

	exec(unset_projects, id)
	exec(delete_vars, id)
	exec(delete_favorite, id)
	exec(theme_delete, id)
}

theme_set_favorite :: proc(theme: i64, on: bool) {
	set_in_order("theme_favorites", "theme", theme, on)
}

theme_move_favorite :: proc(theme: i64, to_index: int) {
	move_in_order("theme_favorites", "theme", theme, to_index)
}

project_theme :: proc(project: i64) -> i64 {
	query :: `
		SELECT coalesce(theme, 0)
		FROM projects
		WHERE id = ?`

	theme, _ := one_int(query, project)
	return theme
}

project_set_theme :: proc(project, theme: i64) {
	query :: `
		UPDATE projects
		SET theme = ?
		WHERE id = ?`

	if theme == 0 {
		exec(query, nil, project)
	} else {
		exec(query, theme, project)
	}
}

@(private = "file")
theme_put_var :: proc(theme: i64, value: Theme_Var) {
	query :: `
		INSERT OR REPLACE INTO theme_vars (theme, name, light, dark)
		VALUES (?, ?, ?, ?)`

	exec(query, theme, value.name, value.light, value.dark)
}

@(private = "file")
theme_touch :: proc(id: i64) {
	query :: `
		UPDATE themes
		SET rev = ?, updated_at = ?
		WHERE id = ?`

	exec(query, next_rev(), now_unix(), id)
}
