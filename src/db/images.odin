package db

import "core:strings"

put_image :: proc(sha: string, bytes: []u8) {
	query :: `
		INSERT OR IGNORE INTO images (sha, bytes)
		VALUES (?, ?)`

	exec(query, sha, Blob(bytes))
}

@(private = "file")
IMAGE_PREFIX :: "image:"

image_bytes :: proc(url: string, allocator := context.allocator) -> []u8 {
	by_sha :: `
		SELECT bytes
		FROM images
		WHERE sha = ?`
	by_url :: `
		SELECT i.bytes
		FROM image_urls u
		JOIN images i ON i.sha = u.sha
		WHERE u.url = ?`

	stmt: ^Stmt
	if strings.has_prefix(url, IMAGE_PREFIX) {
		sha := url[len(IMAGE_PREFIX):]
		stmt = prepare(by_sha, sha)
	} else {
		stmt = prepare(by_url, url)
	}
	defer sqlite3_finalize(stmt)

	if sqlite3_step(stmt) == SQLITE_ROW {
		return col_blob(stmt, 0, allocator)
	}

	return nil
}
