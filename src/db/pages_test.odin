#+test
package db

import "core:testing"
import "libs:dsql"

@(test)
test_page_find_lists_the_last_opened_first :: proc(t: ^testing.T) {
	testing.expect(t, open_at(":memory:") == nil)
	defer close()

	project, first_page, create_err := project_create("")
	testing.expect_value(t, create_err, Error.None)
	second_page, _ := page_create(project, "Second")
	never_opened, _ := page_create(project, "Never opened")

	testing.expect_value(t, page_set_opened(second_page), Error.None)
	testing.expect_value(t, page_set_opened(first_page), Error.None)

	found, err := page_find(context.temp_allocator)
	testing.expect_value(t, err, Error.None)
	if !testing.expect_value(t, len(found), 3) do return

	testing.expect_value(t, found[0].page, first_page)
	testing.expect_value(t, found[1].page, second_page)
	testing.expect_value(t, found[2].page, never_opened)
	testing.expect(t, found[1].opened)
	testing.expect(t, !found[2].opened)
	testing.expect_value(t, found[0].project_name, "Untitled project")
}

@(test)
test_pages_opened_step_starts_from_the_last_edit :: proc(t: ^testing.T) {
	PAGES_OPENED_STEP :: 16

	open_err: Error
	conn, open_err = dsql.open(":memory:")
	testing.expect_value(t, open_err, Error.None)
	defer close()

	dsql.exec_script(conn, #load("testdata/schema_v0.sql", string))
	shipped := steps
	steps = shipped[:PAGES_OPENED_STEP]
	defer steps = shipped
	testing.expect(t, migrate(":memory:", 0) == nil)

	dsql.exec_script(
		conn,
		`
		INSERT INTO projects (id, name, created_at, updated_at, page) VALUES (1, 'p', 0, 0, 2);
		INSERT INTO pages (id, project, name, position, zoom) VALUES (2, 1, 'Seen', 0, 1);
		INSERT INTO pages (id, project, name, position) VALUES (3, 1, 'Never seen', 1);
		INSERT INTO frames (page, name, x, y, position, html, next_id, updated_at, rev)
		VALUES (2, 'A', 0, 0, 0, '', 1, 50, 1), (2, 'B', 0, 0, 1, '', 1, 70, 1), (3, 'C', 0, 0, 0, '', 1, 90, 1);
		`,
	)

	steps = shipped
	testing.expect(t, migrate(":memory:", 0) == nil)

	seen, _ := page_get(2, context.temp_allocator)
	never_seen, _ := page_get(3, context.temp_allocator)
	testing.expect_value(t, seen.opened_at, Maybe(i64)(70))
	testing.expect_value(t, never_seen.opened_at, nil)
}
