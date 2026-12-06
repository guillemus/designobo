package db

import "libs:dsql"

// pref_get is the value of key, "" when it's unset.
pref_get :: proc(key: string, allocator := context.allocator) -> (string, Error) {
	query :: `
		SELECT coalesce(value, '')
		FROM prefs
		WHERE key = ?`

	value: string
	err := dsql.get(conn, &value, query, key, allocator = allocator)
	if err == .No_Rows do return "", nil

	return value, err
}

pref_set :: proc(key, value: string) -> Error {
	query :: `
		INSERT OR REPLACE INTO prefs (key, value)
		VALUES (?, ?)`

	return dsql.exec(conn, query, key, value)
}
