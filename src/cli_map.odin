package designobo

import "app:db"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/posix"

// `designobo` on its own lists the projects, a row each, so an agent can tell where a request
// belongs. designobo PROJECT then lists that project's pages and rules, and ls -page PAGE a
// page's frames.

// Finder and the Dock start the app through launchd, so its parent is pid 1; a shell or an agent
// running designobo wants the map. Scripted test runs want the app too.
launched_as_app :: proc() -> bool {
	if posix.getppid() == 1 do return true
	if os.get_env("DESIGNOBO_DO", context.temp_allocator) != "" do return true
	return control_wanted()
}

cli_map :: proc() -> int {
	if err := cli_open(); err != "" {
		fmt.eprintln("designobo:", err)
		return 1
	}
	defer db.close()

	open_id := cli_open_project()
	projects := db.list_projects()
	if len(projects) == 0 {
		fmt.println("Designobo has no projects yet: new-project NAME makes one.")
		return 0
	}

	// The open project first, then the most recently edited.
	for project, i in projects {
		if project.id != open_id || i == 0 do continue
		ordered_remove(&projects, i)
		inject_at(&projects, 0, project)
		break
	}

	names := make([]string, len(projects))
	id_w, name_w := 2, len("name")
	for project, i in projects {
		names[i] = project.name
		if project.id == open_id do names[i] = fmt.tprintf("%s (open)", project.name)
		id_w = max(id_w, len(fmt.tprint(project.id)))
		name_w = max(name_w, strings.rune_count(names[i]))
	}

	fmt.printf("%s  %s  pages  description\n", pad_right("id", id_w), pad_right("name", name_w))
	for project, i in projects {
		line := fmt.tprintf(
			"%s  %s  %5d  %s",
			pad_left(fmt.tprint(project.id), id_w),
			pad_right(names[i], name_w),
			len(db.list_pages(project.id)),
			db.project_description(project.id),
		)
		fmt.println(strings.trim_right_space(line))
	}
	fmt.println("\ndesignobo PROJECT shows a project's rules and pages.")
	return 0
}

// designobo PROJECT: what the project holds and the rules to follow, a page a row; ls -page PAGE
// lists a page's frames.
cli_project_view :: proc(id: i64) -> string {
	project, found := db.get_project(id)
	if !found do return fmt.aprintf("no project %d (projects lists them)", id)

	pages := db.list_pages(id)
	head := fmt.tprintf("%d  %s", id, project.name)
	if id == cli_open_project() {
		for page in pages {
			if page.id == project.page {
				head = fmt.tprintf("%s  open, on %d %s", head, page.id, page.name)
			}
		}
	}

	indent := strings.repeat(" ", len(fmt.tprint(id)) + 2, context.temp_allocator)
	fmt.println(head)
	if description := db.project_description(id); description != "" {
		fmt.printf("%s%s\n", indent, description)
	}
	cli_view_rules(db.project_rules(id), indent)

	designs := load_designs(id)
	counts := make([]int, len(pages))
	id_w, name_w := 2, len("page")
	for page, i in pages {
		for frame in designs.frames {
			if frame.page == page.id do counts[i] += 1
		}
		id_w = max(id_w, len(fmt.tprint(page.id)))
		name_w = max(name_w, strings.rune_count(page.name))
	}

	fmt.printf("\n%s  %s  frames  description\n", pad_right("id", id_w), pad_right("page", name_w))
	about := strings.repeat(" ", id_w + name_w + 12, context.temp_allocator)
	for page, i in pages {
		line := fmt.tprintf(
			"%s  %s  %6d  %s",
			pad_left(fmt.tprint(page.id), id_w),
			pad_right(page.name, name_w),
			counts[i],
			db.page_description(page.id),
		)
		fmt.println(strings.trim_right_space(line))
		cli_view_rules(db.page_rules(page.id), about)
	}

	fmt.println("\nls -page PAGE lists a page's frames.")
	return ""
}

@(private = "file")
cli_view_rules :: proc(rules, indent: string) {
	text := strings.trim_space(rules)
	for line in strings.split_lines_iterator(&text) {
		fmt.printf("%srule: %s\n", indent, line)
	}
}

@(private = "file")
cli_open_project :: proc() -> i64 {
	id, _ := strconv.parse_i64_of_base(db.pref_get("project"), 10)
	return id
}

@(private = "file")
pad_right :: proc(text: string, width: int) -> string {
	gap := max(width - strings.rune_count(text), 0)
	return strings.concatenate(
		{text, strings.repeat(" ", gap, context.temp_allocator)},
		context.temp_allocator,
	)
}

@(private = "file")
pad_left :: proc(text: string, width: int) -> string {
	gap := max(width - strings.rune_count(text), 0)
	return strings.concatenate(
		{strings.repeat(" ", gap, context.temp_allocator), text},
		context.temp_allocator,
	)
}
