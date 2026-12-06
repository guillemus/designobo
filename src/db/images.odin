package db

import "core:strings"

image_put :: proc(sha: string, bytes: []u8) -> Error {
	query :: `
		INSERT OR IGNORE INTO images (sha, bytes)
		VALUES (?, ?)`

	return exec(query, sha, Blob(bytes))
}

@(private = "file")
IMAGE_PREFIX :: "image:"

image_bytes :: proc(url: string, allocator := context.allocator) -> (bytes: []u8, err: Error) {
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
		stmt = prepare(by_sha, sha) or_return
	} else {
		stmt = prepare(by_url, url) or_return
	}
	defer sqlite3_finalize(stmt)

	first_row(stmt) or_return
	return col_blob(stmt, 0, allocator), nil
}
