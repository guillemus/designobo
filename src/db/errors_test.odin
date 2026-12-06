#+test
package db

import "base:runtime"
import "core:os"
import "core:strings"
import "core:testing"

// A database with project 1, its page 2 and frame 3 on it. Tests that expect an error turn the
// logger off: the test runner fails a test that logs one.
@(private = "file")
open_filled :: proc(t: ^testing.T) {
	testing.expect(t, open_at(":memory:"))

	project := exec(
		`INSERT INTO projects (id, name, created_at, updated_at, page) VALUES (1, 'p', 0, 0, 2)`,
	)
	page := exec(`INSERT INTO pages (id, project, name, position) VALUES (2, 1, 'Page 1', 0)`)
	frame := exec(
		`INSERT INTO frames (id, page, name, x, y, position, html, next_id, updated_at, rev) VALUES (3, 2, 'A', 0, 0, 0, '', 1, 0, 1)`,
	)
	testing.expect_value(t, project, Error.None)
	testing.expect_value(t, page, Error.None)
	testing.expect_value(t, frame, Error.None)
}

@(private = "file")
expect_message :: proc(t: ^testing.T, parts: ..string, loc := #caller_location) {
	for part in parts {
		testing.expectf(
			t,
			strings.contains(error_message(), part),
			"error_message has no %q:\n%s",
			part,
			error_message(),
			loc = loc,
		)
	}
}

@(test)
test_get_finds_its_row :: proc(t: ^testing.T) {
	open_filled(t)
	defer close()

	project, err := project_get(1, context.temp_allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, project.name, "p")

	place_project, place_page, place_err := frame_place(3)
	testing.expect_value(t, place_err, Error.None)
	testing.expect_value(t, place_project, 1)
	testing.expect_value(t, place_page, 2)
}

@(test)
test_get_without_a_row_is_no_rows :: proc(t: ^testing.T) {
	context.logger = runtime.default_logger()
	open_filled(t)
	defer close()

	_, project_err := project_get(99)
	testing.expect_value(t, project_err, Error.No_Rows)
	expect_message(t, "no row", "FROM projects", "project_get")

	_, page_err := page_project(99)
	testing.expect_value(t, page_err, Error.No_Rows)
	_, _, place_err := frame_place(99)
	testing.expect_value(t, place_err, Error.No_Rows)
	_, html_err := frame_html(99)
	testing.expect_value(t, html_err, Error.No_Rows)
	_, stored_err := frame_stored(99)
	testing.expect_value(t, stored_err, Error.No_Rows)
	_, rev_err := frame_rev(99)
	testing.expect_value(t, rev_err, Error.No_Rows)
	_, theme_err := theme_get(99)
	testing.expect_value(t, theme_err, Error.No_Rows)
	_, named_err := theme_named("nope")
	testing.expect_value(t, named_err, Error.No_Rows)
	_, arrow_err := arrow_get(99)
	testing.expect_value(t, arrow_err, Error.No_Rows)
	_, font_err := font_bytes("nope")
	testing.expect_value(t, font_err, Error.No_Rows)
	_, image_err := image_bytes("image:nope")
	testing.expect_value(t, image_err, Error.No_Rows)
	testing.expect_value(t, arrow_delete(99), Error.No_Rows)
}

// The logger stays on: an expected miss isn't worth a log line.
@(test)
test_no_rows_is_not_logged :: proc(t: ^testing.T) {
	open_filled(t)
	defer close()

	_, err := project_get(99)
	testing.expect_value(t, err, Error.No_Rows)
}

@(test)
test_list_without_rows_is_empty_not_an_error :: proc(t: ^testing.T) {
	open_filled(t)
	defer close()

	pages, err := page_list(99, context.temp_allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(pages), 0)
}

@(test)
test_write_that_matches_nothing_is_not_an_error :: proc(t: ^testing.T) {
	open_filled(t)
	defer close()

	testing.expect_value(t, page_rename(99, "x"), Error.None)
}

@(test)
test_frame_on_a_gone_page_is_foreign_key :: proc(t: ^testing.T) {
	context.logger = runtime.default_logger()
	open_filled(t)
	defer close()

	frame, err := frame_insert(99, "A", 0, 0)
	testing.expect_value(t, err, Error.Foreign_Key)
	testing.expect_value(t, frame.id, 0)
	expect_message(t, "FOREIGN KEY constraint failed", "INSERT INTO frames", "frame_insert")
}

@(test)
test_deleting_a_parent_before_its_children_is_foreign_key :: proc(t: ^testing.T) {
	context.logger = runtime.default_logger()
	open_filled(t)
	defer close()

	testing.expect_value(t, exec(`DELETE FROM pages WHERE id = 2`), Error.Foreign_Key)
}

@(test)
test_taken_id_is_unique :: proc(t: ^testing.T) {
	context.logger = runtime.default_logger()
	open_filled(t)
	defer close()

	_, err := insert(`INSERT INTO pages (id, project, name, position) VALUES (2, 1, 'again', 1)`)
	testing.expect_value(t, err, Error.Unique)
	expect_message(t, "UNIQUE constraint failed: pages.id")
}

@(test)
test_missing_value_is_constraint :: proc(t: ^testing.T) {
	context.logger = runtime.default_logger()
	open_filled(t)
	defer close()

	err := exec(`INSERT INTO pages (project, name, position) VALUES (1, NULL, 1)`)
	testing.expect_value(t, err, Error.Constraint)
	expect_message(t, "NOT NULL constraint failed: pages.name")
}

@(test)
test_write_on_a_read_only_connection_is_machine :: proc(t: ^testing.T) {
	context.logger = runtime.default_logger()
	open_filled(t)
	defer close()

	exec(`PRAGMA query_only = ON`)
	testing.expect_value(t, page_rename(2, "x"), Error.Machine)
}

@(test)
test_held_lock_is_busy :: proc(t: ^testing.T) {
	context.logger = runtime.default_logger()
	dir, dir_err := os.make_directory_temp("", "designobo-db-test-*", context.temp_allocator)
	testing.expect(t, dir_err == nil)
	defer os.remove_all(dir)

	file := strings.concatenate({dir, "/busy.db"}, context.temp_allocator)
	testing.expect(t, open_at(file))
	defer close()
	_, page, _ := project_create("p")

	other: ^Sqlite
	file_cstring := strings.clone_to_cstring(file, context.temp_allocator)
	testing.expect_value(t, sqlite3_open(file_cstring, &other), SQLITE_OK)
	defer sqlite3_close(other)
	testing.expect_value(t, exec_on(other, `BEGIN IMMEDIATE`), Error.None)

	testing.expect_value(t, page_rename(page, "x"), Error.Busy)
	expect_message(t, "database is locked", "page_rename")
}

@(test)
test_bad_sql_is_bug :: proc(t: ^testing.T) {
	context.logger = runtime.default_logger()
	open_filled(t)
	defer close()

	testing.expect_value(t, exec(`SELECT nope FROM nowhere`), Error.Bug)
	expect_message(t, "no such table: nowhere", "SELECT nope FROM nowhere")
}

@(test)
test_wrong_argument_count_is_bug :: proc(t: ^testing.T) {
	context.logger = runtime.default_logger()
	open_filled(t)
	defer close()

	testing.expect_value(t, exec(`UPDATE pages SET name = ? WHERE id = ?`, "x"), Error.Bug)
	expect_message(t, "1 arguments for 2 parameters")

	testing.expect_value(t, exec(`UPDATE pages SET name = ?`, "x", 2), Error.Bug)
	expect_message(t, "2 arguments for 1 parameters")
}

@(test)
test_argument_it_cant_bind_is_bug :: proc(t: ^testing.T) {
	context.logger = runtime.default_logger()
	open_filled(t)
	defer close()

	testing.expect_value(t, exec(`SELECT ?`, [2]int{1, 2}), Error.Bug)
	expect_message(t, "can't bind argument 1")
}

@(test)
test_failed_list_returns_the_error :: proc(t: ^testing.T) {
	context.logger = runtime.default_logger()
	open_filled(t)
	defer close()

	exec(`DROP TABLE arrows`)
	_, err := arrow_list(2)
	testing.expect_value(t, err, Error.Bug)
	expect_message(t, "no such table: arrows", "arrow_list")
}

@(private = "file")
rename_twice :: proc(project: i64) -> Error {
	project_rename(project, "a") or_return
	_ = project_get(project) or_return
	return project_rename(project, "b")
}

@(test)
test_or_return_passes_none_through_and_stops_on_errors :: proc(t: ^testing.T) {
	context.logger = runtime.default_logger()
	open_filled(t)
	defer close()

	testing.expect_value(t, rename_twice(1), Error.None)
	testing.expect_value(t, rename_twice(99), Error.No_Rows)
}

@(test)
test_failed_delete_leaves_the_project :: proc(t: ^testing.T) {
	context.logger = runtime.default_logger()
	open_filled(t)
	defer close()

	exec(
		`CREATE TRIGGER refuse BEFORE DELETE ON projects BEGIN SELECT RAISE(ABORT, 'refused'); END`,
	)
	testing.expect_value(t, project_delete(1), Error.Constraint)

	frames, _ := one_int(`SELECT count(*) FROM frames`)
	testing.expect_value(t, frames, 1)
}
