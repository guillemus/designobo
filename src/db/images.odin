package db

import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "libs:dsql"

// Pictures are stored once, by SHA-256, and frames name them in their HTML as image:<sha>.
// frame_images says which frame uses which; only frame_write adds to it. A picture goes with its
// last use: releasing one notes it in let_go_images, and commit deletes the ones still unused, so
// a change can drop a picture from one frame and add it to another.
//
// loose_images are this connection's pictures no frame may be using: new ones waiting for their
// frame, and, in the app, the ones undo and paste may put back. It's a temp table, in a file
// SQLite deletes when the connection closes.

@(private, thread_local)
images_tracked: bool

@(private = "file", thread_local)
images_kept_for_undo: bool

@(private = "file", thread_local)
images_let_go: bool

@(private)
images_track :: proc() -> Error {
	tables :: `
		CREATE TEMP TABLE loose_images (
			sha TEXT PRIMARY KEY,
			bytes BLOB NOT NULL
		);
		CREATE TEMP TABLE let_go_images (
			sha TEXT PRIMARY KEY
		);`

	dsql.exec_script(conn, tables) or_return
	images_tracked = true
	return nil
}

@(private)
images_untrack :: proc() {
	images_tracked = false
	images_kept_for_undo = false
	images_let_go = false
}

// The app calls this once, so undo can bring back the pictures its edits let go.
images_keep_for_undo :: proc() {
	images_kept_for_undo = true
}

IMAGE_PREFIX :: "image:"
SHA_LENGTH :: 64

// image_names lists the pictures html names, each once.
image_names :: proc(html: string, allocator := context.temp_allocator) -> []string {
	names := make([dynamic]string, allocator)
	seen := make(map[string]bool, allocator = context.temp_allocator)

	rest := html
	for {
		found := strings.index(rest, IMAGE_PREFIX)
		if found < 0 do break

		rest = rest[found + len(IMAGE_PREFIX):]
		sha := image_sha(rest) or_continue
		if sha in seen do continue

		seen[sha] = true
		append(&names, sha)
	}

	return names[:]
}

@(private = "file")
image_sha :: proc(text: string) -> (string, bool) {
	if len(text) < SHA_LENGTH do return "", false

	for i in 0 ..< SHA_LENGTH {
		switch text[i] {
		case '0' ..= '9', 'a' ..= 'f':
		case:
			return "", false
		}
	}

	return text[:SHA_LENGTH], true
}

// image_hold takes in a new picture. It's stored once a frame that names it is written.
image_hold :: proc(sha: string, bytes: []u8) -> Error {
	query :: `
		INSERT OR IGNORE INTO loose_images (sha, bytes)
		VALUES (?, ?)`

	return dsql.exec(conn, query, sha, bytes)
}

// images_hold keeps the pictures html names for this connection, whatever happens to their frames.
images_hold :: proc(html: string) -> Error {
	query :: `
		INSERT INTO loose_images (sha, bytes)
		SELECT sha, bytes
		FROM images
		WHERE sha IN (SELECT value FROM json_each(?))
			AND sha NOT IN (SELECT sha FROM loose_images)`

	names := image_names(html)
	if len(names) == 0 do return nil

	return dsql.exec(conn, query, json_list(names))
}

// images_loose_clear forgets the loose pictures but the ones named in kept.
images_loose_clear :: proc(kept: []string) -> Error {
	query :: `
		DELETE FROM loose_images
		WHERE sha NOT IN (SELECT value FROM json_each(?))`

	if !images_tracked do return nil

	return dsql.exec(conn, query, json_list(kept))
}

// image_held says whether a frame can name picture sha.
image_held :: proc(sha: string) -> (bool, Error) {
	query :: `
		SELECT EXISTS (SELECT 1 FROM images WHERE sha = ?)
			OR EXISTS (SELECT 1 FROM loose_images WHERE sha = ?)`

	held: bool
	err := dsql.get(conn, &held, query, sha, sha)
	return held, err
}

image_bytes :: proc(url: string, allocator := context.allocator) -> ([]u8, Error) {
	stored :: `
		SELECT bytes
		FROM images
		WHERE sha = ?`
	loose :: `
		SELECT bytes
		FROM loose_images
		WHERE sha = ?`

	sha := strings.trim_prefix(url, IMAGE_PREFIX)
	bytes: []u8
	err := dsql.get(conn, &bytes, stored, sha, allocator = allocator)
	if err == .No_Rows && images_tracked {
		err = dsql.get(conn, &bytes, loose, sha, allocator = allocator)
	}

	return bytes, err
}

// image_unused_count counts stored pictures no frame uses: always 0, or a delete path leaks.
image_unused_count :: proc() -> (int, Error) {
	query :: `
		SELECT count(*)
		FROM images
		WHERE sha NOT IN (SELECT image FROM frame_images)`

	unused: int
	err := dsql.get(conn, &unused, query)
	return unused, err
}

frame_image_list :: proc(frame: i64, allocator := context.allocator) -> ([dynamic]string, Error) {
	query :: `
		SELECT image
		FROM frame_images
		WHERE frame = ?
		ORDER BY image`

	names := make([dynamic]string, allocator)
	err := dsql.select(conn, &names, query, frame)
	return names, err
}

// images_index records what every frame uses, for frames a script inserted.
images_index :: proc() -> Error {
	query :: `
		SELECT id, html
		FROM frames
		WHERE instr(html, 'image:') > 0`

	frames := make([dynamic]struct {
			id:   i64,
			html: string,
		}, context.temp_allocator)
	dsql.select(conn, &frames, query) or_return

	for frame in frames {
		frame_set_images(frame.id, frame.html) or_return
	}

	return nil
}

// frame_set_images makes frame use the pictures html names, and no others. A name with no picture
// is left out: the CLI refuses it, and doctor reports it.
@(private)
frame_set_images :: proc(frame: i64, html: string) -> Error {
	store :: `
		INSERT INTO images (sha, bytes)
		SELECT sha, bytes
		FROM loose_images
		WHERE sha IN (SELECT value FROM json_each(?))
			AND sha NOT IN (SELECT sha FROM images)`
	use :: `
		INSERT OR IGNORE INTO frame_images (frame, image)
		SELECT ?, sha
		FROM images
		WHERE sha IN (SELECT value FROM json_each(?))`

	names := json_list(image_names(html))
	frame_ids := fmt.tprintf("[%d]", frame)
	images_release(frame_ids, names, images_kept_for_undo) or_return

	if names == "[]" do return nil

	dsql.exec(conn, store, names) or_return
	return dsql.exec(conn, use, frame, names)
}

// frame_drop_images lets go the pictures of a frame about to be deleted.
@(private)
frame_drop_images :: proc(frame: i64) -> Error {
	return images_release(fmt.tprintf("[%d]", frame), "[]", images_kept_for_undo)
}

// page_drop_images is for the pages of a deletion that can't be undone.
@(private)
page_drop_images :: proc(page: i64) -> Error {
	query :: `
		SELECT json_group_array(id)
		FROM frames
		WHERE page = ?`

	frame_ids: string
	dsql.get(conn, &frame_ids, query, page, allocator = context.temp_allocator) or_return
	return images_release(frame_ids, "[]", false)
}

// images_release is the only code that takes rows out of frame_images: those of frames, but for
// the pictures named in kept. Both are JSON lists.
@(private = "file")
images_release :: proc(frames, kept: string, for_undo: bool) -> Error {
	let_go :: `
		INSERT OR IGNORE INTO let_go_images (sha)
		SELECT image
		FROM frame_images
		WHERE frame IN (SELECT value FROM json_each(?))
			AND image NOT IN (SELECT value FROM json_each(?))
		RETURNING sha`
	keep :: `
		INSERT INTO loose_images (sha, bytes)
		SELECT sha, bytes
		FROM images
		WHERE sha IN (SELECT sha FROM let_go_images)
			AND sha NOT IN (SELECT sha FROM loose_images)`
	release :: `
		DELETE FROM frame_images
		WHERE frame IN (SELECT value FROM json_each(?))
			AND image NOT IN (SELECT value FROM json_each(?))`

	released := make([dynamic]string, context.temp_allocator)
	dsql.select(conn, &released, let_go, frames, kept) or_return
	if len(released) > 0 {
		images_let_go = true
		if for_undo do dsql.exec(conn, keep) or_return
	}

	return dsql.exec(conn, release, frames, kept)
}

// images_collect deletes the pictures let go that nothing uses. commit calls it.
@(private)
images_collect :: proc() -> Error {
	unused :: `
		DELETE FROM images
		WHERE sha IN (SELECT sha FROM let_go_images)
			AND sha NOT IN (SELECT image FROM frame_images)`
	done :: `DELETE FROM let_go_images`

	if !images_let_go do return nil

	dsql.exec(conn, unused) or_return
	dsql.exec(conn, done) or_return
	images_let_go = false
	return nil
}

@(private = "file")
json_list :: proc(names: []string) -> string {
	if len(names) == 0 do return "[]"

	list, err := json.marshal(names, allocator = context.temp_allocator)
	assert(err == nil)
	return string(list)
}
