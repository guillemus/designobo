package designobo

import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "db"
import d "design"

// The agent CLI: `designobo ls 3` and friends read and edit the database the open app keeps, and
// exit before any window opens. The app notices the writes and reloads.

cli_main :: proc() -> int {
	cmd, rest := os.args[1], os.args[2:]
	if cmd == "help" || cmd == "-h" || cmd == "--help" do return cli_help(strings.join(rest, " "))
	if topic, ok := cli_help_topic(cmd, rest); ok do return cli_help(topic)
	if cmd == "setup" do return cli_setup(rest)

	if err := cli_run(cmd, rest); err != "" {
		fmt.eprintln("designobo:", err)
		return 1
	}
	return 0
}

Cli_Args :: struct {
	pos:   [dynamic]string,
	flags: map[string]string,
}

// cli_parse takes flags anywhere among the arguments; bools lists those without a value.
cli_parse :: proc(raw: []string, bools: ..string) -> (a: Cli_Args, err: string) {
	for i := 0; i < len(raw); i += 1 {
		s := raw[i]
		if len(s) < 2 ||
		   s[0] != '-' ||
		   !(s[1] == '-' || s[1] >= 'a' && s[1] <= 'z' || s[1] >= 'A' && s[1] <= 'Z') ||
		   cli_spaced(s) {
			append(&a.pos, s)
			continue
		}

		name := strings.trim_left(s, "-")
		name = strings.trim_prefix(name, "=")

		if k, _, v := strings.partition(name, "="); len(k) < len(name) {
			a.flags[k] = v
			continue
		}

		is_bool := false
		for b in bools do is_bool ||= b == name

		if is_bool {
			a.flags[name] = "1"
			continue
		}

		if i + 1 >= len(raw) do return a, fmt.aprintf("-%s needs a value", name)
		a.flags[name] = raw[i + 1]
		i += 1
	}

	return a, ""
}

cli_spaced :: proc(s: string) -> bool {
	head, _, _ := strings.partition(s, "=")
	return strings.contains_any(head, " \n")
}

cli_id :: proc(a: Cli_Args, i: int) -> (i64, string) {
	v, ok := strconv.parse_i64_of_base(a.pos[i], 10)
	if !ok do return 0, fmt.aprintf("%q is not an id", a.pos[i])
	return v, ""
}

cli_project :: proc(a: Cli_Args, i: int) -> (i64, string) {
	if v, ok := strconv.parse_i64_of_base(a.pos[i], 10); ok do return v, ""
	want := strings.to_lower(strings.trim_space(a.pos[i]))
	found: i64
	for p in db.list_projects() do if strings.to_lower(p.name) == want {
		if found != 0 do return 0, fmt.aprintf("two projects are called %q: give the id (projects lists them)", a.pos[i])
		found = p.id
	}
	if found == 0 do return 0, fmt.aprintf("no project %q (projects lists them)", a.pos[i])
	return found, ""
}

cli_num :: proc(a: Cli_Args, name: string) -> (Maybe(f64), string) {
	s, ok := a.flags[name]
	if !ok do return nil, ""
	v, vok := strconv.parse_f64(strings.trim_suffix(s, "px"))
	if !vok do return nil, fmt.aprintf("-%s %q is not a number", name, s)
	return v, ""
}

cli_join :: proc(parts: []string) -> string {
	return strings.join(parts, " ")
}

read_stdin :: proc() -> (string, os.Error) {
	out: [dynamic]u8
	buf: [64 * 1024]u8
	for {
		n, err := os.read(os.stdin, buf[:])
		append(&out, ..buf[:n])
		if err == .EOF || err == .Broken_Pipe do break
		if err != nil do return "", err
		if n == 0 do break
	}
	return string(out[:]), nil
}

cli_run :: proc(cmd: string, raw: []string) -> string {
	cmd, raw := cmd, raw
	if cmd == "pages" && len(raw) > 0 {
		switch raw[0] {
		case "new", "rename", "move", "delete":
			cmd, raw = strings.concatenate({"pages ", raw[0]}), raw[1:]
		}
	}

	a, err := cli_parse(raw, "all", "force", "dashed", "solid", "ends")
	if err != "" do return err
	if _, ok := a.flags["gap"]; ok do return "spacing is automatic: drop -gap"
	if len(a.pos) > 0 &&
	   slice.contains([]string{"tree", "html", "write", "styles", "text", "rename", "add-state", "screenshot"}, cmd) {
		head, _, state := strings.partition(a.pos[0], "@")
		if state != "" {
			a.pos[0] = head
			a.flags["state"] = state
		}
	}

	switch cmd {
	case "projects",
	     "new-project",
	     "ls",
	     "pages",
	     "pages new",
	     "pages rename",
	     "pages move",
	     "pages delete",
	     "move",
	     "comments",
	     "resolve",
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
	     "add-state",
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
	     "open":
	case:
		return fmt.aprintf("unknown command %q (designobo help design and help present list them)", cmd)
	}

	if err = cli_open(); err != "" do return err
	defer db.close()

	switch cmd {
	case "new-project",
	     "pages new",
	     "pages rename",
	     "pages move",
	     "pages delete",
	     "move",
	     "resolve",
	     "new-frame",
	     "add-image",
	     "write",
	     "styles",
	     "text",
	     "rename",
	     "delete",
	     "add-state",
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
	     "new-findings":
		db.begin()
		err = cli_command(cmd, a)
		if err != "" {
			db.rollback()
			return err
		}
		db.commit()
		notify_post()
		return ""
	}

	return cli_command(cmd, a)
}

cli_command :: proc(cmd: string, a: Cli_Args) -> (err: string) {
	switch cmd {
	case "projects":
		return cli_projects()

	case "new-project":
		if err = cli_need(a, 1, "new-project"); err != "" do return err
		return cli_new_project(cli_join(a.pos[:]))

	case "ls":
		if err = cli_need(a, 1, "ls"); err != "" do return err
		id, ierr := cli_project(a, 0)
		if ierr != "" do return ierr
		return cli_ls(id)

	case "pages":
		if err = cli_need(a, 1, "pages"); err != "" do return err
		id, ierr := cli_project(a, 0)
		if ierr != "" do return ierr
		return cli_pages(id)

	case "pages new":
		return cli_new_page(a)

	case "pages rename":
		if err = cli_need(a, 2, "pages rename"); err != "" do return err
		page, pid, perr := cli_page(a, 0)
		if perr != "" do return perr

		name := strings.trim_space(cli_join(a.pos[1:]))
		if name == "" do return "a page needs a name"
		db.rename_page(page.id, name)
		db.project_touch(pid)
		return ""

	case "pages move":
		return cli_move_page(a)

	case "pages delete":
		return cli_delete_page(a)

	case "move":
		return cli_move(a)

	case "comments":
		if err = cli_need(a, 1, "comments"); err != "" do return err
		id, ierr := cli_project(a, 0)
		if ierr != "" do return ierr
		return cli_comments(id, a.flags["all"] != "")

	case "resolve":
		if err = cli_need(a, 2, "resolve"); err != "" do return err
		id, ierr := cli_id(a, 0)
		if ierr != "" do return ierr

		if !db.resolve_comment(id, cli_join(a.pos[1:])) do return fmt.aprintf("no comment %d", id)
		return ""

	case "new-frame":
		return cli_new_frame(a)

	case "add-image":
		return cli_add_image(a)

	case "add-font":
		if err = cli_need(a, 1, "add-font"); err != "" do return err

		for path in a.pos {
			bytes, rerr := os.read_entire_file(path, context.allocator)
			if rerr != nil do return fmt.aprintf("can't read %s: %v", path, rerr)
			family, ierr := install_font(bytes)
			if ierr != "" do return fmt.aprintf("%s %s", path, ierr)
			fmt.printf("%s: font-family: '%s'\n", path, family)
		}

		notify_post()
		return ""

	case "screenshot":
		return cli_screenshot(a)

	case "note":
		return cli_note(a)
	case "title":
		return cli_title(a)
	case "edit-note":
		return cli_edit_note(a)
	case "caption":
		return cli_caption(a)
	case "new-section":
		return cli_new_section(a)
	case "section":
		return cli_section(a)
	case "arrange":
		return cli_arrange(a)
	case "arrow":
		return cli_arrow(a)
	case "arrows":
		return cli_arrows(a)
	case "edit-arrow":
		return cli_edit_arrow(a)
	case "delete-arrow":
		return cli_delete_arrow(a)
	case "new-view":
		return cli_new_view(a)
	case "new-findings":
		return cli_new_findings(a)
	case "fit":
		return cli_fit(a)
	case "point":
		return cli_point(a)
	case "board":
		return cli_board(a)
	case "open":
		return cli_open_app(a)

	case "delete":
		return cli_delete(a)

	case "tree", "html", "write", "styles", "text", "rename", "add-state":
		if err = cli_need(a, 1, cmd); err != "" do return err
		id, ierr := cli_id(a, 0)
		if ierr != "" do return ierr
		p, f, perr := designs_of_frame(id)
		if perr != "" do return perr
		return cli_frame_cmd(cmd, p, f, a)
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
	if !db.open(busy_ms = 5000) do return "can't open the database"
	load_custom_fonts()
	return ""
}

cli_projects :: proc() -> string {
	for p in db.list_projects() {
		fmt.printf("%d\t%s\t%d frames\tedited %s\n", p.id, p.name, p.frames, cli_ago(p.updated_at))
	}

	return ""
}

cli_new_project :: proc(name: string) -> string {
	project, page := db.create_project(name)
	fmt.printf("project %d, page %d\n", project, page)
	return ""
}

cli_pages :: proc(project: i64) -> string {
	if _, found := db.get_project(project); !found do return fmt.aprintf("no project %d (projects lists them)", project)

	p := load_designs(project)
	for pg in db.list_pages(project) {
		n := 0
		for f in p.frames do if f.page == pg.id do n += 1
		fmt.printf("page %d %q %d frames\n", pg.id, pg.name, n)
	}
	return ""
}

cli_page :: proc(a: Cli_Args, i: int) -> (page: db.Page, project: i64, err: string) {
	id: i64
	if id, err = cli_id(a, i); err != "" do return

	found: bool
	if project, found = db.page_project(id); !found {
		err = fmt.aprintf("no page %d (pages PROJECT lists them)", id)
		return
	}

	for pg in db.list_pages(project) do if pg.id == id do page = pg
	return
}

cli_place :: proc(s: string, what: string) -> (int, string) {
	n, ok := strconv.parse_int(s, 10)
	if !ok || n < 1 do return 0, fmt.aprintf("%s%q is not a place among the pages: 1 is first", what, s)
	return n - 1, ""
}

cli_new_page :: proc(a: Cli_Args) -> string {
	if err := cli_need(a, 2, "pages new"); err != "" do return err

	project, err := cli_project(a, 0)
	if err != "" do return err
	if _, found := db.get_project(project); !found do return fmt.aprintf("no project %d (projects lists them)", project)

	name := strings.trim_space(cli_join(a.pos[1:]))
	if name == "" do return "a page needs a name"

	at := -1
	if s, ok := a.flags["at"]; ok {
		if at, err = cli_place(s, "-at "); err != "" do return err
	}

	page := db.create_page(project, name)
	if at >= 0 do db.move_page(project, page, at)
	db.project_touch(project)

	fmt.printf("page %d %q\n", page, name)
	return ""
}

cli_move_page :: proc(a: Cli_Args) -> string {
	if err := cli_need(a, 2, "pages move"); err != "" do return err

	page, project, err := cli_page(a, 0)
	if err != "" do return err

	to: int
	if to, err = cli_place(a.pos[1], ""); err != "" do return err

	db.move_page(project, page.id, to)
	db.project_touch(project)
	return cli_pages(project)
}

cli_delete_page :: proc(a: Cli_Args) -> string {
	if err := cli_need(a, 1, "pages delete"); err != "" do return err

	page, project, err := cli_page(a, 0)
	if err != "" do return err

	if len(db.list_pages(project)) <= 1 {
		return fmt.aprintf(
			"page %d is the only page of project %d, and a project keeps at least one (pages new PROJECT NAME adds another)",
			page.id,
			project,
		)
	}

	gone := strings.builder_make()
	n := 0
	for f in load_designs(project).frames {
		if f.page != page.id do continue
		fmt.sbprintf(&gone, "%s%d %q", n > 0 ? ", " : "", f.id, f.name)
		n += 1
	}

	if n > 0 && a.flags["force"] == "" {
		return fmt.aprintf(
			"page %d %q has %d frames: %s. pages delete %d -force deletes them with it, and frames on other pages that place them draw without them; move FRAME -page PAGE keeps one",
			page.id,
			page.name,
			n,
			strings.to_string(gone),
			page.id,
		)
	}

	db.delete_page(page.id)
	db.project_touch(project)

	if n == 0 do fmt.printf("deleted page %d %q, which had no frames\n", page.id, page.name)
	else do fmt.printf("deleted page %d %q and its %d frames: %s\n", page.id, page.name, n, strings.to_string(gone))
	return ""
}

cli_ls :: proc(id: i64) -> string {
	project, found := db.get_project(id)
	if !found do return fmt.aprintf("no project %d (projects lists them)", id)
	name := project.name

	p := load_designs(id)

	open := db.open_comment_counts(id)

	fmt.printf("project %d %q\n", id, name)
	for pg in db.list_pages(id) {
		fmt.printf("page %d %q\n", pg.id, pg.name)
		for f in p.frames {
			if f.page != pg.id || !read_design(p, f) do continue

			line := strings.builder_make()
			if !is_design(f) {
				fmt.sbprintf(
					&line,
					"  %s %d %q %s at %s,%s",
					f.kind,
					f.id,
					f.name,
					frame_size_text(f.doc),
					d.css_format_float(f.x),
					d.css_format_float(f.y),
				)
				if g := find_design(p, f.parent); g != nil {
					how := " caption of %d"
					switch {
					case is_section(g):
						how = " in section %d"
					case f.kind == "pointer":
						how = " points into %d"
					case f.kind == "disc":
						how = " finding on %d"
					case f.kind == "marker":
						how = " marks %d"
					}
					fmt.sbprintf(&line, how, g.id)
				}
				fmt.println(strings.to_string(line))
				continue
			}
			fmt.sbprintf(
				&line,
				"  frame %d %q %s at %s,%s <%s/>",
				f.id,
				f.name,
				frame_size_text(f.doc),
				d.css_format_float(f.x),
				d.css_format_float(f.y),
				d.component_tag(f.name),
			)
			if g := find_design(p, f.parent); g != nil do fmt.sbprintf(&line, " in section %d", g.id)

			if is_image_frame(f) do strings.write_string(&line, " image")

			if states := d.state_names(f.doc); len(states) > 0 {
				fmt.sbprintf(&line, " states: %s", strings.join(states, ", "))
			}

			if n := open[f.id]; n > 0 do fmt.sbprintf(&line, " (%d open comments)", n)
			fmt.println(strings.to_string(line))
		}
		for ar in db.list_arrows(pg.id) do fmt.printf("  %s\n", arrow_line(ar))
	}
	return ""
}

frame_size_text :: proc(doc: d.Document) -> string {
	s, err := d.tree_summary(doc, doc.root.id, 0, nil)
	if err != "" do return ""
	w, h := "fit", "fit"
	if v, ok := s.w.?; ok do w = d.css_format_float(v)
	if v, ok := s.h.?; ok do h = d.css_format_float(v)
	if doc.hug_w do w = "fit"
	if doc.hug_h do h = "fit"
	return fmt.aprintf("%sx%s", w, h)
}

cli_new_frame :: proc(a: Cli_Args) -> string {
	if err := cli_need(a, 2, "new-frame"); err != "" do return err

	page, err := cli_id(a, 0)
	if err != "" do return err

	name := strings.trim_space(cli_join(a.pos[1:]))
	x, y: Maybe(f64)
	if x, err = cli_num(a, "x"); err != "" do return err
	if y, err = cli_num(a, "y"); err != "" do return err

	styles := parse_styles(a.flags["styles"])

	for k in ([]string{"w", "h"}) {
		v, ok := a.flags[k]
		if !ok do continue
		if !strings.has_suffix(v, "px") do v = fmt.aprintf("%spx", v)
		styles[k == "w" ? "width" : "height"] = v
	}

	p, f, ferr := cli_new_design(page, name, x, y)
	if ferr != "" do return ferr

	if len(styles) > 0 {
		doc, res, serr := d.update_styles(f.doc, {f.doc.root.id}, styles)
		if serr == "" do serr = d.rejected(res.warnings[:])
		if serr != "" {
			db.delete_frame(f.id)
			return serr
		}
		f.doc = doc
	}

	if err = save_designs(p, {f}); err != "" {
		db.delete_frame(f.id)
		return err
	}
	if err = cli_place_new(page, f, a); err != "" do return err

	fmt.printf(
		"frame %d %q, root %s, at %s,%s\n",
		f.id,
		f.name,
		f.doc.root.id,
		d.css_format_float(f.x),
		d.css_format_float(f.y),
	)
	return ""
}

cli_add_image :: proc(a: Cli_Args) -> string {
	if err := cli_need(a, 2, "add-image"); err != "" do return err

	page, err := cli_id(a, 0)
	if err != "" do return err

	path := cli_join(a.pos[1:])
	bytes, rerr := os.read_entire_file(path, context.allocator)
	if rerr != nil do return fmt.aprintf("can't read %s: %v", path, rerr)

	url, w, h, ok := store_image(bytes)
	if !ok do return fmt.aprintf("%s isn't an image", path)
	url = strings.clone(url)

	x, y, width: Maybe(f64)
	if x, err = cli_num(a, "x"); err != "" do return err
	if y, err = cli_num(a, "y"); err != "" do return err
	if width, err = cli_num(a, "w"); err != "" do return err

	if v, wok := width.?; wok && v > 0 {
		h = max(1, math.round(h * v / w))
		w = v
	}

	name := a.flags["name"]
	if name == "" do name = image_name(path)

	p, f, ferr := cli_new_design(page, name, x, y)
	if ferr != "" do return ferr

	doc, _, serr := d.update_styles(f.doc, {f.doc.root.id}, image_frame_styles(url, w, h))
	if serr != "" {
		db.delete_frame(f.id)
		return serr
	}

	f.doc = doc

	if err = save_designs(p, {f}); err != "" {
		db.delete_frame(f.id)
		return err
	}
	if err = cli_place_new(page, f, a); err != "" do return err

	fmt.printf(
		"frame %d %q %sx%s at %s,%s\n",
		f.id,
		f.name,
		d.css_format_float(w),
		d.css_format_float(h),
		d.css_format_float(f.x),
		d.css_format_float(f.y),
	)
	return ""
}

// parse_styles reads CSS declarations, as a style attribute has them.
parse_styles :: proc(s: string) -> d.Styles {
	styles := make(d.Styles)
	for decl in d.parse_style_attr(s) do styles[decl.prop] = decl.value
	return styles
}

// cli_new_design adds an empty frame to a page, right of what's there.
cli_new_design :: proc(page: i64, name: string, x, y: Maybe(f64)) -> (^Designs, ^Design, string) {
	pid, found := db.page_project(page)
	if !found do return nil, nil, fmt.aprintf("no page %d (pages PROJECT lists them)", page)

	p := load_designs(pid)
	at := page_spot(p, page, 0, x, y)
	f, err := new_design(p, page, name, at.x, at.y)
	return p, f, err
}

page_spot :: proc(p: ^Designs, page, skip: i64, x, y: Maybe(f64)) -> [2]f64 {
	right, top: Maybe(f64)

	for f in p.frames {
		if f.page != page || f.id == skip || f.kind == "title" || !read_design(p, f) do continue
		right = max(right.? or_else f.x, f.x + d.frame_size(f.doc).w + 80)
		top = min(top.? or_else f.y, f.y)
	}

	if v, ok := x.?; ok do right = v
	if v, ok := y.?; ok do top = v
	return {right.? or_else 0, top.? or_else 0}
}

cli_delete :: proc(a: Cli_Args) -> string {
	if err := cli_need(a, 1, "delete"); err != "" do return err
	frames := make([dynamic]i64)
	layers := make(map[i64][dynamic]string)
	order := make([dynamic]i64)
	for part in strings.split(cli_join(a.pos[:]), ",") {
		id := strings.trim_space(part)
		if id == "" do continue
		head, dash, _ := strings.partition(id, "-")
		n, ok := strconv.parse_i64_of_base(head, 10)
		if !ok do return fmt.aprintf("%q is not an id: give a frame, note, view or section (412), or a layer (412-5)", id)
		if dash == "" {
			append(&frames, n)
			continue
		}
		if n not_in layers {
			layers[n] = make([dynamic]string)
			append(&order, n)
		}
		append(&layers[n], id)
	}
	for frame in order {
		if slice.contains(frames[:], frame) do continue
		p, f, err := designs_of_frame(frame)
		if err != "" do return err
		la := a
		la.pos = make([dynamic]string)
		append(&la.pos, fmt.aprintf("%d", frame), strings.join(layers[frame][:], ","))
		if err = cli_frame_cmd("delete", p, f, la); err != "" do return err
	}
	for id in frames do if _, _, found := db.frame_place(id); !found do return fmt.aprintf("no frame %d", id)
	pages := make([dynamic]i64)
	for id in frames {
		_, page, found := db.frame_place(id)
		if !found do continue
		if err := cli_delete_frame(id); err != "" do return err
		if !slice.contains(pages[:], page) do append(&pages, page)
	}
	for page in pages do if err := repin_title(page); err != "" do return err
	return ""
}

cli_delete_frame :: proc(id: i64) -> string {
	pid, _, found := db.frame_place(id)
	if !found do return fmt.aprintf("no frame %d", id)

	p := load_designs(pid)
	gone := make([dynamic]i64)
	changed := make([dynamic]^Design)
	append(&gone, id)
	whole := find_design(p, id)
	for f in p.frames {
		if f.parent != id do continue
		if is_note(f) && !(whole != nil && is_section(whole)) {
			append(&gone, f.id)
		} else {
			f.parent = 0
			append(&changed, f)
		}
	}
	for g in gone do db.delete_frame_arrows(g)
	section: i64
	if f := find_design(p, id); f != nil && f.parent != 0 {
		if s := find_design(p, f.parent); s != nil && is_section(s) do section = s.id
	}
	name := ""
	if f := find_design(p, id); f != nil do name = f.name
	if err := save_designs(p, changed[:], gone[:]); err != "" do return err
	fmt.printf("deleted %s %d %q", whole != nil ? kind_word(whole) : "frame", id, name)
	if len(gone) > 1 do fmt.printf(" and %d notes on it", len(gone) - 1)
	fmt.println()
	if section == 0 do return ""

	_, page, _ := db.frame_place(section)
	b, berr := board_open(page)
	if berr != "" do return berr
	if err := fit_section(&b, find_design(b.p, section)); err != "" do return err
	return board_save(&b)
}

cli_move :: proc(a: Cli_Args) -> string {
	if err := cli_need(a, 1, "move"); err != "" do return err

	id, err := cli_id(a, 0)
	if err != "" do return err

	p, f, ferr := designs_of_frame(id)
	if ferr != "" do return ferr
	if f.kind == "title" do return "the title stays above everything on its page by itself; title PAGE TEXT changes its words"
	if len(a.pos) > 1 do return fmt.aprintf("move %d takes one id; -page PAGE moves it to another page", id)

	page := f.page
	pg: db.Page
	project := p.project
	if v, ok := a.flags["page"]; ok {
		n, okn := strconv.parse_i64_of_base(v, 10)
		if !okn do return fmt.aprintf("-page %q is not a page id", v)
		page = n
	}
	found: bool
	if project, found = db.page_project(page); !found do return fmt.aprintf("no page %d (pages PROJECT lists them)", page)
	for g in db.list_pages(project) do if g.id == page do pg = g

	x, y: Maybe(f64)
	if x, err = cli_num(a, "x"); err != "" do return err
	if y, err = cli_num(a, "y"); err != "" do return err

	if p.project != project {
		return fmt.aprintf(
			"page %d is in project %d and frame %d in project %d: move takes a frame to another page of its project",
			page,
			project,
			id,
			p.project,
		)
	}

	pl, perr := cli_placement(a)
	if perr != "" do return perr
	if f.page == page && (pl.side != "" || pl.section != 0) {
		if err = cli_place_new(page, f, a); err != "" do return err
		if err = repin_title(page); err != "" do return err
		fmt.printf("%s %d %q at %s,%s\n", kind_word(f), f.id, f.name, d.css_format_float(f.x), d.css_format_float(f.y))
		return ""
	}

	_, xok := x.?
	_, yok := y.?
	if f.page == page && !xok && !yok do return fmt.aprintf("move %d where? -right-of, -left-of, -below or -above ID, -in SECTION, -x and -y, or -page PAGE", id)

	if f.page == page {
		x, y = x.? or_else f.x, y.? or_else f.y
	} else {
		f.position = 0
		for g in p.frames do if g.page == page do f.position = max(f.position, g.position + 1)
	}

	at := page_spot(p, page, f.id, x, y)
	dx, dy := at.x - f.x, at.y - f.y
	moved := make([dynamic]^Design)
	append(&moved, f)
	for i := 0; i < len(moved); i += 1 {
		for g in p.frames do if g.parent == moved[i].id && !slice.contains(moved[:], g) do append(&moved, g)
	}
	from := f.page
	for g in moved {
		if g != f {
			g.x, g.y = g.x + dx, g.y + dy
		}
		g.page = page
		if from != page do db.move_frame_arrows(g.id, page)
	}
	if from != page {
		if s := find_design(p, f.parent); s != nil && s.page != page do f.parent = 0
	}
	f.x, f.y = at.x, at.y
	if err = save_designs(p, moved[:]); err != "" do return err
	if from == page && f.parent != 0 {
		b, berr := board_open(page)
		if berr != "" do return berr
		if s := section_of(&b, find_design(b.p, f.id)); s != nil {
			if err = fit_section(&b, s); err != "" do return err
			if err = board_save(&b); err != "" do return err
		}
	}
	if err = repin_title(page); err != "" do return err
	if from != page do if err = repin_title(from); err != "" do return err

	fmt.printf(
		"%s %d %q on page %d %q at %s,%s\n",
		kind_word(f),
		f.id,
		f.name,
		page,
		pg.name,
		d.css_format_float(f.x),
		d.css_format_float(f.y),
	)
	return ""
}

Frame_Edit :: struct {
	cmd:  string,
	a:    Cli_Args,
	p:    ^Designs,
	f:    ^Design,
	src:  string,
	ids:  []string,
	node: string,
	name: string,
}

cli_frame_cmd :: proc(cmd: string, p: ^Designs, f: ^Design, a: Cli_Args) -> string {
	state := a.flags["state"]

	e := Frame_Edit {
		cmd = cmd,
		a   = a,
		p   = p,
		f   = f,
	}

	switch cmd {
	case "tree":
		node := a.flags["node"]
		if node == "" do node = f.doc.root.id
		if state != "" do node = d.state_id(node, state)

		depth := 3
		if s := a.flags["depth"]; s != "" {
			n, ok := strconv.parse_int(s, 10)
			if !ok do return fmt.aprintf("-depth %q is not a number", s)
			depth = n
		}

		s, err := d.tree_summary(f.doc, node, depth, &p.lib)
		if err != "" do return err

		fmt.print(d.summary_string(s))
		return ""

	case "html":
		node := a.flags["node"]
		if node == "" do node = f.doc.root.id
		doc := f.doc
		if state != "" {
			serr: string
			if doc, serr = d.state_document(f.doc, state); serr != "" do return serr
		}

		out, err := d.write_html(doc, node, &p.lib, false)
		if err != "" do return err

		fmt.println(out)
		return ""

	case "write":
		e.src = cli_join(a.pos[1:])

		if e.src == "" || e.src == "-" {
			src, rerr := read_stdin()
			if rerr != nil do return fmt.aprint(rerr)
			e.src = src
		}

		if strings.trim_space(e.src) == "" do return "no HTML to write"
		if err := cli_edit(&e, state); err != "" do return err

		fmt.println("wrote", strings.join(e.ids, " "))
		return ""

	case "styles":
		if err := cli_need(a, 3, "styles"); err != "" do return err
		if len(parse_styles(cli_join(a.pos[2:]))) == 0 do return "styles are CSS declarations, such as 'padding: 24px; background: #fff'"

		e.ids = root_ids(f, strings.split(a.pos[1], ","))
		return cli_edit(&e, state)

	case "text":
		if err := cli_need(a, 3, "text"); err != "" do return err
		return cli_edit(&e, state)

	case "rename":
		if err := cli_need(a, 3, "rename"); err != "" do return err
		e.node, e.name = root_ids(f, a.pos[1:2])[0], cli_join(a.pos[2:])
		if e.node == f.doc.root.id do f.name = strings.trim_space(e.name)
		return cli_edit(&e, state)

	case "delete":
		if err := cli_need(a, 2, "delete"); err != "" do return err
		return cli_edit(&e, state)

	case "add-state":
		if err := cli_need(a, 2, "add-state"); err != "" do return err

		doc, err := d.add_state(f.doc, cli_join(a.pos[1:]), a.flags["from"])
		if err != "" do return err

		f.doc, f.edited = doc, true
		return save_designs(p, {f})
	}

	return ""
}

// cli_edit applies e to the frame's document, or to one of its states, and saves it.
cli_edit :: proc(e: ^Frame_Edit, state: string) -> string {
	doc: d.Document
	err: string

	if state != "" {
		doc, err = d.edit_state(e.f.doc, state, e, apply_edit)
	} else {
		doc, err = apply_edit(e.f.doc, e)
	}

	if err != "" do return err
	e.f.doc, e.f.edited = doc, true
	return save_designs(e.p, {e.f})
}

apply_edit :: proc(doc: d.Document, data: rawptr) -> (d.Document, string) {
	e := (^Frame_Edit)(data)
	a := e.a

	switch e.cmd {
	case "write":
		res: d.Write_Result
		out: d.Document
		err: string

		if id := a.flags["replace"]; id != "" {
			out, res, err = d.replace_html(doc, id, e.src, &e.p.lib)
		} else {
			out, res, err = d.insert_html(doc, write_target(doc, a), e.src, &e.p.lib)
		}

		e.ids = res.ids
		if err == "" do err = d.rejected(res.warnings[:])
		return out, err
	case "styles":
		styles := parse_styles(cli_join(a.pos[2:]))
		out, res, err := d.update_styles(doc, e.ids, styles)
		if err == "" do err = d.rejected(res.warnings[:])
		return out, err
	case "text":
		out, ws, err := d.set_text(doc, a.pos[1], cli_join(a.pos[2:]))
		if err == "" do err = d.rejected(ws[:])
		return out, err
	case "rename":
		return d.rename(doc, e.node, e.name)
	case "delete":
		out, _, err := d.delete_nodes(doc, strings.split(a.pos[1], ","))
		return out, err
	}
	return doc, ""
}

// root_ids lets "frame" stand for the frame's root layer.
root_ids :: proc(f: ^Design, ids: []string) -> []string {
	out := make([]string, len(ids))
	for id, i in ids {
		id := strings.trim_space(id)
		if id == "frame" || id == "root" do id = f.doc.root.id
		out[i] = id
	}
	return out
}

write_target :: proc(doc: d.Document, a: Cli_Args) -> d.Target {
	if id := a.flags["before"]; id != "" do return d.Before_Node{id}
	if id := a.flags["after"]; id != "" do return d.After_Node{id}

	into := d.Into {
		parent_id = doc.root.id,
	}
	if id := a.flags["into"]; id != "" && id != "frame" && id != "root" do into.parent_id = id

	if s := a.flags["index"]; s != "" {
		if n, ok := strconv.parse_int(s, 10); ok do into.index = n
	}

	return into
}

cli_comments :: proc(project: i64, all: bool) -> string {
	comments := db.list_comments(project)
	n := 0

	#reverse for c in comments {
		if !all && c.resolved_at != 0 do continue
		n += 1

		frame_name := c.page != 0 ? c.frame_name : "(deleted frame)"
		at := fmt.aprintf("frame %d %q at %.0f,%.0f", c.frame, frame_name, c.x, c.y)

		if c.node != "" do at = fmt.aprintf("%s on %s", at, c.node)
		body, _ := strings.replace_all(c.body, "\n", "\n  ")
		fmt.printf("comment %d, %s, by %s %s\n  %s\n", c.id, at, c.author, cli_ago(c.created_at), body)

		if c.resolved_at != 0 {
			fmt.printf("  resolved %s: %s\n", cli_ago(c.resolved_at), c.resolution)
		}
	}

	if n == 0 && !all do fmt.println("no open comments")
	return ""
}

cli_ago :: proc(t: i64) -> string {
	secs := db.now_unix() - t
	switch {
	case secs < 60:
		return "just now"
	case secs < 3600:
		return fmt.aprintf("%dm ago", secs / 60)
	case secs < 86400:
		return fmt.aprintf("%dh ago", secs / 3600)
	}
	return fmt.aprintf("%dd ago", secs / 86400)
}

// cli_screenshot runs this binary again as the app, hidden, to draw the frame alone as the
// canvas does.
cli_screenshot :: proc(a: Cli_Args) -> string {
	if err := cli_need(a, 1, "screenshot"); err != "" do return err

	id, err := cli_id(a, 0)
	if err != "" do return err

	_, f, ferr := designs_of_frame(id)
	if ferr != "" do return ferr
	out := a.flags["o"]
	if out == "" {
		tmp, _ := os.temp_directory(context.allocator)
		out = fmt.aprintf("%s/designobo-frame-%d.png", strings.trim_right(tmp, "/"), id)
	}

	if abs, aerr := os.get_absolute_path(out, context.allocator); aerr == nil do out = abs
	self, serr := os.get_executable_path(context.allocator)
	if serr != nil do return fmt.aprint("can't find this binary:", serr)

	w, h := 1440.0, 900.0
	if s, terr := d.tree_summary(f.doc, f.doc.root.id, 0, nil); terr == "" {
		if v, ok := s.w.?; ok do w = v
		if v, ok := s.h.?; ok do h = v
	}

	// The window fits the frame, up to what a screen holds; bigger frames are drawn scaled down.
	scale := min(1, 1600 / w, 1200 / h)
	ref := fmt.aprintf("%d", id)
	if st := a.flags["state"]; st != "" do ref = fmt.aprintf("%s=%s", ref, st)
	_ = os.remove(out)

	env, _ := os.environ(context.allocator)
	env_list := make([dynamic]string)
	for kv in env do if !strings.has_prefix(kv, "DESIGNOBO_DB=") && !strings.has_prefix(kv, "DESIGNOBO_SIZE=") && !strings.has_prefix(kv, "DESIGNOBO_DO=") do append(&env_list, kv)
	append(&env_list, fmt.aprintf("DESIGNOBO_DB=%s", db.path()))
	append(&env_list, fmt.aprintf("DESIGNOBO_SIZE=%dx%d", int(max(w * scale, 1)), int(max(h * scale, 1))))
	append(&env_list, fmt.aprintf("DESIGNOBO_DO=bare:%s;idle;shot:%s;quit", ref, out))

	proc_, perr := os.process_start({command = {self}, env = env_list[:], stdout = os.stderr, stderr = os.stderr})
	if perr != nil do return fmt.aprint("the app failed drawing the frame:", perr)

	state, werr := os.process_wait(proc_)
	if werr != nil || !state.success do return fmt.aprintf("the app failed drawing the frame: exit status %d", state.exit_code)

	if !os.exists(out) do return "the app drew nothing"
	fmt.println(out)
	return ""
}

cli_open_app :: proc(a: Cli_Args) -> string {
	if err := cli_need(a, 1, "open"); err != "" do return err
	project, err := cli_project(a, 0)
	if err != "" do return err
	if _, found := db.get_project(project); !found do return fmt.aprintf("no project %d (projects lists them)", project)

	if len(a.pos) > 1 {
		page, perr := cli_id(a, 1)
		if perr != "" do return perr
		if pid, found := db.page_project(page); !found || pid != project do return fmt.aprintf("no page %d in project %d", page, project)
		db.set_project_page(project, page)
	}
	db.pref_set("project", fmt.aprintf("%d", project))
	if db.pref_get("onboarded") == "" do db.pref_set("onboarded", "1")

	self, serr := os.get_executable_path(context.allocator)
	if serr != nil do return fmt.aprint("can't find this binary:", serr)
	env, _ := os.environ(context.allocator)
	list := make([dynamic]string)
	for kv in env do if !strings.has_prefix(kv, "DESIGNOBO_DB=") && !strings.has_prefix(kv, "DESIGNOBO_DO=") do append(&list, kv)
	append(&list, fmt.aprintf("DESIGNOBO_DB=%s", db.path()))
	if _, perr := os.process_start({command = {self}, env = list[:]}); perr != nil do return fmt.aprint("the app failed to start:", perr)
	fmt.printf("opened project %d in the app on %s\n", project, db.path())
	return ""
}
