package designobo

import "app:db"
import "core:fmt"
import "core:strconv"
import "core:strings"

// What a description holds, in bytes: one line, so the list of every project and page stays short.
DESCRIPTION_MAX :: 100

cli_rules :: proc(command: string, args: Cli_Args) -> string {
	if command == "rules" {
		if err := cli_need(args, 1, command); err != "" {
			return err
		}

		project, err := cli_project(args, 0)
		if err != "" do return err
		if err = cli_has_project(project); err != "" do return err

		project_row, project_err := db.project_get(project)
		if project_err != nil do return cli_db_error(project_err)

		fmt.printf("project %d rules:\n", project)
		cli_print_rules(project_row.rules, "  ")
		for page in db.page_list(project) or_else nil {
			fmt.printf("page %d %q rules:\n", page.id, page.name)
			cli_print_rules(page.rules, "  ")
		}
		return ""
	}

	project, page, text, err := cli_target_text(command, args)
	if err != "" do return err

	if command == "describe" {
		text = strings.join(strings.fields(text, context.temp_allocator), " ")
		if len(text) > DESCRIPTION_MAX {
			return fmt.aprintf(
				"a description is one line of what goes there, under %d characters; put the rest in rules",
				DESCRIPTION_MAX,
			)
		}

		if page != 0 {
			if db_err := db.page_set_description(page, text); db_err != nil do return cli_db_error(db_err)
		} else {
			if db_err := db.project_set_description(project, text); db_err != nil do return cli_db_error(db_err)
		}
		if db_err := db.project_touch(project); db_err != nil do return cli_db_error(db_err)
		return ""
	}

	text = clean_guidelines(text)
	if command == "rules add" {
		if text == "" do return "rules add needs a rule"

		old: string
		if page != 0 {
			page_row, page_err := db.page_get(page, context.temp_allocator)
			if page_err != nil do return cli_db_error(page_err)

			old = page_row.rules
		} else {
			project_row, project_err := db.project_get(project, context.temp_allocator)
			if project_err != nil do return cli_db_error(project_err)

			old = project_row.rules
		}

		if old != "" do text = strings.concatenate({old, "\n", text}, context.temp_allocator)
	}

	if page != 0 {
		if db_err := db.page_set_rules(page, text); db_err != nil do return cli_db_error(db_err)
	} else {
		if db_err := db.project_set_rules(project, text); db_err != nil do return cli_db_error(db_err)
	}
	if db_err := db.project_touch(project); db_err != nil do return cli_db_error(db_err)
	return ""
}

// PROJECT TEXT or -page PAGE TEXT; for rules, TEXT from stdin when it's - or missing.
@(private = "file")
cli_target_text :: proc(
	command: string,
	args: Cli_Args,
) -> (
	project, page: i64,
	text: string,
	err: string,
) {
	text_from := 1
	if page_text, on_page := args.flags["page"]; on_page {
		id, ok := strconv.parse_i64_of_base(page_text, 10)
		if !ok do return 0, 0, "", fmt.aprintf("-page %q is not an id", page_text)

		project, err = cli_page_project(id)
		if err != "" do return

		page = id
		text_from = 0
	} else {
		if err = cli_need(args, 1, command); err != "" do return

		project, err = cli_project(args, 0)
		if err != "" do return
		if err = cli_has_project(project); err != "" do return
	}

	text = cli_join(args.positional[text_from:])
	if command != "describe" && (text == "" || text == "-") {
		stdin_text, read_err := read_stdin()
		if read_err != nil do return 0, 0, "", fmt.aprintf("reading stdin: %v", read_err)

		text = stdin_text
	}
	return
}

// ls shows the description and rules above what they apply to, so agents read them first.
cli_ls_about :: proc(description, rules: string) {
	if description != "" do fmt.printf("  description: %s\n", description)

	text := strings.trim_space(rules)
	for line in strings.split_lines_iterator(&text) {
		fmt.printf("  rule: %s\n", line)
	}
}

cli_print_rules :: proc(text, indent: string) {
	text := strings.trim_space(text)
	if text == "" {
		fmt.printf("%snone\n", indent)
		return
	}

	for line in strings.split_lines_iterator(&text) {
		fmt.printf("%s%s\n", indent, line)
	}
}
