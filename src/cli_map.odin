package designobo

import "app:db"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/posix"

// `designobo` on its own: every project and page in a line each, so an agent can tell where a
// request belongs. designobo PROJECT then shows one in full, with its rules.

// About 10k tokens. Past it, the projects edited longest ago are listed without their pages.
@(private = "file")
MAP_BUDGET :: 40_000

@(private = "file")
MAP_HEAD :: `Designobo: projects and their pages, with what goes on each. Pick where the request
belongs, then designobo PROJECT shows that project in full: its rules, pages and frames.

`

@(private = "file")
MAP_FOOT :: `
Not clear where it goes? Ask the user in one line, naming the likeliest page, then save the
answer so next time it is: describe PROJECT 'What goes here.' or describe -page PAGE '...'.
How to do it: help design to make or change screens, help present to show work on a board.
`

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

	open_id, _ := strconv.parse_i64_of_base(db.pref_get("project"), 10)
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

	out := strings.builder_make()
	strings.write_string(&out, MAP_HEAD)

	cut := 0
	for project in projects {
		head := strings.builder_make()
		fmt.sbprintf(&head, "project %d %q", project.id, project.name)
		if project.id == open_id do fmt.sbprintf(&head, "  open, on page %d", project.page)
		strings.write_byte(&head, '\n')
		if description := db.project_description(project.id); description != "" {
			fmt.sbprintf(&head, "  %s\n", description)
		}

		pages := strings.builder_make()
		for page in db.list_pages(project.id) {
			fmt.sbprintf(&pages, "  page %d %q", page.id, page.name)
			if description := db.page_description(page.id); description != "" {
				fmt.sbprintf(&pages, "  %s", description)
			}
			strings.write_byte(&pages, '\n')
		}

		strings.write_string(&out, strings.to_string(head))
		fits := strings.builder_len(out) + strings.builder_len(pages) <= MAP_BUDGET
		if fits || project.id == open_id {
			strings.write_string(&out, strings.to_string(pages))
		} else {
			cut += 1
		}
	}

	if cut > 0 {
		fmt.sbprintf(
			&out,
			"\n%d projects are listed without their pages: designobo PROJECT shows them.\n",
			cut,
		)
	}
	strings.write_string(&out, MAP_FOOT)
	fmt.print(strings.to_string(out))
	return 0
}
