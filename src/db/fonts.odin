package db

font_bytes :: proc(key: string, allocator := context.allocator) -> (bytes: []u8, err: Error) {
	query :: `
		SELECT bytes
		FROM fonts
		WHERE key = ?`

	stmt := prepare(query, key) or_return
	defer sqlite3_finalize(stmt)

	first_row(stmt) or_return
	return col_blob(stmt, 0, allocator), nil
}

font_exists :: proc(key: string) -> bool {
	query :: `
		SELECT 1
		FROM fonts
		WHERE key = ?`

	_, err := one_int(query, key)
	return err == nil
}

font_custom_keys :: proc(allocator := context.allocator) -> (keys: [dynamic]string, err: Error) {
	query :: `
		SELECT key
		FROM fonts
		WHERE key LIKE 'custom/%'
		ORDER BY key`

	keys = make([dynamic]string, allocator)
	stmt := prepare(query) or_return
	defer sqlite3_finalize(stmt)

	for row(stmt, &err) {
		append(&keys, col_text(stmt, 0, allocator))
	}

	return
}

font_put :: proc(key: string, bytes: []u8) -> Error {
	query :: `
		INSERT OR REPLACE INTO fonts (key, bytes)
		VALUES (?, ?)`

	return exec(query, key, Blob(bytes))
}

font_delete :: proc(key: string) -> Error {
	query :: `
		DELETE FROM fonts
		WHERE key = ?`

	return exec(query, key)
}

font_list_starred :: proc(
	allocator := context.allocator,
) -> (
	families: [dynamic]string,
	err: Error,
) {
	query :: `
		SELECT family
		FROM starred_fonts
		ORDER BY position`

	families = make([dynamic]string, allocator)
	stmt := prepare(query) or_return
	defer sqlite3_finalize(stmt)

	for row(stmt, &err) {
		append(&families, col_text(stmt, 0, allocator))
	}

	return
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

	return exec(query, family)
}
