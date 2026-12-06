package db

import "libs:dsql"

project_set_rules :: proc(project: i64, rules: string) -> Error {
	query :: `
		UPDATE projects
		SET rules = ?
		WHERE id = ?`

	return dsql.exec(conn, query, rules, project)
}

page_set_rules :: proc(page: i64, rules: string) -> Error {
	query :: `
		UPDATE pages
		SET rules = ?
		WHERE id = ?`

	return dsql.exec(conn, query, rules, page)
}

project_set_description :: proc(project: i64, description: string) -> Error {
	query :: `
		UPDATE projects
		SET description = ?
		WHERE id = ?`

	return dsql.exec(conn, query, description, project)
}

page_set_description :: proc(page: i64, description: string) -> Error {
	query :: `
		UPDATE pages
		SET description = ?
		WHERE id = ?`

	return dsql.exec(conn, query, description, page)
}
