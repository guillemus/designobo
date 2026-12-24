#+test
package db

import "core:log"
import "core:testing"
import "libs:dsql"

// Bugs known in the database code. They fail until the bug is fixed. The numbers are
// tmp/bugs/BUGS.md's, and the ones called quirk are from quirks.md.

@(test)
bug_09_database_at_a_negative_version :: proc(t: ^testing.T) {
	testing.expect(t, open_at(":memory:") == nil)
	defer close()

	testing.expect_value(t, dsql.exec(conn, `PRAGMA user_version = -1`), Error.None)
	// It logs why, which a test takes as a failure.
	context.logger = log.nil_logger()
	testing.expect(t, migrate(":memory:", 0) != nil, "a version nothing writes was accepted")
}

@(test)
bug_14_copy_of_a_missing_project :: proc(t: ^testing.T) {
	testing.expect(t, open_at(":memory:") == nil)
	defer close()

	existing, _, create_err := project_create("Kept")
	testing.expect_value(t, create_err, Error.None)

	copied, _, err := project_copy(existing + 100)
	testing.expectf(t, err != nil, "copying a project that doesn't exist gave project %d", copied)
}

@(test)
bug_14_copy_keeps_the_theme :: proc(t: ^testing.T) {
	testing.expect(t, open_at(":memory:") == nil)
	defer close()

	project, _, _ := project_create("Themed")
	theme, theme_err := theme_create("Acme", nil)
	testing.expect_value(t, theme_err, Error.None)
	testing.expect_value(t, project_set_theme(project, theme), Error.None)

	copied, _, err := project_copy(project)
	testing.expect_value(t, err, Error.None)
	row, _ := project_get(copied, context.temp_allocator)
	testing.expect_value(t, row.theme, Maybe(i64)(theme))
}

@(test)
quirk_formatting_does_not_split_a_word :: proc(t: ^testing.T) {
	testing.expect_value(
		t,
		html_words(`<p>a <b>Bol</b>d word</p>`),
		html_words(`<p>a Bold word</p>`),
	)
}
