package db

import "core:strings"
import "libs:dsql"

image_put :: proc(sha: string, bytes: []u8) -> Error {
	query :: `
		INSERT OR IGNORE INTO images (sha, bytes)
		VALUES (?, ?)`

	return dsql.exec(conn, query, sha, bytes)
}

@(private = "file")
IMAGE_PREFIX :: "image:"

image_bytes :: proc(url: string, allocator := context.allocator) -> ([]u8, Error) {
	by_sha :: `
		SELECT bytes
		FROM images
		WHERE sha = ?`
	by_url :: `
		SELECT i.bytes
		FROM image_urls u
		JOIN images i ON i.sha = u.sha
		WHERE u.url = ?`

	bytes: []u8
	if strings.has_prefix(url, IMAGE_PREFIX) {
		sha := url[len(IMAGE_PREFIX):]
		err := dsql.get(conn, &bytes, by_sha, sha, allocator = allocator)
		return bytes, err
	}

	err := dsql.get(conn, &bytes, by_url, url, allocator = allocator)
	return bytes, err
}
