package db

project_rules :: proc(project: i64, allocator := context.allocator) -> string {
	query :: `
		SELECT rules
		FROM projects
		WHERE id = ?`

	text, _ := one_text(query, project, allocator = allocator)
	return text
}

page_rules :: proc(page: i64, allocator := context.allocator) -> string {
	query :: `
		SELECT rules
		FROM pages
		WHERE id = ?`

	text, _ := one_text(query, page, allocator = allocator)
	return text
}

project_set_rules :: proc(project: i64, rules: string) -> Error {
	query :: `
		UPDATE projects
		SET rules = ?
		WHERE id = ?`

	return exec(query, rules, project)
}

page_set_rules :: proc(page: i64, rules: string) -> Error {
	query :: `
		UPDATE pages
		SET rules = ?
		WHERE id = ?`

	return exec(query, rules, page)
}

project_description :: proc(project: i64, allocator := context.allocator) -> string {
	query :: `
		SELECT description
		FROM projects
		WHERE id = ?`

	text, _ := one_text(query, project, allocator = allocator)
	return text
}

page_description :: proc(page: i64, allocator := context.allocator) -> string {
	query :: `
		SELECT description
		FROM pages
		WHERE id = ?`

	text, _ := one_text(query, page, allocator = allocator)
	return text
}

project_set_description :: proc(project: i64, description: string) -> Error {
	query :: `
		UPDATE projects
		SET description = ?
		WHERE id = ?`

	return exec(query, description, project)
}

page_set_description :: proc(page: i64, description: string) -> Error {
	query :: `
		UPDATE pages
		SET description = ?
		WHERE id = ?`

	return exec(query, description, page)
}
