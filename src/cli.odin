package designobo

import "app:db"
import "app:design"
import "app:movie"
import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "core:sys/posix"

// The agent CLI: `designobo ls 3` and friends read and edit the database the open app keeps, and
// exit before any window opens. The app notices the writes and reloads.

@(private = "file")
NEW_FRAME_GAP :: 80

@(private = "file")
SCREENSHOT_MAX_W :: 1600.0

@(private = "file")
SCREENSHOT_MAX_H :: 1200.0

@(private = "file")
SECONDS_PER_MINUTE :: 60

@(private = "file")
SECONDS_PER_HOUR :: 3600

@(private = "file")
SECONDS_PER_DAY :: 86400

cli_main :: proc() -> int {
	// A closed pipe must fail a print, not kill the process before the command's transaction commits.
	posix.signal(.SIGPIPE, auto_cast posix.SIG_IGN)

	command := os.args[1]
	rest := os.args[2:]

	if command == "help" || command == "-h" || command == "--help" {
		return cli_help(strings.join(rest, " "))
	}

	if topic, ok := cli_help_topic(command, rest); ok {
		return cli_help(topic)
	}

	if command == "version" || command == "--version" || command == "-v" {
		fmt.printf("designobo %s (%s)\n", APP_VERSION, app_build_text())
		return 0
	}

	if command == "setup" do return cli_setup(rest)

	if command == "logs" do return cli_logs(rest)

	if command == "license" do return cli_license(rest)

	if command == "doctor" do return cli_doctor(rest)

	if err := cli_run(command, rest); err != "" {
		fmt.eprintln("designobo:", err)
		return 1
	}

	return 0
}

Cli_Args :: struct {
	positional: [dynamic]string,
	flags:      map[string]string,
}

// cli_parse takes flags anywhere among the arguments; bools lists those without a value.
cli_parse :: proc(raw: []string, bools: ..string) -> (Cli_Args, string) {
	args: Cli_Args

	for i := 0; i < len(raw); i += 1 {
		word := raw[i]

		is_flag := len(word) >= 2 && word[0] == '-'
		if is_flag {
			second := word[1]
			is_lower := second >= 'a' && second <= 'z'
			is_upper := second >= 'A' && second <= 'Z'
			is_flag = second == '-' || is_lower || is_upper
		}

		if !is_flag || cli_spaced(word) {
			append(&args.positional, word)
			continue
		}

		name := strings.trim_left(word, "-")
		name = strings.trim_prefix(name, "=")

		key, _, value := strings.partition(name, "=")
		is_bool := slice.contains(bools, key)
		if len(key) < len(name) {
			if is_bool {
				switch value {
				case "1", "true", "yes":
					value = "1"
				case "0", "false", "no":
					value = "0"
				case:
					return args, fmt.aprintf("-%s=%q: true or false", key, value)
				}
			}
			args.flags[key] = value
			continue
		}

		if is_bool {
			args.flags[name] = "1"
			continue
		}

		if i + 1 >= len(raw) {
			return args, fmt.aprintf("-%s needs a value", name)
		}

		args.flags[name] = raw[i + 1]
		i += 1
	}

	return args, ""
}

cli_spaced :: proc(word: string) -> bool {
	head, _, _ := strings.partition(word, "=")
	return strings.contains_any(head, " \n")
}

cli_id :: proc(args: Cli_Args, index: int) -> (i64, string) {
	id, ok := strconv.parse_i64_of_base(args.positional[index], 10)
	if !ok {
		return 0, fmt.aprintf("%q is not an id", args.positional[index])
	}

	return id, ""
}

cli_need_id :: proc(args: Cli_Args, count: int, name: string) -> (i64, string) {
	if err := cli_need(args, count, name); err != "" {
		return 0, err
	}

	return cli_id(args, 0)
}

cli_page_project :: proc(page: i64) -> (i64, string) {
	page_row, db_err := db.page_get(page, context.temp_allocator)
	project := page_row.project
	if db_err != nil {
		return project, cli_missing(db_err, "no page %d (pages PROJECT lists them)", page)
	}

	return project, ""
}

cli_has_project :: proc(project: i64) -> string {
	if _, db_err := db.project_get(project); db_err != nil {
		return cli_missing(db_err, "no project %d (projects lists them)", project)
	}

	return ""
}

// cli_missing says what a failed lookup means: the missing message for No_Rows, else what
// went wrong in the database.
cli_missing :: proc(err: db.Error, missing: string, args: ..any) -> string {
	if err == .No_Rows do return fmt.aprintf(missing, ..args)

	return cli_db_error(err)
}

// cli_db_error is the first line of db.error_message, the one without the SQL.
cli_db_error :: proc(err: db.Error) -> string {
	message := db.error_message()
	if line, ok := strings.split_lines_iterator(&message); ok do return strings.clone(line)

	return fmt.aprintf("db: %v", err)
}

cli_project :: proc(args: Cli_Args, index: int) -> (i64, string) {
	id, is_id := strconv.parse_i64_of_base(args.positional[index], 10)
	if is_id do return id, ""

	wanted_name := strings.to_lower(strings.trim_space(args.positional[index]))
	found: i64
	for project in db.project_list() or_else nil {
		if strings.to_lower(project.name) != wanted_name {
			continue
		}

		if found != 0 {
			return 0, fmt.aprintf(
				"two projects are called %q: give the id (projects lists them)",
				args.positional[index],
			)
		}

		found = project.id
	}

	if found == 0 {
		return 0, fmt.aprintf("no project %q (projects lists them)", args.positional[index])
	}

	return found, ""
}

cli_num :: proc(args: Cli_Args, name: string) -> (Maybe(f64), string) {
	text, ok := args.flags[name]
	if !ok do return nil, ""

	number, number_ok := strconv.parse_f64(strings.trim_suffix(text, "px"))
	if !number_ok || math.is_nan(number) || math.is_inf(number) {
		return nil, fmt.aprintf("-%s %q is not a number", name, text)
	}

	return number, ""
}

cli_xy :: proc(args: Cli_Args) -> (x, y: Maybe(f64), err: string) {
	x, err = cli_num(args, "x")
	if err != "" do return x, y, err

	y, err = cli_num(args, "y")

	return x, y, err
}

cli_join :: proc(parts: []string) -> string {
	return strings.join(parts, " ")
}

read_stdin :: proc() -> (string, os.Error) {
	out: [dynamic]u8
	buffer: [64 * 1024]u8

	for {
		read_count, err := os.read(os.stdin, buffer[:])
		append(&out, ..buffer[:read_count])

		if err == .EOF || err == .Broken_Pipe {
			break
		}

		if err != nil do return "", err

		if read_count == 0 do break
	}

	return string(out[:]), nil
}

cli_run :: proc(command: string, raw: []string) -> string {
	command := command
	raw := raw
	if command == "theme" {
		command = "theme list"
		if len(raw) > 0 && slice.contains(THEME_COMMANDS, raw[0]) {
			command = strings.concatenate({"theme ", raw[0]})
			raw = raw[1:]
		}
	}
	if command == "rules" && len(raw) > 0 && (raw[0] == "add" || raw[0] == "set") {
		command = strings.concatenate({"rules ", raw[0]})
		raw = raw[1:]
	}
	if command == "pages" && len(raw) > 0 {
		switch raw[0] {
		case "new", "rename", "move", "delete":
			command = strings.concatenate({"pages ", raw[0]})
			raw = raw[1:]
		}
	}

	args, err := cli_parse(raw, "force", "dashed", "solid")
	if err != "" do return err

	if _, ok := args.flags["gap"]; ok {
		return "spacing is automatic: drop -gap"
	}

	switch command {
	case "projects",
	     "new-project",
	     "ls",
	     "pages",
	     "pages new",
	     "pages rename",
	     "pages move",
	     "pages delete",
	     "rules",
	     "rules add",
	     "rules set",
	     "describe",
	     "move",
	     "new-frame",
	     "add-image",
	     "add-font",
	     "screenshot",
	     "tree",
	     "html",
	     "write",
	     "styles",
	     "text",
	     "rename",
	     "delete",
	     "detach",
	     "note",
	     "title",
	     "edit-note",
	     "caption",
	     "new-section",
	     "section",
	     "arrange",
	     "arrow",
	     "arrows",
	     "edit-arrow",
	     "delete-arrow",
	     "new-view",
	     "point",
	     "fit",
	     "new-findings",
	     "board",
	     "open",
	     "mode",
	     "theme list",
	     "theme show",
	     "theme new",
	     "theme duplicate",
	     "theme import",
	     "theme set",
	     "theme remove",
	     "theme rename",
	     "theme guidelines",
	     "theme delete",
	     "theme use":
	case:
		// designobo PROJECT: its pages and rules. designobo REFERENCE: what it names.
		if len(raw) == 0 && cli_open() == "" {
			defer db.close()
			if reference, ok := reference_parse(command); ok {
				return cli_reference(reference)
			}

			named: Cli_Args
			append(&named.positional, command)
			project, project_err := cli_project(named, 0)
			if project_err == "" && cli_has_project(project) == "" {
				return cli_project_view(project)
			}
		}

		return fmt.aprintf(
			"unknown command %q (designobo lists the projects; help design and help present list the commands)",
			command,
		)
	}

	if err = cli_open(); err != "" {
		return err
	}

	defer db.close()

	if err = cli_take_references(command, &args); err != "" {
		return err
	}

	switch command {
	case "new-project",
	     "pages new",
	     "pages rename",
	     "pages move",
	     "pages delete",
	     "rules add",
	     "rules set",
	     "describe",
	     "move",
	     "new-frame",
	     "add-image",
	     "write",
	     "styles",
	     "text",
	     "rename",
	     "delete",
	     "detach",
	     "note",
	     "title",
	     "edit-note",
	     "caption",
	     "new-section",
	     "section",
	     "arrange",
	     "arrow",
	     "edit-arrow",
	     "delete-arrow",
	     "new-view",
	     "point",
	     "fit",
	     "new-findings",
	     "mode",
	     "theme new",
	     "theme duplicate",
	     "theme import",
	     "theme set",
	     "theme remove",
	     "theme rename",
	     "theme guidelines",
	     "theme delete",
	     "theme use":
		if err := db.begin(); err != nil do return cli_db_error(err)

		err = cli_command(command, args)
		if err == "" {
			if commit_err := db.commit(); commit_err != nil do err = cli_db_error(commit_err)
		}
		if err != "" {
			db.rollback()
			return err
		}

		notify_post()
		return ""
	}

	return cli_command(command, args)
}

cli_command :: proc(command: string, args: Cli_Args) -> string {
	switch command {
	case "projects":
		return cli_projects()

	case "new-project":
		if err := cli_need(args, 1, "new-project"); err != "" {
			return err
		}

		return cli_new_project(cli_join(args.positional[:]))

	case "ls":
		if page_text, on_page := args.flags["page"]; on_page {
			page, ok := strconv.parse_i64_of_base(page_text, 10)
			if !ok do return fmt.aprintf("-page %q is not a page id", page_text)

			project, err := cli_page_project(page)
			if err != "" do return err

			return cli_ls(project, page)
		}

		if err := cli_need(args, 1, "ls"); err != "" {
			return err
		}

		project_id, err := cli_project(args, 0)
		if err != "" do return err

		return cli_ls(project_id)

	case "pages":
		if err := cli_need(args, 1, "pages"); err != "" {
			return err
		}

		project_id, err := cli_project(args, 0)
		if err != "" do return err

		return cli_pages(project_id)

	case "pages new":
		return cli_new_page(args)

	case "pages rename":
		if err := cli_need(args, 2, "pages rename"); err != "" {
			return err
		}

		page, project_id, err := cli_page(args, 0)
		if err != "" do return err

		name := strings.trim_space(cli_join(args.positional[1:]))
		if name == "" do return "a page needs a name"

		if db_err := db.page_rename(page.id, name); db_err != nil do return cli_db_error(db_err)
		if db_err := db.project_touch(project_id); db_err != nil do return cli_db_error(db_err)
		return ""

	case "rules", "rules add", "rules set", "describe":
		return cli_rules(command, args)

	case "pages move":
		return cli_move_page(args)

	case "pages delete":
		return cli_delete_page(args)

	case "move":
		return cli_move(args)

	case "new-frame":
		return cli_new_frame(args)

	case "add-image":
		return cli_add_image(args)

	case "add-font":
		if err := cli_need(args, 1, "add-font"); err != "" {
			return err
		}

		for path in args.positional {
			font_bytes, read_err := os.read_entire_file(path, context.allocator)
			if read_err != nil {
				return fmt.aprintf("can't read %s: %v", path, read_err)
			}

			family, install_err := install_font(font_bytes)
			if install_err != "" {
				return fmt.aprintf("%s %s", path, install_err)
			}

			fmt.printf("%s: font-family: '%s'\n", path, family)
		}

		notify_post()
		return ""

	case "screenshot":
		return cli_screenshot(args)

	case "note":
		return cli_note(args)
	case "title":
		return cli_title(args)
	case "edit-note":
		return cli_edit_note(args)
	case "caption":
		return cli_caption(args)
	case "new-section":
		return cli_new_section(args)
	case "section":
		return cli_section(args)
	case "arrange":
		return cli_arrange(args)
	case "arrow":
		return cli_arrow(args)
	case "arrows":
		return cli_arrows(args)
	case "edit-arrow":
		return cli_edit_arrow(args)
	case "delete-arrow":
		return cli_delete_arrow(args)
	case "new-view":
		return cli_new_view(args)
	case "new-findings":
		return cli_new_findings(args)
	case "fit":
		return cli_fit(args)
	case "point":
		return cli_point(args)
	case "board":
		return cli_board(args)
	case "open":
		return cli_open_app(args)

	case "delete":
		return cli_delete(args)
	case "detach":
		return cli_detach(args)

	case "theme list",
	     "theme show",
	     "theme new",
	     "theme duplicate",
	     "theme import",
	     "theme set",
	     "theme remove",
	     "theme rename",
	     "theme guidelines",
	     "theme delete",
	     "theme use":
		return cli_theme(command, args)

	case "tree", "html", "write", "styles", "text", "rename", "mode":
		if err := cli_need(args, 1, command); err != "" {
			return err
		}

		if command == "write" {
			layer_frame, layer, _ := cli_end(args.positional[0])
			if layer != "" {
				return fmt.aprintf(
					"%s is a layer: write %d HTML -into %s adds to it, and -replace %s takes its place",
					layer,
					layer_frame,
					layer,
					layer,
				)
			}
		}

		frame_id, id_err := cli_id(args, 0)
		if id_err != "" do return id_err

		designs, frame, frame_err := designs_of_frame(frame_id)
		if frame_err != "" do return frame_err

		return cli_frame_cmd(command, designs, frame, args)
	}

	return ""
}

cli_open :: proc() -> string {
	path := db.path()
	if path != ":memory:" && !os.exists(path) {
		return fmt.aprintf(
			"no database at %s: open the Designobo app once to create it (mise db:seed for tmp/dev.db), or set DESIGNOBO_DB",
			path,
		)
	}

	if open_err := db.open(busy_ms = 5000); open_err != nil {
		return fmt.aprintf("can't open the database: %v", open_err)
	}

	load_custom_fonts()
	installed_load()
	return ""
}

cli_projects :: proc() -> string {
	for project in db.project_list() or_else nil {
		fmt.printf(
			"%d\t%s\t%d frames\tedited %s\n",
			project.id,
			project.name,
			project.frames,
			time_ago(project.updated_at),
		)
	}

	return ""
}

cli_new_project :: proc(name: string) -> string {
	project, page, db_err := db.project_create(name)
	if db_err != nil do return cli_db_error(db_err)
	fmt.printf("project %d, page %d\n", project, page)
	return ""
}

cli_pages :: proc(project: i64) -> string {
	if err := cli_has_project(project); err != "" {
		return err
	}

	designs := load_designs(project)
	for page in db.page_list(project) or_else nil {
		frame_count := 0
		for frame in designs.frames {
			if frame.page == page.id {
				frame_count += 1
			}
		}

		fmt.printf("page %d %q %d frames\n", page.id, page.name, frame_count)
	}

	return ""
}

cli_page :: proc(args: Cli_Args, index: int) -> (db.Page, i64, string) {
	id, err := cli_id(args, index)
	if err != "" do return {}, 0, err

	project: i64
	if project, err = cli_page_project(id); err != "" {
		return {}, project, err
	}

	page: db.Page
	for listed in db.page_list(project) or_else nil {
		if listed.id == id do page = listed
	}

	return page, project, ""
}

cli_place :: proc(text: string, what: string) -> (int, string) {
	place_number, ok := strconv.parse_int(text, 10)
	if !ok || place_number < 1 {
		return 0, fmt.aprintf("%s%q is not a place among the pages: 1 is first", what, text)
	}

	return place_number - 1, ""
}

cli_new_page :: proc(args: Cli_Args) -> string {
	if err := cli_need(args, 2, "pages new"); err != "" {
		return err
	}

	project, err := cli_project(args, 0)
	if err != "" do return err

	if err := cli_has_project(project); err != "" {
		return err
	}

	name := strings.trim_space(cli_join(args.positional[1:]))
	if name == "" do return "a page needs a name"

	about := strings.join(strings.fields(args.flags["describe"], context.temp_allocator), " ")
	if about == "" {
		return "a page needs -describe 'what goes on it', in one line"
	}
	if len(about) > DESCRIPTION_MAX {
		return fmt.aprintf("-describe is one line under %d characters", DESCRIPTION_MAX)
	}

	page_index := -1
	if at_text, ok := args.flags["at"]; ok {
		page_index, err = cli_place(at_text, "-at ")
		if err != "" do return err
	}

	page, db_err := db.page_create(project, name)
	if db_err != nil do return cli_db_error(db_err)
	if db_err = db.page_set_description(page, about); db_err != nil do return cli_db_error(db_err)
	if page_index >= 0 {
		if db_err = db.page_move(project, page, page_index); db_err != nil do return cli_db_error(db_err)
	}
	if db_err = db.project_touch(project); db_err != nil do return cli_db_error(db_err)

	fmt.printf("page %d %q\n", page, name)
	return ""
}

cli_move_page :: proc(args: Cli_Args) -> string {
	if err := cli_need(args, 2, "pages move"); err != "" {
		return err
	}

	page, project, err := cli_page(args, 0)
	if err != "" do return err

	new_index: int
	new_index, err = cli_place(args.positional[1], "")
	if err != "" do return err

	if db_err := db.page_move(project, page.id, new_index); db_err != nil do return cli_db_error(db_err)
	if db_err := db.project_touch(project); db_err != nil do return cli_db_error(db_err)
	return cli_pages(project)
}

cli_delete_page :: proc(args: Cli_Args) -> string {
	if err := cli_need(args, 1, "pages delete"); err != "" {
		return err
	}

	page, project, err := cli_page(args, 0)
	if err != "" do return err

	if len(db.page_list(project) or_else nil) <= 1 {
		return fmt.aprintf(
			"page %d is the only page of project %d, and a project keeps at least one (pages new PROJECT NAME -describe TEXT adds another)",
			page.id,
			project,
		)
	}

	designs := load_designs(project)
	gone := make([dynamic]i64)
	frame_list := strings.builder_make()
	frame_count := 0
	for frame in designs.frames {
		if frame.page != page.id {
			continue
		}
		append(&gone, frame.id)

		separator := ""
		if frame_count > 0 do separator = ", "

		fmt.sbprintf(&frame_list, "%s%d %q", separator, frame.id, frame.name)
		frame_count += 1
	}

	if frame_count > 0 && args.flags["force"] != "1" {
		return fmt.aprintf(
			"page %d %q has %d frames: %s. pages delete %d -force deletes them with it, and frames on other pages that place them get their layers instead; move FRAME -page PAGE keeps one",
			page.id,
			page.name,
			frame_count,
			strings.to_string(frame_list),
			page.id,
		)
	}

	detaching: Detaching
	if err = detach_users(designs, gone[:], &detaching); err != "" do return err
	if err = move_detached_arrows(detaching); err != "" do return err
	if err = save_designs(designs, detached_frames(detaching), gone[:]); err != "" do return err

	if db_err := db.page_delete(page.id); db_err != nil do return cli_db_error(db_err)
	if db_err := db.project_touch(project); db_err != nil do return cli_db_error(db_err)

	if frame_count == 0 {
		fmt.printf("deleted page %d %q, which had no frames\n", page.id, page.name)
	} else {
		fmt.printf(
			"deleted page %d %q and its %d frames: %s\n",
			page.id,
			page.name,
			frame_count,
			strings.to_string(frame_list),
		)
	}
	print_detached(detaching)

	return ""
}

// Every page of the project, or only page `only`.
cli_ls :: proc(id: i64, only: i64 = 0) -> string {
	project, db_err := db.project_get(id)
	if db_err != nil do return cli_missing(db_err, "no project %d (projects lists them)", id)

	name := project.name
	designs := load_designs(id)

	fmt.printf("project %d %q\n", id, name)
	cli_ls_about(project.description, project.rules)
	for page in db.page_list(id) or_else nil {
		if only != 0 && page.id != only do continue

		fmt.printf("page %d %q\n", page.id, page.name)
		cli_ls_about(page.description, page.rules)

		for frame in designs.frames {
			if frame.page != page.id || !read_design(designs, frame) {
				continue
			}

			line := strings.builder_make()
			if !is_design(frame) {
				fmt.sbprintf(
					&line,
					"  %s %d %q %s at %s,%s",
					frame.kind,
					frame.id,
					frame.name,
					frame_size_text(frame.doc),
					design.css_format_float(frame.x),
					design.css_format_float(frame.y),
				)

				if parent := find_design(designs, frame.parent); parent != nil {
					relation := " caption of %d"
					switch {
					case is_section(parent):
						relation = " in section %d"
					case frame.kind == "pointer":
						relation = " points into %d"
					case frame.kind == "disc":
						relation = " finding on %d"
					case frame.kind == "marker":
						relation = " marks %d"
					}

					fmt.sbprintf(&line, relation, parent.id)
				}

				fmt.println(strings.to_string(line))
				continue
			}

			fmt.sbprintf(
				&line,
				"  frame %d %q %s at %s,%s <%s/>",
				frame.id,
				frame.name,
				frame_size_text(frame.doc),
				design.css_format_float(frame.x),
				design.css_format_float(frame.y),
				design.component_tag(frame.name),
			)

			if parent := find_design(designs, frame.parent); parent != nil {
				fmt.sbprintf(&line, " in section %d", parent.id)
			}

			if is_image_frame(frame) do strings.write_string(&line, " image")

			fmt.println(strings.to_string(line))
		}

		for arrow in db.arrow_list(page.id) or_else nil {
			fmt.printf("  %s\n", arrow_line(arrow))
		}
	}

	return ""
}

frame_size_text :: proc(doc: design.Document) -> string {
	summary, err := design.tree_summary(doc, doc.root.id, 0, nil)
	if err != "" do return ""

	width := "fit"
	height := "fit"
	if w, ok := summary.w.?; ok {
		width = design.css_format_float(w)
	}
	if h, ok := summary.h.?; ok {
		height = design.css_format_float(h)
	}

	if doc.hug_w do width = "fit"
	if doc.hug_h do height = "fit"

	return fmt.aprintf("%sx%s", width, height)
}

cli_new_frame :: proc(args: Cli_Args) -> string {
	page, err := cli_need_id(args, 2, "new-frame")
	if err != "" do return err

	name := strings.trim_space(cli_join(args.positional[1:]))
	css, import_err := import_images(args.flags["styles"])
	if import_err != "" do return import_err
	styles := parse_styles(css)

	for size_flag in ([]string{"w", "h"}) {
		value, ok := args.flags[size_flag]
		if !ok do continue

		if !strings.has_suffix(value, "px") do value = fmt.aprintf("%spx", value)

		property := "height"
		if size_flag == "w" do property = "width"
		if property in styles {
			return fmt.aprintf(
				"-%s and %s in -styles both size the frame: drop one",
				size_flag,
				property,
			)
		}
		styles[property] = value
	}

	frame, new_err := cli_create_frame(page, name, styles, args)
	if new_err != "" do return new_err

	fmt.printf(
		"frame %d %q, root %s, at %s,%s\n",
		frame.id,
		frame.name,
		frame.doc.root.id,
		design.css_format_float(frame.x),
		design.css_format_float(frame.y),
	)
	return ""
}

cli_add_image :: proc(args: Cli_Args) -> string {
	page, err := cli_need_id(args, 2, "add-image")
	if err != "" do return err

	path := cli_join(args.positional[1:])
	item: Image_In
	if movie.path_is_video(path) {
		full_path, path_err := os.get_absolute_path(path, context.allocator)
		if path_err != nil do return fmt.aprintf("can't read %s: %v", path, path_err)

		video_err: movie.Error
		item, video_err = video_in(full_path)
		if video_err != nil do return video_problem_cli(full_path, video_err)
	} else {
		read_err: os.Error
		item.bytes, read_err = os.read_entire_file(path, context.allocator)
		if read_err != nil {
			return fmt.aprintf("can't read %s: %v", path, read_err)
		}
	}

	url, image_w, image_h, store_err := store_item(item)
	if store_err != "" do return fmt.aprintf("%s %s", path, store_err)

	url = strings.clone(url)

	wanted_width: Maybe(f64)
	if wanted_width, err = cli_num(args, "w"); err != "" {
		return err
	}

	wanted := wanted_width.? or_else 0
	if wanted > 0 {
		image_h = max(1, math.round(image_h * wanted / image_w))
		image_w = wanted
	}

	name := args.flags["name"]
	if name == "" do name = image_name(path)

	styles := image_frame_styles(url, image_w, image_h)
	if item.video != "" do styles = video_frame_styles(image_w, image_h)
	frame, new_err := cli_create_frame(page, name, styles, args, reject_warnings = false)
	if new_err != "" do return new_err

	if item.video != "" {
		stored := Stored_Image {
			name  = name,
			video = item.video,
		}
		if err = cli_fill_with_video(frame.id, stored); err != "" do return err
	}

	fmt.printf(
		"frame %d %q %sx%s at %s,%s\n",
		frame.id,
		frame.name,
		design.css_format_float(image_w),
		design.css_format_float(image_h),
		design.css_format_float(frame.x),
		design.css_format_float(frame.y),
	)
	return ""
}

cli_fill_with_video :: proc(frame_id: i64, video: Stored_Image) -> string {
	designs, frame, err := designs_of_frame(frame_id)
	if err != "" do return err
	if !read_design(designs, frame) do return frame.err

	frame.doc, err = video_fill_frame(frame.doc, &designs.library, video)
	if err != "" do return err

	frame.edited = true
	return save_designs(designs, {frame})
}

// parse_styles reads CSS declarations, as a style attribute has them.
parse_styles :: proc(text: string) -> design.Styles {
	styles := make(design.Styles)
	for declaration in design.parse_style_attr(text) {
		styles[declaration.prop] = declaration.value
	}

	return styles
}

// cli_new_design adds an empty frame to a page, right of what's there.
cli_create_frame :: proc(
	page: i64,
	name: string,
	styles: design.Styles,
	args: Cli_Args,
	reject_warnings := true,
) -> (
	^Design,
	string,
) {
	placement, err := cli_placement(args)
	if err != "" do return nil, err

	designs, frame, new_err := cli_new_design(page, name, placement)
	if new_err != "" do return nil, new_err

	if len(styles) > 0 {
		styled_doc, result, style_err := design.update_styles(
			frame.doc,
			{frame.doc.root.id},
			styles,
		)
		if style_err == "" && reject_warnings {
			style_err = design.rejected(result.warnings[:])
		}
		if style_err != "" do return nil, style_err

		frame.doc = styled_doc
	}

	if err = save_designs(designs, {frame}); err != "" {
		return nil, err
	}

	return frame, cli_place_new(page, frame, args)
}

cli_new_design :: proc(
	page: i64,
	name: string,
	placement: Placement,
) -> (
	^Designs,
	^Design,
	string,
) {
	project_id, err := cli_page_project(page)
	if err != "" do return nil, nil, err

	designs := load_designs(project_id)
	if err = placement_check(designs, page, placement); err != "" {
		return nil, nil, err
	}

	spot := page_spot(designs, page, 0, placement.x, placement.y)
	frame, new_err := new_design(designs, page, name, spot.x, spot.y)
	return designs, frame, new_err
}

page_spot :: proc(designs: ^Designs, page, skip: i64, x, y: Maybe(f64)) -> [2]f64 {
	right, top: Maybe(f64)

	for frame in designs.frames {
		is_skipped := frame.page != page || frame.id == skip || frame.kind == "title"
		if is_skipped || !read_design(designs, frame) {
			continue
		}

		frame_right := frame.x + design.frame_size(frame.doc).w + NEW_FRAME_GAP
		current_right := right.? or_else frame.x
		current_top := top.? or_else frame.y
		right = max(current_right, frame_right)
		top = min(current_top, frame.y)
	}

	right_edge := right.? or_else 0
	top_edge := top.? or_else 0
	spot_x := x.? or_else right_edge
	spot_y := y.? or_else top_edge

	return {spot_x, spot_y}
}

cli_delete :: proc(args: Cli_Args) -> string {
	if err := cli_need(args, 1, "delete"); err != "" {
		return err
	}

	frame_ids := make([dynamic]i64)
	layers_by_frame := make(map[i64][dynamic]string)
	layer_frame_order := make([dynamic]i64)

	for part in strings.split(cli_join(args.positional[:]), ",") {
		id := strings.trim_space(part)
		if id == "" do continue

		head, dash, _ := strings.partition(id, "-")
		frame_id, ok := strconv.parse_i64_of_base(head, 10)
		if !ok {
			return fmt.aprintf(
				"%q is not an id: give a frame, note, view or section (412), or a layer (412-5)",
				id,
			)
		}

		if dash == "" {
			append(&frame_ids, frame_id)
			continue
		}

		if frame_id not_in layers_by_frame {
			layers_by_frame[frame_id] = make([dynamic]string)
			append(&layer_frame_order, frame_id)
		}

		append(&layers_by_frame[frame_id], id)
	}

	for frame_id in layer_frame_order {
		if slice.contains(frame_ids[:], frame_id) {
			continue
		}

		designs, frame, err := designs_of_frame(frame_id)
		if err != "" do return err

		layer_args := args
		layer_args.positional = make([dynamic]string)
		frame_text := fmt.aprintf("%d", frame_id)
		layer_list := strings.join(layers_by_frame[frame_id][:], ",")
		append(&layer_args.positional, frame_text, layer_list)

		if err = cli_frame_cmd("delete", designs, frame, layer_args); err != "" {
			return err
		}
	}

	for id in frame_ids {
		if _, _, db_err := db.frame_place(id); db_err != nil {
			return cli_missing(db_err, "no frame %d", id)
		}
	}

	// What happened is printed once all of it has, so a failure prints only its error.
	out := strings.builder_make()
	touched_pages := make([dynamic]i64)
	for id in frame_ids {
		_, page := db.frame_place(id) or_continue

		if err := cli_delete_frame(id, frame_ids[:], &out); err != "" {
			return err
		}

		if !slice.contains(touched_pages[:], page) {
			append(&touched_pages, page)
		}
	}

	for page in touched_pages {
		if err := repin_title(page); err != "" {
			return err
		}
	}

	fmt.print(strings.to_string(out))
	return ""
}

// cli_delete_frame deletes frame id and the notes on it, detached in the frames that place it
// but aren't deleted with it, together. What it did goes to out, or is printed.
cli_delete_frame :: proc(id: i64, together: []i64 = nil, out: ^strings.Builder = nil) -> string {
	project_id, _, db_err := db.frame_place(id)
	if db_err != nil do return cli_missing(db_err, "no frame %d", id)

	designs := load_designs(project_id)
	deleted_ids := make([dynamic]i64)
	reparented := make([dynamic]^Design)
	append(&deleted_ids, id)

	deleted_frame := find_design(designs, id)
	for frame in designs.frames {
		if frame.parent != id do continue

		deleting_section := deleted_frame != nil && is_section(deleted_frame)
		if is_note(frame) && !deleting_section {
			append(&deleted_ids, frame.id)
		} else {
			frame.parent = 0
			append(&reparented, frame)
		}
	}

	gone := make([dynamic]i64)
	append(&gone, ..deleted_ids[:])
	for other in together {
		if !slice.contains(gone[:], other) do append(&gone, other)
	}

	detaching: Detaching
	if err := detach_users(designs, gone[:], &detaching); err != "" {
		return err
	}
	if err := move_detached_arrows(detaching); err != "" do return err

	for deleted_id in deleted_ids {
		if db_err := db.arrow_delete_by_frame(deleted_id); db_err != nil do return cli_db_error(db_err)
	}

	section_id: i64
	if deleted_frame != nil && deleted_frame.parent != 0 {
		parent := find_design(designs, deleted_frame.parent)
		if parent != nil && is_section(parent) {
			section_id = parent.id
		}
	}

	name := ""
	if deleted_frame != nil do name = deleted_frame.name

	changed := make([dynamic]^Design)
	append(&changed, ..reparented[:])
	append(&changed, ..detached_frames(detaching))
	if err := save_designs(designs, changed[:], deleted_ids[:], together); err != "" {
		return err
	}

	kind := "frame"
	if deleted_frame != nil do kind = kind_word(deleted_frame)

	printed := strings.builder_make()
	fmt.sbprintf(&printed, "deleted %s %d %q", kind, id, name)
	if len(deleted_ids) > 1 {
		fmt.sbprintf(&printed, " and %d notes on it", len(deleted_ids) - 1)
	}
	fmt.sbprintln(&printed)
	strings.write_string(&printed, detached_lines(detaching))

	if out != nil {
		strings.write_string(out, strings.to_string(printed))
	} else {
		fmt.print(strings.to_string(printed))
	}

	if section_id == 0 do return ""

	_, page, _ := db.frame_place(section_id)
	board, board_err := board_open(page)
	if board_err != "" do return board_err

	section_frame := find_design(board.designs, section_id)
	if err := fit_section(&board, section_frame); err != "" {
		return err
	}

	return board_save(&board)
}

// cli_detach detaches instances (412-5) into the layers they draw, or a frame (412) wherever it
// is placed.
cli_detach :: proc(args: Cli_Args) -> string {
	if err := cli_need(args, 1, "detach"); err != "" {
		return err
	}

	out := strings.builder_make()
	for part in strings.split(cli_join(args.positional[:]), ",") {
		id := strings.trim_space(part)
		if id == "" do continue

		head, dash, _ := strings.partition(id, "-")
		frame_id, ok := strconv.parse_i64_of_base(head, 10)
		if !ok {
			return fmt.aprintf("%q is not an id: give an instance (412-5) or a frame (412)", id)
		}

		designs, frame, err := designs_of_frame(frame_id)
		if err != "" do return err

		detaching: Detaching
		if dash == "" {
			err = detach_users(designs, {frame_id}, &detaching)
		} else {
			instance, found := design.instance_of(frame.doc, id)
			if !found {
				return fmt.aprintf(
					"%s is not an instance in frame %d (tree %d lists its layers)",
					id,
					frame_id,
					frame_id,
				)
			}
			fmt.sbprintf(
				&out,
				"detached %s <%s> in frame %d %q\n",
				id,
				instance.tag,
				frame.id,
				short_name(frame.name),
			)
			err = detach_in(designs, frame, id, &detaching)
		}
		if err != "" do return err

		if dash == "" {
			if len(detaching.frames) == 0 {
				return fmt.aprintf(
					"frame %d %q isn't placed anywhere",
					frame.id,
					short_name(frame.name),
				)
			}
			strings.write_string(&out, detached_lines(detaching))
		}

		if err = move_detached_arrows(detaching); err != "" do return err
		if err = save_designs(designs, detached_frames(detaching)); err != "" do return err
	}

	fmt.print(strings.to_string(out))
	return ""
}

cli_move :: proc(args: Cli_Args) -> string {
	id, err := cli_need_id(args, 1, "move")
	if err != "" do return err

	designs, frame, frame_err := designs_of_frame(id)
	if frame_err != "" do return frame_err

	if frame.kind == "title" {
		return(
			"the title stays above everything on its page by itself; title PAGE TEXT changes its words" \
		)
	}

	if len(args.positional) > 1 {
		return fmt.aprintf("move %d takes one id; -page PAGE moves it to another page", id)
	}

	page := frame.page
	page_info: db.Page
	project := designs.project
	if page_text, ok := args.flags["page"]; ok {
		parsed_page, parsed_ok := strconv.parse_i64_of_base(page_text, 10)
		if !parsed_ok do return fmt.aprintf("-page %q is not a page id", page_text)

		page = parsed_page
	}

	if project, err = cli_page_project(page); err != "" {
		return err
	}

	for listed in db.page_list(project) or_else nil {
		if listed.id == page do page_info = listed
	}

	x, y: Maybe(f64)
	if x, y, err = cli_xy(args); err != "" {
		return err
	}

	if designs.project != project {
		return fmt.aprintf(
			"page %d is in project %d and frame %d in project %d: move takes a frame to another page of its project",
			page,
			project,
			id,
			designs.project,
		)
	}

	placement, placement_err := cli_placement(args)
	if placement_err != "" do return placement_err

	same_page := frame.page == page
	has_placement := placement.side != "" || placement.section != 0
	if same_page && has_placement {
		if err = cli_place_new(page, frame, args); err != "" {
			return err
		}

		if err = repin_title(page); err != "" {
			return err
		}

		fmt.printf(
			"%s %d %q at %s,%s\n",
			kind_word(frame),
			frame.id,
			frame.name,
			design.css_format_float(frame.x),
			design.css_format_float(frame.y),
		)
		return ""
	}

	_, has_x := x.?
	_, has_y := y.?
	if same_page && !has_x && !has_y {
		return fmt.aprintf(
			"move %d where? -right-of, -left-of, -below or -above ID, -in SECTION, -x and -y, or -page PAGE",
			id,
		)
	}

	if same_page {
		x = x.? or_else frame.x
		y = y.? or_else frame.y
	} else {
		frame.position = 0
		for other in designs.frames {
			if other.page == page {
				frame.position = max(frame.position, other.position + 1)
			}
		}
	}

	spot := page_spot(designs, page, frame.id, x, y)
	dx := spot.x - frame.x
	dy := spot.y - frame.y

	moved := make([dynamic]^Design)
	append(&moved, frame)
	// moved grows while we walk it
	for parent in moved {
		for other in designs.frames {
			if other.parent == parent.id && !slice.contains(moved[:], other) {
				append(&moved, other)
			}
		}
	}

	from_page := frame.page
	for moved_frame in moved {
		if moved_frame != frame {
			moved_frame.x = moved_frame.x + dx
			moved_frame.y = moved_frame.y + dy
		}

		moved_frame.page = page
		if from_page != page {
			if db_err := db.arrow_move_by_frame(moved_frame.id, page); db_err != nil do return cli_db_error(db_err)
		}
	}

	if from_page != page {
		parent := find_design(designs, frame.parent)
		if parent != nil && parent.page != page {
			frame.parent = 0
		}
	}

	frame.x = spot.x
	frame.y = spot.y
	if err = save_designs(designs, moved[:]); err != "" {
		return err
	}

	if from_page == page && frame.parent != 0 {
		board, board_err := board_open(page)
		if board_err != "" do return board_err

		moved_on_board := find_design(board.designs, frame.id)
		if section_frame := section_of(&board, moved_on_board); section_frame != nil {
			if err = fit_section(&board, section_frame); err != "" {
				return err
			}

			if err = board_save(&board); err != "" {
				return err
			}
		}
	}

	if err = repin_title(page); err != "" {
		return err
	}

	if from_page != page {
		if err = repin_title(from_page); err != "" {
			return err
		}
	}

	fmt.printf(
		"%s %d %q on page %d %q at %s,%s\n",
		kind_word(frame),
		frame.id,
		frame.name,
		page,
		page_info.name,
		design.css_format_float(frame.x),
		design.css_format_float(frame.y),
	)
	return ""
}

Frame_Edit :: struct {
	command: string,
	args:    Cli_Args,
	designs: ^Designs,
	frame:   ^Design,
	source:  string,
	ids:     []string,
	node:    string,
	name:    string,
}

cli_frame_cmd :: proc(
	command: string,
	designs: ^Designs,
	frame: ^Design,
	args: Cli_Args,
) -> string {
	edit := Frame_Edit {
		command = command,
		args    = args,
		designs = designs,
		frame   = frame,
	}

	switch command {
	case "tree":
		node_id := args.flags["node"]
		if node_id == "" {
			node_id = frame.doc.root.id
		}

		depth := 3
		if depth_text := args.flags["depth"]; depth_text != "" {
			parsed_depth, ok := strconv.parse_int(depth_text, 10)
			if !ok do return fmt.aprintf("-depth %q is not a number", depth_text)

			depth = parsed_depth
		}

		summary, err := design.tree_summary(frame.doc, node_id, depth, &designs.library)
		if err != "" do return err

		fmt.print(design.summary_string(summary))
		return ""

	case "html":
		node_id := args.flags["node"]
		if node_id == "" {
			node_id = frame.doc.root.id
		}

		out, err := design.write_html(frame.doc, node_id, &designs.library, false)
		if err != "" do return err

		fmt.println(out)
		return ""

	case "write":
		edit.source = cli_join(args.positional[1:])

		if edit.source == "" || edit.source == "-" {
			stdin_text, read_err := read_stdin()
			if read_err != nil do return fmt.aprint(read_err)

			edit.source = stdin_text
		}

		if strings.trim_space(edit.source) == "" {
			return "no HTML to write"
		}

		imported, import_err := import_images(edit.source)
		if import_err != "" do return import_err
		edit.source = imported

		if err := cli_edit(&edit); err != "" {
			return err
		}

		fmt.println("wrote", strings.join(edit.ids, " "))
		cli_warn_fixed_colours(
			design.style_attrs(edit.source, context.temp_allocator),
			designs,
			frame,
		)
		return ""

	case "styles":
		if err := cli_need(args, 3, "styles"); err != "" {
			return err
		}

		css, import_err := import_images(cli_join(args.positional[2:]))
		if import_err != "" do return import_err

		styles := parse_styles(css)
		if len(styles) == 0 {
			return "styles are CSS declarations, such as 'padding: 24px; background: #fff'"
		}

		edit.source = css
		edit.ids = root_ids(frame, strings.split(args.positional[1], ","))
		err := cli_edit(&edit)
		if err == "" {
			cli_warn_fixed_colours({cli_join(args.positional[2:])}, designs, frame)
		}
		return err

	case "text":
		if err := cli_need(args, 3, "text"); err != "" {
			return err
		}

		return cli_edit(&edit)

	case "mode":
		if err := cli_need(args, 2, "mode"); err != "" {
			return err
		}
		if args.positional[1] != "light" && args.positional[1] != "dark" {
			return fmt.aprintf("mode is light or dark, not %q", args.positional[1])
		}

		return cli_edit(&edit)

	case "rename":
		if err := cli_need(args, 3, "rename"); err != "" {
			return err
		}

		renamed_ids := root_ids(frame, args.positional[1:2])
		edit.node = renamed_ids[0]
		edit.name = cli_join(args.positional[2:])
		if edit.node != frame.doc.root.id {
			return cli_edit(&edit)
		}

		// Read under the old name, which their tags still say.
		placers := placing(edit.designs, frame.id, context.allocator)
		frame.name = design.cap_name(strings.trim_space(edit.name))
		names_gen += 1
		if err := cli_edit(&edit); err != "" {
			return err
		}

		retagged := make([dynamic]^Design)
		for placer in placers {
			doc, changed, err := design.retag_instances(placer.doc, frame.id, frame.name)
			if err != "" {
				return fmt.aprintf(
					"frame %d %q places %s: %s",
					placer.id,
					short_name(placer.name),
					frame.name,
					err,
				)
			}
			if changed {
				placer.doc = doc
				placer.edited = true
				append(&retagged, placer)
			}
		}

		return save_designs(edit.designs, retagged[:])

	case "delete":
		if err := cli_need(args, 2, "delete"); err != "" {
			return err
		}

		return cli_edit(&edit)
	}

	return ""
}

// cli_edit applies edit to the frame's document and saves it.
cli_edit :: proc(edit: ^Frame_Edit) -> string {
	doc, err := apply_edit(edit.frame.doc, edit)
	if err != "" do return err

	edit.frame.doc = doc
	edit.frame.edited = true
	return save_designs(edit.designs, {edit.frame})
}

apply_edit :: proc(doc: design.Document, edit: ^Frame_Edit) -> (design.Document, string) {
	args := edit.args

	switch edit.command {
	case "write":
		result: design.Write_Result
		out: design.Document
		err: string

		if replace_id := args.flags["replace"]; replace_id != "" {
			out, result, err = design.replace_html(
				doc,
				replace_id,
				edit.source,
				&edit.designs.library,
			)
		} else {
			target := write_target(doc, args)
			out, result, err = design.insert_html(doc, target, edit.source, &edit.designs.library)
		}

		edit.ids = result.ids
		if err == "" {
			err = design.rejected(result.warnings[:])
		}

		return out, err

	case "styles":
		styles := parse_styles(edit.source)
		out, result, err := design.update_styles(doc, edit.ids, styles)
		if err == "" {
			err = design.rejected(result.warnings[:])
		}

		return out, err

	case "text":
		out, warnings, err := design.set_text(
			doc,
			args.positional[1],
			cli_join(args.positional[2:]),
		)
		if err == "" {
			err = design.rejected(warnings[:])
		}

		return out, err

	case "rename":
		return design.rename(doc, edit.node, edit.name)

	case "mode":
		return design.set_mode(doc, args.positional[1] == "dark")

	case "delete":
		out, _, err := design.delete_nodes(doc, strings.split(args.positional[1], ","))
		return out, err
	}

	return doc, ""
}

// root_ids lets "frame" stand for the frame's root layer.
root_ids :: proc(frame: ^Design, ids: []string) -> []string {
	out := make([]string, len(ids))
	for id, i in ids {
		trimmed := strings.trim_space(id)
		if trimmed == "frame" || trimmed == "root" {
			trimmed = frame.doc.root.id
		}

		out[i] = trimmed
	}

	return out
}

write_target :: proc(doc: design.Document, args: Cli_Args) -> design.Target {
	if before_id := args.flags["before"]; before_id != "" {
		return design.Before_Node{before_id}
	}

	if after_id := args.flags["after"]; after_id != "" {
		return design.After_Node{after_id}
	}

	into := design.Into {
		parent_id = doc.root.id,
	}

	into_id := args.flags["into"]
	if into_id != "" && into_id != "frame" && into_id != "root" {
		into.parent_id = into_id
	}

	if index_text := args.flags["index"]; index_text != "" {
		if index, ok := strconv.parse_int(index_text, 10); ok {
			into.index = index
		}
	}

	return into
}

// cli_screenshot draws the frame alone, as the canvas does.
cli_screenshot :: proc(args: Cli_Args) -> string {
	if err := cli_need(args, 1, "screenshot"); err != "" do return err

	id, layer, err := cli_end(args.positional[0])
	if err != "" do return err

	designs, frame, frame_err := designs_of_frame(id)
	if frame_err != "" do return frame_err

	png_path := args.flags["o"]
	if png_path == "" {
		temp_dir, _ := os.temp_directory(context.allocator)
		file_id := fmt.aprint(id)
		if layer != "" do file_id, _ = strings.replace_all(layer, "/", "-")

		png_path = fmt.aprintf(
			"%s/designobo-frame-%s.png",
			strings.trim_right(temp_dir, "/"),
			file_id,
		)
	}

	absolute_path, path_err := os.get_absolute_path(png_path, context.allocator)
	if path_err == nil do png_path = absolute_path

	crop, zoom, crop_err := cli_crop(args)
	if crop_err != "" do return crop_err

	if layer != "" {
		if crop != nil do return "-crop is in the frame's px: give the frame, or the layer without -crop"

		box, box_err := layer_box(designs, frame, layer)
		if box_err != "" do return box_err

		crop = box
	}

	max_size := [2]f64{SCREENSHOT_MAX_W, SCREENSHOT_MAX_H} * PICTURE_DENSITY
	picture, picture_err := frame_picture(designs, frame, crop, zoom * PICTURE_DENSITY, max_size)
	if picture_err != "" do return fmt.aprintf("can't draw the frame: %s", picture_err)

	if !save_png(png_path, picture.pixels, picture.w, picture.h) {
		return fmt.aprintf("can't save %s", png_path)
	}

	fmt.println(png_path)
	return ""
}

cli_open_app :: proc(args: Cli_Args) -> string {
	reference: Reference
	if frame_text, has_frame := args.flags["frame"]; has_frame {
		if len(args.positional) > 0 do return "open takes a project and page, or -frame, not both"

		reference.items = strings.split(frame_text, ",")
		for item in reference.items {
			if _, ok := reference_item_frame(item); !ok {
				return fmt.aprintf("%q is not a frame's id", item)
			}
		}
	} else {
		if err := cli_need(args, 1, "open"); err != "" do return err

		project, err := cli_project(args, 0)
		if err != "" do return err
		if err = cli_has_project(project); err != "" do return err

		reference.project = project
		if len(args.positional) > 1 {
			reference.page, err = cli_id(args, 1)
			if err != "" do return err
		}
	}
	if err := reference_resolve(&reference); err != "" do return err

	if reference.page != 0 {
		db_err := db.project_set_page(reference.project, reference.page)
		if db_err != nil do return cli_db_error(db_err)
	}

	project := reference.project
	if db_err := db.pref_set("project", fmt.aprintf("%d", project)); db_err != nil {
		return cli_db_error(db_err)
	}
	onboarded := db.pref_get("onboarded") or_else ""
	if onboarded == "" {
		if db_err := db.pref_set("onboarded", "1"); db_err != nil do return cli_db_error(db_err)
	}

	shown, ask_err := open_ask(reference)
	if ask_err != nil do return cli_db_error(ask_err)
	if shown {
		fmt.printf("showed %s in the open app on %s\n", reference_text(reference), db.path())
		return ""
	}

	binary_path, binary_err := os.get_executable_path(context.allocator)
	if binary_err != nil do return fmt.aprint("can't find this binary:", binary_err)

	env, _ := os.environ(context.allocator)
	env_list := make([dynamic]string)
	for entry in env {
		if strings.has_prefix(entry, "DESIGNOBO_DB=") do continue

		append(&env_list, entry)
	}

	append(&env_list, fmt.aprintf("DESIGNOBO_DB=%s", db.path()))

	description := os.Process_Desc {
		command = {binary_path, "app"},
		env     = env_list[:],
	}
	if _, start_err := os.process_start(description); start_err != nil {
		return fmt.aprint("the app failed to start:", start_err)
	}

	fmt.printf("opened %s in the app on %s\n", reference_text(reference), db.path())
	return ""
}
