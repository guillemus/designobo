package db

import "core:fmt"
import "libs:dsql"

// A theme's row with what the themes page shows about it.
Theme :: struct {
	using row: Theme_Row,
	projects:  int,
	favorite:  bool,
}

Theme_Var :: struct {
	name, light, dark: string,
}

theme_list :: proc(
	sort := Project_Sort.Name,
	favorites_only := false,
	allocator := context.allocator,
) -> (
	[dynamic]Theme,
	Error,
) {
	query :: `
		SELECT t.id, t.name, t.rev, t.updated_at, t.guidelines,
			(SELECT count(*) FROM projects p WHERE p.theme = t.id) AS projects,
			v.theme IS NOT NULL AS favorite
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
	err := dsql.select(conn, &themes, fmt.tprintf(query, favorites_join, order))
	return themes, err
}

theme_get :: proc(id: i64, allocator := context.allocator) -> (Theme_Row, Error) {
	query :: `
		SELECT id, name, rev, updated_at, guidelines
		FROM themes
		WHERE id = ?`

	theme: Theme_Row
	err := dsql.get(conn, &theme, query, id, allocator = allocator)
	return theme, err
}

theme_named :: proc(name: string, allocator := context.allocator) -> (Theme_Row, Error) {
	query :: `
		SELECT id, name, rev, updated_at, guidelines
		FROM themes
		WHERE name = ? COLLATE NOCASE
		ORDER BY id
		LIMIT 1`

	theme: Theme_Row
	err := dsql.get(conn, &theme, query, name, allocator = allocator)
	return theme, err
}

theme_vars :: proc(theme: i64, allocator := context.allocator) -> ([dynamic]Theme_Var, Error) {
	query :: `
		SELECT name, light, dark
		FROM theme_vars
		WHERE theme = ?
		ORDER BY name`

	vars := make([dynamic]Theme_Var, allocator)
	err := dsql.select(conn, &vars, query, theme)
	return vars, err
}

theme_create :: proc(name: string, vars: []Theme_Var, guidelines := "") -> (id: i64, err: Error) {
	query :: `
		INSERT INTO themes (name, rev, updated_at, guidelines)
		VALUES (?, ?, ?, ?)`

	rev := next_rev() or_return
	id = dsql.insert(conn, query, name, rev, now_unix(), guidelines) or_return
	for value in vars {
		theme_put_var(id, value) or_return
	}

	return id, nil
}

theme_rename :: proc(id: i64, name: string) -> Error {
	query :: `
		UPDATE themes
		SET name = ?
		WHERE id = ?`

	dsql.exec(conn, query, name, id) or_return
	return theme_touch(id)
}

theme_set_guidelines :: proc(id: i64, guidelines: string) -> Error {
	query :: `
		UPDATE themes
		SET guidelines = ?
		WHERE id = ?`

	dsql.exec(conn, query, guidelines, id) or_return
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

	dsql.exec(conn, query, theme, name) or_return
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

	dsql.exec(conn, unset_projects, id) or_return
	dsql.exec(conn, delete_vars, id) or_return
	dsql.exec(conn, delete_favorite, id) or_return
	return dsql.exec(conn, theme_delete, id)
}

theme_set_favorite :: proc(theme: i64, on: bool) -> Error {
	return set_in_order("theme_favorites", "theme", theme, on)
}

theme_move_favorite :: proc(theme: i64, to_index: int) -> Error {
	return move_in_order("theme_favorites", "theme", theme, to_index)
}

project_set_theme :: proc(project, theme: i64) -> Error {
	query :: `
		UPDATE projects
		SET theme = nullif(?, 0)
		WHERE id = ?`

	return dsql.exec(conn, query, theme, project)
}

@(private = "file")
theme_put_var :: proc(theme: i64, value: Theme_Var) -> Error {
	query :: `
		INSERT OR REPLACE INTO theme_vars (theme, name, light, dark)
		VALUES (?, ?, ?, ?)`

	return dsql.exec(conn, query, theme, value.name, value.light, value.dark)
}

@(private = "file")
theme_touch :: proc(id: i64) -> Error {
	query :: `
		UPDATE themes
		SET rev = ?, updated_at = ?
		WHERE id = ?`

	rev := next_rev() or_return
	return dsql.exec(conn, query, rev, now_unix(), id)
}
