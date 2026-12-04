package db

project_rules :: proc(project: i64, allocator := context.allocator) -> string {
	query :: `
		SELECT rules
		FROM projects
		WHERE id = ?`

	return one_text(query, project, allocator)
}

page_rules :: proc(page: i64, allocator := context.allocator) -> string {
	query :: `
		SELECT rules
		FROM pages
		WHERE id = ?`

	return one_text(query, page, allocator)
}

set_project_rules :: proc(project: i64, rules: string) {
	query :: `
		UPDATE projects
		SET rules = ?
		WHERE id = ?`

	exec(query, rules, project)
}

set_page_rules :: proc(page: i64, rules: string) {
	query :: `
		UPDATE pages
		SET rules = ?
		WHERE id = ?`

	exec(query, rules, page)
}

project_description :: proc(project: i64, allocator := context.allocator) -> string {
	query :: `
		SELECT description
		FROM projects
		WHERE id = ?`

	return one_text(query, project, allocator)
}

page_description :: proc(page: i64, allocator := context.allocator) -> string {
	query :: `
		SELECT description
		FROM pages
		WHERE id = ?`

	return one_text(query, page, allocator)
}

set_project_description :: proc(project: i64, description: string) {
	query :: `
		UPDATE projects
		SET description = ?
		WHERE id = ?`

	exec(query, description, project)
}

set_page_description :: proc(page: i64, description: string) {
	query :: `
		UPDATE pages
		SET description = ?
		WHERE id = ?`

	exec(query, description, page)
}

@(private = "file")
one_text :: proc(query: string, id: i64, allocator := context.allocator) -> string {
	stmt := prepare(query, id)
	defer sqlite3_finalize(stmt)

	if sqlite3_step(stmt) != SQLITE_ROW do return ""
	return col_text(stmt, 0, allocator)
}
