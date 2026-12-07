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

// image_url_put remembers that url's image is the stored image sha.
image_url_put :: proc(url, sha: string) -> Error {
	query :: `
		INSERT OR REPLACE INTO image_urls (url, sha)
		VALUES (?, ?)`

	return dsql.exec(conn, query, url, sha)
}

image_url_known :: proc(url: string) -> bool {
	query :: `
		SELECT 1
		FROM image_urls
		WHERE url = ?`

	found: int
	err := dsql.get(conn, &found, query, url)
	return err == nil && found == 1
}
