#+test
package db

import "core:fmt"
import "core:strings"
import "core:testing"
import "libs:dsql"

@(private = "file", rodata)
KEPT_TABLES := [?]string{"counters", "prefs", "sqlite_sequence"}

@(private = "file")
count :: proc(query: string, args: ..any) -> int {
	rows: int
	err := dsql.get(conn, &rows, query, ..args)
	assert(err == nil)
	return rows
}

@(private = "file")
stored_images :: proc() -> int {
	return count(`SELECT count(*) FROM images`)
}

@(private = "file")
sha :: proc(digit: string) -> string {
	return strings.repeat(digit, SHA_LENGTH, context.temp_allocator)
}

@(private = "file")
img :: proc(digit: string) -> string {
	return fmt.tprintf(`<img src="image:%s">`, sha(digit))
}

// A page with the images a and b held, ready for frames to name them.
@(private = "file")
open_with_images :: proc(t: ^testing.T) -> (project, page: i64) {
	testing.expect(t, open_at(":memory:") == nil)
	err: Error
	project, page, err = project_create("p")
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, image_hold(sha("a"), {1, 2, 3}), Error.None)
	testing.expect_value(t, image_hold(sha("b"), {4, 5, 6}), Error.None)
	return project, page
}

@(private = "file")
add_frame :: proc(t: ^testing.T, page: i64, html: string) -> Frame {
	frame, insert_err := frame_insert(page, "F", 0, 0)
	testing.expect_value(t, insert_err, Error.None)
	_, write_err := frame_write(frame, html)
	testing.expect_value(t, write_err, Error.None)
	return frame
}

// A new table fails here until the test fills it and a delete empties it.
@(test)
test_deleting_everything_leaves_nothing :: proc(t: ^testing.T) {
	project, page := open_with_images(t)
	defer close()

	video_hold("/v.mp4", {bookmark = {1}}, {1, 2, 3})

	a := add_frame(t, page, img("a"))
	b := add_frame(
		t,
		page,
		fmt.tprintf(
			`%s<a href="designobo:::%d">a</a><video src="/v.mp4"></video>`,
			img("b"),
			a.id,
		),
	)
	arrow_insert({page = page, from_frame = a.id, to_frame = b.id, color = "ink", heads = "end"})
	theme, _ := theme_create("t", {{"c", "#fff", "#000"}})
	project_set_theme(project, theme)
	project_set_favorite(project, true)
	theme_set_favorite(theme, true)
	font_put("custom/F/400/n", {1})
	font_set_starred("F", true)
	pref_set("kept", "1")

	tables := make([dynamic]string, context.temp_allocator)
	dsql.select(conn, &tables, `SELECT name FROM sqlite_schema WHERE type = 'table'`)
	for table in tables {
		rows := count(fmt.tprintf("SELECT count(*) FROM %s", table))
		testing.expectf(t, rows > 0, "the test puts nothing in %s", table)
	}

	testing.expect_value(t, project_delete(project), Error.None)
	testing.expect_value(t, theme_delete(theme), Error.None)
	testing.expect_value(t, font_delete("custom/F/400/n"), Error.None)
	testing.expect_value(t, font_set_starred("F", false), Error.None)

	outer: for table in tables {
		for kept in KEPT_TABLES {
			if table == kept do continue outer
		}

		rows := count(fmt.tprintf("SELECT count(*) FROM %s", table))
		testing.expectf(t, rows == 0, "%s keeps %d rows of deleted things", table, rows)
	}
}

@(test)
test_image_goes_with_its_last_use :: proc(t: ^testing.T) {
	_, page := open_with_images(t)
	defer close()

	testing.expect_value(t, stored_images(), 0)
	one := add_frame(t, page, img("a"))
	two := add_frame(t, page, img("a"))
	testing.expect_value(t, stored_images(), 1)

	frame_delete(one.id)
	testing.expect_value(t, stored_images(), 1)

	frame_write(two, img("b"))
	testing.expect_value(t, count(`SELECT count(*) FROM images WHERE sha = ?`, sha("a")), 0)
	testing.expect_value(t, count(`SELECT count(*) FROM images WHERE sha = ?`, sha("b")), 1)

	page_delete(page)
	testing.expect_value(t, stored_images(), 0)
}

@(test)
test_image_moves_between_frames_in_one_change :: proc(t: ^testing.T) {
	_, page := open_with_images(t)
	defer close()

	old := add_frame(t, page, img("a"))
	images_loose_clear(nil)

	testing.expect_value(t, begin(), Error.None)
	testing.expect_value(t, frame_delete(old.id), Error.None)
	fresh := add_frame(t, page, img("a"))
	testing.expect_value(t, commit(), Error.None)

	bytes, err := image_bytes(fmt.tprintf("image:%s", sha("a")), context.temp_allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(bytes), 3)
	used, _ := frame_image_list(fresh.id, context.temp_allocator)
	testing.expect_value(t, len(used), 1)
}

@(test)
test_undo_brings_an_image_back :: proc(t: ^testing.T) {
	_, page := open_with_images(t)
	defer close()

	frame := add_frame(t, page, img("a"))
	images_loose_clear(nil)
	images_keep_for_undo()

	frame_delete(frame.id)
	testing.expect_value(t, stored_images(), 0)

	frame_write(frame, img("a"))
	testing.expect_value(t, stored_images(), 1)

	frame_delete(frame.id)
	images_loose_clear(nil)
	held, _ := image_held(sha("a"))
	testing.expect(t, !held, "an image outlived the undo history")
}

@(test)
test_rollback_keeps_images :: proc(t: ^testing.T) {
	_, page := open_with_images(t)
	defer close()

	frame := add_frame(t, page, img("a"))
	images_loose_clear(nil)

	begin()
	frame_delete(frame.id)
	rollback()
	testing.expect_value(t, stored_images(), 1)

	// A later commit must not collect what the rollback put back.
	begin()
	testing.expect_value(t, commit(), Error.None)
	testing.expect_value(t, stored_images(), 1)
}

@(test)
test_delete_that_forgets_images_is_refused :: proc(t: ^testing.T) {
	_, page := open_with_images(t)
	defer close()
	context.logger = {}

	frame := add_frame(t, page, img("a"))
	err := dsql.exec(conn, `DELETE FROM frames WHERE id = ?`, frame.id)
	testing.expect_value(t, err, Error.Foreign_Key)
}

@(test)
test_image_names :: proc(t: ^testing.T) {
	a := sha("a")
	html := fmt.tprintf(
		`<p style="background-image: url(image:%s)">image: image:abc</p>%s%s image:%s`,
		a,
		img("a"),
		img("b"),
		a[1:],
	)
	names := image_names(html)
	testing.expect_value(t, len(names), 2)
	testing.expect_value(t, names[0], a)
	testing.expect_value(t, names[1], sha("b"))
}
