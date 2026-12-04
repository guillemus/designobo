package designobo

import "app:db"
import "core:fmt"
import "core:strconv"
import "core:strings"

cli_rules :: proc(command: string, args: Cli_Args) -> string {
	if command == "rules" {
		if err := cli_need(args, 1, command); err != "" {
			return err
		}

		project, err := cli_project(args, 0)
		if err != "" do return err
		if err = cli_has_project(project); err != "" do return err

		fmt.printf("project %d rules:\n", project)
		cli_print_rules(db.project_rules(project), "  ")
		for page in db.list_pages(project) {
			fmt.printf("page %d %q rules:\n", page.id, page.name)
			cli_print_rules(db.page_rules(page.id), "  ")
		}
		return ""
	}

	project, page: i64
	text_from := 1
	if page_text, on_page := args.flags["page"]; on_page {
		id, ok := strconv.parse_i64_of_base(page_text, 10)
		if !ok do return fmt.aprintf("-page %q is not an id", page_text)

		err: string
		project, err = cli_page_project(id)
		if err != "" do return err

		page = id
		text_from = 0
	} else {
		if err := cli_need(args, 1, command); err != "" {
			return err
		}

		err: string
		project, err = cli_project(args, 0)
		if err != "" do return err
		if err = cli_has_project(project); err != "" do return err
	}

	text := cli_join(args.positional[text_from:])
	if text == "" || text == "-" {
		stdin_text, read_err := read_stdin()
		if read_err != nil do return fmt.aprintf("reading stdin: %v", read_err)

		text = stdin_text
	}
	text = clean_guidelines(text)

	if command == "rules add" {
		if text == "" do return "rules add needs a rule"

		old := db.project_rules(project, context.temp_allocator)
		if page != 0 do old = db.page_rules(page, context.temp_allocator)
		if old != "" do text = strings.concatenate({old, "\n", text}, context.temp_allocator)
	}

	if page != 0 {
		db.set_page_rules(page, text)
	} else {
		db.set_project_rules(project, text)
	}
	db.project_touch(project)
	return ""
}

// ls shows the rules above what they apply to, so agents read them before they design.
cli_ls_rules :: proc(text: string) {
	text := strings.trim_space(text)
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
