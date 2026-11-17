package db

import "core:strings"

put_image :: proc(sha: string, bytes: []u8) {
	query :: `
		INSERT OR IGNORE INTO images (sha, bytes)
		VALUES (?, ?)`

	exec(query, sha, Blob(bytes))
}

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

	s := strings.has_prefix(url, "image:") ? prepare(by_sha, url[6:]) : prepare(by_url, url)
	defer sqlite3_finalize(s)
	if sqlite3_step(s) == SQLITE_ROW do return col_blob(s, 0, allocator)
	return nil
}

gc_images :: proc() {
	query :: `
		DELETE FROM images
		WHERE sha NOT IN (SELECT sha FROM image_urls)
			AND NOT EXISTS (SELECT 1 FROM frames WHERE instr(html, 'image:' || images.sha) > 0)
			AND NOT EXISTS (SELECT 1 FROM state_changes WHERE instr(value, 'image:' || images.sha) > 0)`

	exec(query)
}
