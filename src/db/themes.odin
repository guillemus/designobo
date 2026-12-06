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
) -> (
	themes: [dynamic]Theme,
	err: Error,
) {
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

	themes = make([dynamic]Theme, allocator)
	stmt := prepare(fmt.tprintf(query, favorites_join, order)) or_return
	defer sqlite3_finalize(stmt)

	for row(stmt, &err) {
		theme := theme_row(stmt, allocator)
		theme.projects = int(col_int(stmt, 5))
		theme.favorite = col_int(stmt, 6) != 0
		append(&themes, theme)
	}

	return
}

theme_get :: proc(id: i64, allocator := context.allocator) -> (theme: Theme, err: Error) {
	query :: `
		SELECT id, name, rev, updated_at, guidelines
		FROM themes
		WHERE id = ?`

	stmt := prepare(query, id) or_return
	defer sqlite3_finalize(stmt)

	first_row(stmt) or_return
	return theme_row(stmt, allocator), nil
}

theme_named :: proc(name: string, allocator := context.allocator) -> (theme: Theme, err: Error) {
	query :: `
		SELECT id, name, rev, updated_at, guidelines
		FROM themes
		WHERE name = ? COLLATE NOCASE
		ORDER BY id
		LIMIT 1`

	stmt := prepare(query, name) or_return
	defer sqlite3_finalize(stmt)

	first_row(stmt) or_return
	return theme_row(stmt, allocator), nil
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

theme_vars :: proc(
	theme: i64,
	allocator := context.allocator,
) -> (
	vars: [dynamic]Theme_Var,
	err: Error,
) {
	query :: `
		SELECT name, light, dark
		FROM theme_vars
		WHERE theme = ?
		ORDER BY name`

	vars = make([dynamic]Theme_Var, allocator)
	stmt := prepare(query, theme) or_return
	defer sqlite3_finalize(stmt)

	for row(stmt, &err) {
		value := Theme_Var {
			name  = col_text(stmt, 0, allocator),
			light = col_text(stmt, 1, allocator),
			dark  = col_text(stmt, 2, allocator),
		}
		append(&vars, value)
	}

	return
}

theme_create :: proc(name: string, vars: []Theme_Var, guidelines := "") -> (id: i64, err: Error) {
	query :: `
		INSERT INTO themes (name, rev, updated_at, guidelines)
		VALUES (?, ?, ?, ?)`

	rev := next_rev() or_return
	id = insert(query, name, rev, now_unix(), guidelines) or_return
	for value in vars {
		theme_put_var(id, value) or_return
	}

	return
}

theme_rename :: proc(id: i64, name: string) -> Error {
	query :: `
		UPDATE themes
		SET name = ?
		WHERE id = ?`

	exec(query, name, id) or_return
	return theme_touch(id)
}

theme_set_guidelines :: proc(id: i64, guidelines: string) -> Error {
	query :: `
		UPDATE themes
		SET guidelines = ?
		WHERE id = ?`

	exec(query, guidelines, id) or_return
	return theme_touch(id)
}

theme_set_var :: proc(theme: i64, value: Theme_Var) -> Error {
	theme_put_var(theme, value) or_return
	return theme_touch(theme)
}

theme_delete_var :: proc(theme: i64, name: string) -> Error {
	query :: `
		DELETE FROM theme_vars
		WHERE theme = ? AND name = ?`

	exec(query, theme, name) or_return
	return theme_touch(theme)
}

theme_delete :: proc(id: i64) -> Error {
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

	exec(unset_projects, id) or_return
	exec(delete_vars, id) or_return
	exec(delete_favorite, id) or_return
	return exec(theme_delete, id)
}

theme_set_favorite :: proc(theme: i64, on: bool) -> Error {
	return set_in_order("theme_favorites", "theme", theme, on)
}

theme_move_favorite :: proc(theme: i64, to_index: int) -> Error {
	return move_in_order("theme_favorites", "theme", theme, to_index)
}

// project_theme is project's theme, 0 for none.
project_theme :: proc(project: i64) -> i64 {
	query :: `
		SELECT coalesce(theme, 0)
		FROM projects
		WHERE id = ?`

	theme, _ := one_int(query, project)
	return theme
}

project_set_theme :: proc(project, theme: i64) -> Error {
	query :: `
		UPDATE projects
		SET theme = ?
		WHERE id = ?`

	if theme == 0 do return exec(query, nil, project)

	return exec(query, theme, project)
}

@(private = "file")
theme_put_var :: proc(theme: i64, value: Theme_Var) -> Error {
	query :: `
		INSERT OR REPLACE INTO theme_vars (theme, name, light, dark)
		VALUES (?, ?, ?, ?)`

	return exec(query, theme, value.name, value.light, value.dark)
}

@(private = "file")
theme_touch :: proc(id: i64) -> Error {
	query :: `
		UPDATE themes
		SET rev = ?, updated_at = ?
		WHERE id = ?`

	rev := next_rev() or_return
	return exec(query, rev, now_unix(), id)
}
