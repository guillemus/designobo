package db

Theme :: struct {
	id, rev, updated_at: i64,
	name:                string,
	guidelines:          string,
}

Theme_Var :: struct {
	name, light, dark: string,
}

list_themes :: proc(allocator := context.allocator) -> [dynamic]Theme {
	query :: `
		SELECT id, name, rev, updated_at, guidelines
		FROM themes
		ORDER BY name COLLATE NOCASE, id`

	themes := make([dynamic]Theme, allocator)
	stmt := prepare(query)
	defer sqlite3_finalize(stmt)

	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&themes, theme_row(stmt, allocator))
	}

	return themes
}

get_theme :: proc(id: i64, allocator := context.allocator) -> (Theme, bool) {
	query :: `
		SELECT id, name, rev, updated_at, guidelines
		FROM themes
		WHERE id = ?`

	stmt := prepare(query, id)
	defer sqlite3_finalize(stmt)

	if sqlite3_step(stmt) == SQLITE_ROW {
		return theme_row(stmt, allocator), true
	}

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

	if sqlite3_step(stmt) == SQLITE_ROW {
		return theme_row(stmt, allocator), true
	}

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

create_theme :: proc(name: string, vars: []Theme_Var, guidelines := "") -> i64 {
	query :: `
		INSERT INTO themes (name, rev, updated_at, guidelines)
		VALUES (?, ?, ?, ?)`

	id := insert(query, name, next_rev(), now_unix(), guidelines)
	for value in vars {
		put_theme_var(id, value)
	}

	return id
}

rename_theme :: proc(id: i64, name: string) {
	query :: `
		UPDATE themes
		SET name = ?
		WHERE id = ?`

	exec(query, name, id)
	touch_theme(id)
}

set_theme_guidelines :: proc(id: i64, guidelines: string) {
	query :: `
		UPDATE themes
		SET guidelines = ?
		WHERE id = ?`

	exec(query, guidelines, id)
	touch_theme(id)
}

set_theme_var :: proc(theme: i64, value: Theme_Var) {
	put_theme_var(theme, value)
	touch_theme(theme)
}

delete_theme_var :: proc(theme: i64, name: string) {
	query :: `
		DELETE FROM theme_vars
		WHERE theme = ? AND name = ?`

	exec(query, theme, name)
	touch_theme(theme)
}

delete_theme :: proc(id: i64) {
	unset_projects :: `
		UPDATE projects
		SET theme = NULL
		WHERE theme = ?`
	delete_vars :: `
		DELETE FROM theme_vars
		WHERE theme = ?`
	delete_theme :: `
		DELETE FROM themes
		WHERE id = ?`

	exec(unset_projects, id)
	exec(delete_vars, id)
	exec(delete_theme, id)
}

project_theme :: proc(project: i64) -> i64 {
	query :: `
		SELECT coalesce(theme, 0)
		FROM projects
		WHERE id = ?`

	theme, _ := one_int(query, project)
	return theme
}

set_project_theme :: proc(project, theme: i64) {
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
put_theme_var :: proc(theme: i64, value: Theme_Var) {
	query :: `
		INSERT OR REPLACE INTO theme_vars (theme, name, light, dark)
		VALUES (?, ?, ?, ?)`

	exec(query, theme, value.name, value.light, value.dark)
}

@(private = "file")
touch_theme :: proc(id: i64) {
	query :: `
		UPDATE themes
		SET rev = ?, updated_at = ?
		WHERE id = ?`

	exec(query, next_rev(), now_unix(), id)
}
