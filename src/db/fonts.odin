package db

font_bytes :: proc(key: string, allocator := context.allocator) -> []u8 {
	query :: `
		SELECT bytes
		FROM fonts
		WHERE key = ?`

	s := prepare(query, key)
	defer sqlite3_finalize(s)
	if sqlite3_step(s) == SQLITE_ROW do return col_blob(s, 0, allocator)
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

	out := make([dynamic]string, allocator)
	s := prepare(query)
	defer sqlite3_finalize(s)

	for sqlite3_step(s) == SQLITE_ROW do append(&out, col_text(s, 0, allocator))
	return out
}

put_font :: proc(key: string, bytes: []u8) {
	query :: `
		INSERT OR REPLACE INTO fonts (key, bytes)
		VALUES (?, ?)`

	exec(query, key, Blob(bytes))
}
