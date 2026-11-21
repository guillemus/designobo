package db

pref_get :: proc(key: string, allocator := context.allocator) -> string {
	query :: `
		SELECT value
		FROM prefs
		WHERE key = ?`

	stmt := prepare(query, key)
	defer sqlite3_finalize(stmt)

	if sqlite3_step(stmt) == SQLITE_ROW {
		return col_text(stmt, 0, allocator)
	}

	return ""
}

pref_set :: proc(key, value: string) {
	query :: `
		INSERT OR REPLACE INTO prefs (key, value)
		VALUES (?, ?)`

	exec(query, key, value)
}

seed :: proc(script: string) {
	exec(script)
}
