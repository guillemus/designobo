package db

import "libs:dsql"

font_bytes :: proc(key: string, allocator := context.allocator) -> ([]u8, Error) {
	query :: `
		SELECT bytes
		FROM fonts
		WHERE key = ?`

	bytes: []u8
	err := dsql.get(conn, &bytes, query, key, allocator = allocator)
	return bytes, err
}

font_exists :: proc(key: string) -> (bool, Error) {
	query :: `
		SELECT count(*)
		FROM fonts
		WHERE key = ?`

	count: int
	err := dsql.get(conn, &count, query, key)
	return count > 0, err
}

font_custom_keys :: proc(allocator := context.allocator) -> ([dynamic]string, Error) {
	query :: `
		SELECT key
		FROM fonts
		WHERE key LIKE 'custom/%'
		ORDER BY key`

	keys := make([dynamic]string, allocator)
	err := dsql.select(conn, &keys, query)
	return keys, err
}

font_put :: proc(key: string, bytes: []u8) -> Error {
	query :: `
		INSERT OR REPLACE INTO fonts (key, bytes)
		VALUES (?, ?)`

	return dsql.exec(conn, query, key, bytes)
}

font_delete :: proc(key: string) -> Error {
	query :: `
		DELETE FROM fonts
		WHERE key = ?`

	return dsql.exec(conn, query, key)
}

font_list_starred :: proc(allocator := context.allocator) -> ([dynamic]string, Error) {
	query :: `
		SELECT family
		FROM starred_fonts
		ORDER BY position`

	families := make([dynamic]string, allocator)
	err := dsql.select(conn, &families, query)
	return families, err
}

font_set_starred :: proc(family: string, on: bool) -> Error {
	add :: `
		INSERT OR IGNORE INTO starred_fonts (family, position)
		SELECT ?, coalesce(max(position) + 1, 0)
		FROM starred_fonts`
	remove :: `
		DELETE FROM starred_fonts
		WHERE family = ?`

	query := remove
	if on do query = add

	return dsql.exec(conn, query, family)
}
