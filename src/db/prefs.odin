package db

pref_get :: proc(key: string, allocator := context.allocator) -> string {
	query :: `
		SELECT value
		FROM prefs
		WHERE key = ?`

	s := prepare(query, key)
	defer sqlite3_finalize(s)
	if sqlite3_step(s) == SQLITE_ROW do return col_text(s, 0, allocator)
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
