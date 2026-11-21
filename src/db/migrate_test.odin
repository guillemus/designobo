#+test
package db

import "core:fmt"
import "core:strings"
import "core:testing"

@(private = "file")
describe :: proc() -> string {
	b := strings.builder_make(context.temp_allocator)
	tables :: `
		SELECT name
		FROM sqlite_schema
		WHERE type = 'table'
		ORDER BY name`
	columns :: `
		SELECT name, type, "notnull", coalesce(dflt_value, ''), pk
		FROM pragma_table_info(?)
		ORDER BY cid`
	keys :: `
		SELECT "table", "from", coalesce("to", ''), on_delete
		FROM pragma_foreign_key_list(?)
		ORDER BY id, seq`
	indexes :: `
		SELECT il.name, group_concat(ii.name)
		FROM pragma_index_list(?) il
		JOIN pragma_index_info(il.name) ii
		WHERE il.origin = 'c'
		GROUP BY il.name
		ORDER BY il.name`

	ts := prepare(tables)
	defer sqlite3_finalize(ts)
	for sqlite3_step(ts) == SQLITE_ROW {
		t := col_text(ts, 0, context.temp_allocator)
		fmt.sbprintfln(&b, "%s", t)
		for q in ([]string{columns, keys, indexes}) {
			s := prepare(q, t)
			for sqlite3_step(s) == SQLITE_ROW {
				strings.write_string(&b, " ")
				for i in 0 ..< int(sqlite3_column_count(s)) do fmt.sbprintf(&b, " %s", col_text(s, i, context.temp_allocator))
				strings.write_string(&b, "\n")
			}
			sqlite3_finalize(s)
		}
	}
	return strings.to_string(b)
}

@(test)
test_steps_bring_the_oldest_database_to_the_schema :: proc(t: ^testing.T) {
	testing.expect(t, open_at(":memory:"))
	want := describe()
	close()

	testing.expect_value(t, sqlite3_open(":memory:", &conn), SQLITE_OK)
	defer close()
	exec(#load("testdata/schema_v0.sql", string))
	exec(`INSERT INTO projects (id, name, created_at, updated_at) VALUES (1, 'kept', 0, 0)`)
	exec(`INSERT INTO pages (id, project, name, position) VALUES (2, 1, 'Page 1', 0)`)
	exec(
		`INSERT INTO frames (id, page, name, x, y, position, html, next_id, updated_at, rev) VALUES (3, 2, 'A', 0, 0, 0, '', 1, 0, 1)`,
	)
	exec(`INSERT INTO states (frame, name, position) VALUES (3, 'hover', 0)`)
	exec(
		`INSERT INTO state_changes (frame, state, layer, kind, key, value) VALUES (3, 'hover', '3-1', 'css', 'color', 'red')`,
	)
	exec(`INSERT INTO comments (project, frame, x, y, body, created_at) VALUES (1, 3, 0, 0, 'hi', 0)`)
	exec(`INSERT INTO favorites (project, position) VALUES (1, 0)`)

	testing.expect(t, migrate(":memory:", 0))
	n, _ := one_int(
		`SELECT (SELECT count(*) FROM projects) + (SELECT count(*) FROM pages) + (SELECT count(*) FROM frames) + (SELECT count(*) FROM states) + (SELECT count(*) FROM state_changes) + (SELECT count(*) FROM comments) + (SELECT count(*) FROM favorites)`,
	)
	testing.expect_value(t, n, 7)
	testing.expect_value(t, version(), len(steps))
	testing.expect_value(t, describe(), want)
}

@(private = "file")
has_column :: proc(table, column: string) -> bool {
	n, _ := one_int(`SELECT count(*) FROM pragma_table_info(?) WHERE name = ?`, table, column)
	return n == 1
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

	testing.expect(t, open_at(":memory:"))
	defer close()

	testing.expect_value(t, version(), 1)
	testing.expect(t, has_column("frames", "html"))
	testing.expect(t, !has_column("projects", "later"))
}

@(test)
test_old_database_runs_the_steps_it_missed :: proc(t: ^testing.T) {
	testing.expect(t, open_at(":memory:"))
	defer close()

	exec(`INSERT INTO projects (id, name, created_at, updated_at, page) VALUES (7, 'kept', 0, 0, 0)`)
	exec(`PRAGMA user_version = 0`)
	shipped := with_steps({`ALTER TABLE projects ADD COLUMN later TEXT`})
	defer steps = shipped

	testing.expect(t, migrate(":memory:", 0))
	testing.expect_value(t, version(), 1)
	testing.expect(t, has_column("projects", "later"))
	n, _ := one_int(`SELECT count(*) FROM projects WHERE id = 7`)
	testing.expect_value(t, n, 1)
}

@(test)
test_newer_database_is_refused :: proc(t: ^testing.T) {
	testing.expect(t, open_at(":memory:"))
	defer close()

	exec(`PRAGMA user_version = 99`)
	testing.expect(t, !migrate(":memory:", 0))
	testing.expect_value(t, version(), 99)
}

@(test)
test_failed_step_changes_nothing :: proc(t: ^testing.T) {
	testing.expect(t, open_at(":memory:"))
	defer close()

	exec(`PRAGMA user_version = 0`)
	shipped := with_steps({`ALTER TABLE projects ADD COLUMN half TEXT; CREATE TABLE broken (;`})
	defer steps = shipped

	testing.expect(t, !migrate(":memory:", 0))
	testing.expect_value(t, version(), 0)
	testing.expect(t, !has_column("projects", "half"))
}

@(private = "file")
fill :: proc() {
	exec(`INSERT INTO projects (id, name, created_at, updated_at, page) VALUES (1, 'p', 0, 0, 2)`)
	exec(`INSERT INTO pages (id, project, name, position) VALUES (2, 1, 'Page 1', 0)`)
	exec(
		`INSERT INTO frames (id, page, name, x, y, position, html, next_id, updated_at, rev) VALUES (3, 2, 'A', 0, 0, 0, '', 1, 0, 1)`,
	)
	exec(`INSERT INTO states (frame, name, position) VALUES (3, 'hover', 0)`)
	exec(
		`INSERT INTO state_changes (frame, state, layer, kind, key, value) VALUES (3, 'hover', '3-1', 'css', 'color', 'red')`,
	)
	exec(
		`INSERT INTO comments (project, frame, node, x, y, body, author, created_at, resolution) VALUES (1, 3, '', 0, 0, 'hi', 'you', 0, '')`,
	)
	exec(`INSERT INTO favorites (project, position) VALUES (1, 0)`)
	insert_arrow({page = 2, from_frame = 3, to_frame = 3, color = "ink", heads = "end"})
}

@(private = "file")
left :: proc() -> i64 {
	n, _ := one_int(
		`SELECT (SELECT count(*) FROM pages) + (SELECT count(*) FROM frames) + (SELECT count(*) FROM states) + (SELECT count(*) FROM state_changes) + (SELECT count(*) FROM arrows)`,
	)
	return n
}

@(test)
test_deletes_take_what_they_own :: proc(t: ^testing.T) {
	testing.expect(t, open_at(":memory:"))
	defer close()

	fill()
	delete_frame(3)
	delete_frame_arrows(3)
	testing.expect_value(t, left(), 1)

	exec(`DELETE FROM pages`)
	exec(`DELETE FROM comments`)
	exec(`DELETE FROM favorites`)
	exec(`DELETE FROM projects`)
	fill()
	delete_page(2)
	testing.expect_value(t, left(), 0)

	exec(`DELETE FROM comments`)
	exec(`DELETE FROM favorites`)
	exec(`DELETE FROM projects`)
	fill()
	delete_project(1)
	testing.expect_value(t, left(), 0)
	n, _ := one_int(
		`SELECT (SELECT count(*) FROM projects) + (SELECT count(*) FROM comments) + (SELECT count(*) FROM favorites)`,
	)
	testing.expect_value(t, n, 0)
}
