package db

font_bytes :: proc(key: string, allocator := context.allocator) -> []u8 {
	query :: `
		SELECT bytes
		FROM fonts
		WHERE key = ?`

	stmt := prepare(query, key)
	defer sqlite3_finalize(stmt)

	if sqlite3_step(stmt) == SQLITE_ROW {
		return col_blob(stmt, 0, allocator)
	}

	return nil
}

font_exists :: proc(key: string) -> bool {
	query :: `
		SELECT 1
		FROM fonts
		WHERE key = ?`

	_, ok := one_int(query, key)
	return ok
}

custom_font_keys :: proc(allocator := context.allocator) -> [dynamic]string {
	query :: `
		SELECT key
		FROM fonts
		WHERE key LIKE 'custom/%'
		ORDER BY key`

	keys := make([dynamic]string, allocator)
	stmt := prepare(query)
	defer sqlite3_finalize(stmt)

	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&keys, col_text(stmt, 0, allocator))
	}

	return keys
}

put_font :: proc(key: string, bytes: []u8) {
	query :: `
		INSERT OR REPLACE INTO fonts (key, bytes)
		VALUES (?, ?)`

	exec(query, key, Blob(bytes))
}

delete_font :: proc(key: string) {
	query :: `
		DELETE FROM fonts
		WHERE key = ?`

	exec(query, key)
}

starred_fonts :: proc(allocator := context.allocator) -> [dynamic]string {
	query :: `
		SELECT family
		FROM starred_fonts
		ORDER BY position`

	families := make([dynamic]string, allocator)
	stmt := prepare(query)
	defer sqlite3_finalize(stmt)

	for sqlite3_step(stmt) == SQLITE_ROW {
		append(&families, col_text(stmt, 0, allocator))
	}

	return families
}

set_font_starred :: proc(family: string, on: bool) {
	add :: `
		INSERT OR IGNORE INTO starred_fonts (family, position)
		SELECT ?, coalesce(max(position) + 1, 0)
		FROM starred_fonts`
	remove :: `
		DELETE FROM starred_fonts
		WHERE family = ?`

	query := remove
	if on {
		query = add
	}

	exec(query, family)
}
