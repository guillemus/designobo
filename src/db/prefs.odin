package db

// pref_get is the value of key, "" when it's unset.
pref_get :: proc(key: string, allocator := context.allocator) -> string {
	query :: `
		SELECT value
		FROM prefs
		WHERE key = ?`

	value, _ := one_text(query, key, allocator = allocator)
	return value
}

pref_set :: proc(key, value: string) -> Error {
	query :: `
		INSERT OR REPLACE INTO prefs (key, value)
		VALUES (?, ?)`

	return exec(query, key, value)
}
