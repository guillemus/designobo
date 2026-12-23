#+test
package db

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import "libs:dsql"

@(private = "file")
describe :: proc() -> string {
	description := strings.builder_make(context.temp_allocator)

	tables :: `
		SELECT name
		FROM sqlite_schema
		WHERE type = 'table'
		ORDER BY name`
	columns :: `
		SELECT concat_ws(' ', name, type, "notnull", coalesce(dflt_value, ''), pk)
		FROM pragma_table_info(?)
		ORDER BY cid`
	keys :: `
		SELECT concat_ws(' ', "table", "from", coalesce("to", ''), on_delete)
		FROM pragma_foreign_key_list(?)
		ORDER BY id, seq`
	indexes :: `
		SELECT concat_ws(' ', il.name, group_concat(ii.name))
		FROM pragma_index_list(?) il
		JOIN pragma_index_info(il.name) ii
		WHERE il.origin = 'c'
		GROUP BY il.name
		ORDER BY il.name`

	table_names := make([dynamic]string, context.temp_allocator)
	dsql.select(conn, &table_names, tables)

	for table in table_names {
		fmt.sbprintfln(&description, "%s", table)

		for table_query in ([]string{columns, keys, indexes}) {
			lines := make([dynamic]string, context.temp_allocator)
			dsql.select(conn, &lines, table_query, table)
			for line in lines do fmt.sbprintfln(&description, "  %s", line)
		}
	}

	return strings.to_string(description)
}

@(private = "file")
version_now :: proc() -> int {
	version, err := schema_version()
	assert(err == nil)
	return version
}

@(private = "file")
count :: proc(query: string, args: ..any) -> i64 {
	rows: i64
	dsql.get(conn, &rows, query, ..args)
	return rows
}

@(private = "file")
run :: proc(sql: string) {
	dsql.exec_script(conn, sql)
}

@(test)
test_steps_bring_the_oldest_database_to_the_schema :: proc(t: ^testing.T) {
	testing.expect(t, open_at(":memory:") == nil)
	want := describe()
	close()

	open_err: Error
	conn, open_err = dsql.open(":memory:")
	testing.expect_value(t, open_err, Error.None)
	defer close()
	run(#load("testdata/schema_v0.sql", string))
	run(`INSERT INTO projects (id, name, created_at, updated_at) VALUES (1, 'kept', 0, 0)`)
	run(`INSERT INTO pages (id, project, name, position) VALUES (2, 1, 'Page 1', 0)`)
	run(
		`INSERT INTO frames (id, page, name, x, y, position, html, next_id, updated_at, rev) VALUES (3, 2, 'A', 0, 0, 0, '', 1, 0, 1)`,
	)
	run(`INSERT INTO states (frame, name, position) VALUES (3, 'hover', 0)`)
	run(
		`INSERT INTO state_changes (frame, state, layer, kind, key, value) VALUES (3, 'hover', '3-1', 'css', 'color', 'red')`,
	)
	run(`INSERT INTO favorites (project, position) VALUES (1, 0)`)

	testing.expect(t, migrate(":memory:", 0) == nil)
	kept_rows := count(
		`SELECT (SELECT count(*) FROM projects) + (SELECT count(*) FROM pages) + (SELECT count(*) FROM frames) + (SELECT count(*) FROM favorites)`,
	)
	testing.expect_value(t, kept_rows, 4)
	testing.expect_value(t, version_now(), len(steps))
	testing.expect_value(t, describe(), want)
}

@(private = "file")
has_column :: proc(table, column: string) -> bool {
	return count(`SELECT count(*) FROM pragma_table_info(?) WHERE name = ?`, table, column) == 1
}

@(private = "file")
with_steps :: proc(added: []string) -> []string {
	shipped := steps
	steps = added
	return shipped
}

@(test)
test_new_database_is_the_schema_at_the_latest_version :: proc(t: ^testing.T) {
	shipped := with_steps({`ALTER TABLE projects ADD COLUMN later TEXT`})
	defer steps = shipped

	testing.expect(t, open_at(":memory:") == nil)
	defer close()

	testing.expect_value(t, version_now(), 1)
	testing.expect(t, has_column("frames", "html"))
	testing.expect(t, !has_column("projects", "later"))
}

@(test)
test_old_database_runs_the_steps_it_missed :: proc(t: ^testing.T) {
	testing.expect(t, open_at(":memory:") == nil)
	defer close()

	run(
		`INSERT INTO projects (id, name, created_at, updated_at, page) VALUES (7, 'kept', 0, 0, 0)`,
	)
	run(`PRAGMA user_version = 0`)
	shipped := with_steps({`ALTER TABLE projects ADD COLUMN later TEXT`})
	defer steps = shipped

	testing.expect(t, migrate(":memory:", 0) == nil)
	testing.expect_value(t, version_now(), 1)
	testing.expect(t, has_column("projects", "later"))
	kept_rows := count(`SELECT count(*) FROM projects WHERE id = 7`)
	testing.expect_value(t, kept_rows, 1)
}

@(test)
test_newer_database_is_refused :: proc(t: ^testing.T) {
	context.logger = runtime.default_logger()
	testing.expect(t, open_at(":memory:") == nil)
	defer close()

	run(`PRAGMA user_version = 99`)
	migrate_err := migrate(":memory:", 0)
	schema_err, is_schema_err := migrate_err.(Schema_Error)
	testing.expect(t, is_schema_err && schema_err == .Too_New)
	testing.expect_value(t, version_now(), 99)
}

@(test)
test_failed_step_changes_nothing :: proc(t: ^testing.T) {
	context.logger = runtime.default_logger()
	testing.expect(t, open_at(":memory:") == nil)
	defer close()

	run(`PRAGMA user_version = 0`)
	shipped := with_steps({`ALTER TABLE projects ADD COLUMN half TEXT; CREATE TABLE broken (;`})
	defer steps = shipped

	testing.expect(t, migrate(":memory:", 0) != nil)
	testing.expect_value(t, version_now(), 0)
	testing.expect(t, !has_column("projects", "half"))
}

@(private = "file")
fill :: proc() {
	run(`INSERT INTO projects (id, name, created_at, updated_at, page) VALUES (1, 'p', 0, 0, 2)`)
	run(`INSERT INTO pages (id, project, name, position) VALUES (2, 1, 'Page 1', 0)`)
	run(
		`INSERT INTO frames (id, page, name, x, y, position, html, next_id, updated_at, rev) VALUES (3, 2, 'A', 0, 0, 0, '', 1, 0, 1)`,
	)
	run(`INSERT INTO favorites (project, position) VALUES (1, 0)`)
	arrow_insert({page = 2, from_frame = 3, to_frame = 3, color = "ink", heads = "end"})
}

@(private = "file")
rows_left :: proc() -> i64 {
	return count(
		`SELECT (SELECT count(*) FROM pages) + (SELECT count(*) FROM frames) + (SELECT count(*) FROM arrows)`,
	)
}

@(test)
test_deletes_take_what_they_own :: proc(t: ^testing.T) {
	testing.expect(t, open_at(":memory:") == nil)
	defer close()

	fill()
	frame_delete(3)
	arrow_delete_by_frame(3)
	testing.expect_value(t, rows_left(), 1)

	run(`DELETE FROM pages`)
	run(`DELETE FROM favorites`)
	run(`DELETE FROM projects`)
	fill()
	page_delete(2)
	testing.expect_value(t, rows_left(), 0)

	run(`DELETE FROM favorites`)
	run(`DELETE FROM projects`)
	fill()
	project_delete(1)
	testing.expect_value(t, rows_left(), 0)
	remaining := count(`SELECT (SELECT count(*) FROM projects) + (SELECT count(*) FROM favorites)`)
	testing.expect_value(t, remaining, 0)
}

@(test)
test_images_owned_step :: proc(t: ^testing.T) {
	IMAGES_OWNED_STEP :: 15

	open_err: Error
	conn, open_err = dsql.open(":memory:")
	testing.expect_value(t, open_err, Error.None)
	defer close()

	shipped := with_steps(steps[:IMAGES_OWNED_STEP])
	defer steps = shipped
	run(#load("testdata/schema_v0.sql", string))
	testing.expect(t, migrate(":memory:", 0) == nil)

	a := strings.repeat("a", SHA_LENGTH, context.temp_allocator)
	b := strings.repeat("b", SHA_LENGTH, context.temp_allocator)
	c := strings.repeat("c", SHA_LENGTH, context.temp_allocator)
	for sha in ([]string{a, b, c}) {
		dsql.exec(conn, `INSERT INTO images (sha, bytes) VALUES (?, x'00')`, sha)
	}
	dsql.exec(conn, `INSERT INTO image_urls (url, sha) VALUES ('https://x/i?w=1&h=2', ?)`, a)
	dsql.exec(conn, `INSERT INTO image_urls (url, sha) VALUES ('https://x/i', ?)`, b)
	dsql.exec(conn, `INSERT INTO image_urls (url, sha) VALUES ('https://x/unused', ?)`, c)
	run(`INSERT INTO projects (id, name, created_at, updated_at, page) VALUES (1, 'p', 0, 0, 2)`)
	run(`INSERT INTO pages (id, project, name, position) VALUES (2, 1, 'Page 1', 0)`)
	insert_frame :: `
		INSERT INTO frames (id, page, name, x, y, position, html, next_id, updated_at, rev)
		VALUES (?, 2, 'A', 0, 0, 0, ?, 1, 0, 1)`
	web := `<img src="https://x/i?w=1&amp;h=2"><p style="background: url(&quot;https://x/i&quot;)">https://x/i</p>`
	dsql.exec(conn, insert_frame, 3, web)
	dsql.exec(conn, insert_frame, 4, `<p>https://x/i</p>`)

	steps = shipped
	testing.expect(t, migrate(":memory:", 0) == nil)

	html, _ := frame_html(3, context.temp_allocator)
	want := fmt.tprintf(
		`<img src="image:%s"><p style="background: url(&quot;image:%s&quot;)">https://x/i</p>`,
		a,
		b,
	)
	testing.expect_value(t, html, want)
	testing.expect_value(t, count(`SELECT count(*) FROM frame_images WHERE frame = 3`), 2)
	testing.expect_value(t, count(`SELECT count(*) FROM images`), 2)
	testing.expect(t, count(`SELECT rev FROM frames WHERE id = 3`) > 1)
	testing.expect_value(t, count(`SELECT rev FROM frames WHERE id = 4`), 1)
}

// Frames that linked to others before there was a table get their rows.
@(test)
test_frame_links_step :: proc(t: ^testing.T) {
	links_step, found := slice.linear_search(steps, FRAME_LINKS)
	testing.expect(t, found)

	open_err: Error
	conn, open_err = dsql.open(":memory:")
	testing.expect_value(t, open_err, Error.None)
	defer close()

	shipped := with_steps(steps[:links_step])
	defer steps = shipped
	run(#load("testdata/schema_v0.sql", string))
	testing.expect(t, migrate(":memory:", 0) == nil)

	run(`INSERT INTO projects (id, name, created_at, updated_at, page) VALUES (1, 'p', 0, 0, 2)`)
	run(`INSERT INTO pages (id, project, name, position) VALUES (2, 1, 'Page 1', 0)`)
	html := `<p style="color: red">designobo:1:2:9 <a href="designobo:1:2:12-5,13">a</a><a href='designobo:::14'>b</a><a href="designobo:1:2">page</a><i style="font:20:30px">x</i><a href="https://x.dev:1:2:3">c</a></p>`
	insert :: `
		INSERT INTO frames (id, page, name, x, y, position, html, next_id, updated_at, rev)
		VALUES (3, 2, 'A', 0, 0, 0, ?, 1, 0, 1)`
	dsql.exec(conn, insert, html)

	steps = shipped
	testing.expect(t, migrate(":memory:", 0) == nil)

	stored := make([dynamic]i64, context.temp_allocator)
	dsql.select(conn, &stored, `SELECT target FROM frame_links WHERE frame = 3 ORDER BY target`)
	testing.expectf(t, slice.equal(stored[:], []i64{12, 14}), "the step: %v", stored)
	testing.expectf(t, slice.equal(link_targets(html), []i64{12, 14}), "%v", link_targets(html))
}
