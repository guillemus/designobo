package designobo

import "core:fmt"
import "core:math"
import "core:os"
import "core:strconv"
import "core:strings"
import d "design"

// The agent CLI: `designobo ls 3` and friends read and edit the library the open app keeps, and
// exit before any window opens. The app notices the writes and reloads.

CLI_USAGE :: `designobo: design on an infinite canvas; with a command, read and edit the library
(the open app updates live). Without one it opens the app.

Frames are HTML designs with inline CSS (flex layout, px sizes). Each frame is also a component:
other frames place it by name, <TaskRow done="true"/>. Ids come from ls and tree.

  projects                              list projects
  new-project NAME                      create a project with one page
  ls PROJECT                            pages, frames, states and open comments
  tree FRAME [-node ID] [-depth N]      the layer tree with node ids (depth 3 by default)
  html FRAME [-node ID]                 a frame or layer as HTML
  new-frame PAGE NAME [-w W] [-h H] [-x X] [-y Y] [-styles CSS]
                                        add an empty frame (1440x900 by default), prints its id
  write FRAME [-into ID [-index N] | -before ID | -after ID | -replace ID] [-state S] [HTML|-]
                                        add HTML into the frame (its end by default); - or no
                                        HTML reads it from stdin
  styles FRAME ID[,ID...] CSS [-state S]
                                        set styles, e.g. 'padding: 24px; background: #fff';
                                        an empty value ('padding:') removes one
  text FRAME ID TEXT [-state S]         set a text layer's content
  rename FRAME ID NAME                  rename a layer (the root renames the frame)
  delete FRAME ID[,ID...] [-state S]    delete layers
  delete-frame FRAME                    delete a frame
  add-font FILE...                      install font files (TTF, OTF) for every project; prints
                                        each family, then usable in font-family
  add-image PAGE FILE [-x X] [-y Y] [-w W] [-name NAME]
                                        put an image on a page as its own frame (beside the
                                        designs, as a reference), prints its id
  add-state FRAME NAME [-from S]        add a state (loading, hover, variant=danger), copied from S
  comments PROJECT [-all]               comments pinned for you (open ones unless -all)
  resolve COMMENT NOTE                  resolve a comment, saying what you did
  screenshot FRAME [-state S] [-o FILE] render a frame to PNG (prints the path)

The library is $DESIGNOBO_DB, else ~/Library/Application Support/Designobo/library.db.
`

cli_main :: proc() -> int {
	cmd := os.args[1]
	if cmd == "help" || cmd == "-h" || cmd == "--help" {
		fmt.print(CLI_USAGE)
		return 0
	}

	if err := cli_run(cmd, os.args[2:]); err != "" {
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
		if len(s) < 2 || s[0] != '-' || (s[1] >= '0' && s[1] <= '9') {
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

cli_need :: proc(a: Cli_Args, n: int, what: string) -> string {
	if len(a.pos) < n do return fmt.aprintf("usage: %s", what)
	return ""
}

cli_id :: proc(a: Cli_Args, i: int) -> (i64, string) {
	v, ok := strconv.parse_i64_of_base(a.pos[i], 10)
	if !ok do return 0, fmt.aprintf("%s is not an id", d.quote(a.pos[i]))
	return v, ""
}

cli_num :: proc(a: Cli_Args, name: string) -> (Maybe(f64), string) {
	s, ok := a.flags[name]
	if !ok do return nil, ""
	v, vok := strconv.parse_f64(strings.trim_suffix(s, "px"))
	if !vok do return nil, fmt.aprintf("-%s %s is not a number", name, d.quote(s))
	return v, ""
}

cli_join :: proc(parts: []string) -> string {
	return strings.join(parts, " ")
}

cli_run :: proc(cmd: string, raw: []string) -> string {
	a, err := cli_parse(raw, "all")
	if err != "" do return err

	switch cmd {
	case "projects",
	     "new-project",
	     "ls",
	     "comments",
	     "resolve",
	     "new-frame",
	     "delete-frame",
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
	     "add-state":
	case:
		return fmt.aprintf("unknown command %s (designobo help lists them)", d.quote(cmd))
	}

	if err = cli_open(); err != "" do return err
	defer db_close()

	switch cmd {
	case "projects":
		return cli_projects()

	case "new-project":
		if err = cli_need(a, 1, "new-project NAME"); err != "" do return err
		return cli_new_project(cli_join(a.pos[:]))

	case "ls":
		if err = cli_need(a, 1, "ls PROJECT"); err != "" do return err
		id, ierr := cli_id(a, 0)
		if ierr != "" do return ierr
		return cli_ls(id)

	case "comments":
		if err = cli_need(a, 1, "comments PROJECT [-all]"); err != "" do return err
		id, ierr := cli_id(a, 0)
		if ierr != "" do return ierr
		return cli_comments(id, a.flags["all"] != "")

	case "resolve":
		if err = cli_need(a, 2, "resolve COMMENT NOTE"); err != "" do return err
		id, ierr := cli_id(a, 0)
		if ierr != "" do return ierr

		db_exec(
			`UPDATE comments SET resolved_at = ?, resolution = ? WHERE id = ?`,
			now_unix(),
			cli_join(a.pos[1:]),
			id,
		)

		if sqlite3_changes(db) == 0 do return fmt.aprintf("no comment %d", id)
		return ""

	case "new-frame":
		return cli_new_frame(a)

	case "delete-frame":
		if err = cli_need(a, 1, "delete-frame FRAME"); err != "" do return err
		id, ierr := cli_id(a, 0)
		if ierr != "" do return ierr
		return cli_delete_frame(id)

	case "add-image":
		return cli_add_image(a)

	case "add-font":
		if err = cli_need(a, 1, "add-font FILE..."); err != "" do return err

		for path in a.pos {
			bytes, rerr := os.read_entire_file(path, context.allocator)
			if rerr != nil do return fmt.aprintf("can't read %s: %v", path, rerr)
			family, ierr := install_font(bytes)
			if ierr != "" do return fmt.aprintf("%s %s", path, ierr)
			fmt.printf("%s: font-family: '%s'\n", path, family)
		}

		return ""

	case "screenshot":
		return cli_screenshot(a)

	case "tree", "html", "write", "styles", "text", "rename", "delete", "add-state":
		if err = cli_need(a, 1, fmt.aprintf("%s FRAME ...", cmd)); err != "" do return err
		id, ierr := cli_id(a, 0)
		if ierr != "" do return ierr
		p, f, perr := designs_of_frame(id)
		if perr != "" do return perr
		return cli_frame_cmd(cmd, p, f, a)
	}
	return ""
}

cli_open :: proc() -> string {
	path := db_path()
	if path != ":memory:" && !os.exists(path) {
		return fmt.aprintf("no library at %s: open the Designobo app once to create it, or set DESIGNOBO_DB", path)
	}
	if !db_open() do return "can't open the library"
	db_exec(`PRAGMA busy_timeout = 5000`)
	return ""
}

cli_projects :: proc() -> string {
	s := db_prepare(
		`SELECT p.id, p.name, p.updated_at, (SELECT count(*) FROM frames f JOIN pages g ON g.id = f.page WHERE g.project = p.id) FROM projects p ORDER BY p.updated_at DESC`,
	)
	defer sqlite3_finalize(s)

	for sqlite3_step(s) == SQLITE_ROW {
		fmt.printf(
			"%d\t%s\t%d frames\tedited %s\n",
			col_int(s, 0),
			col_text(s, 1),
			col_int(s, 3),
			cli_ago(col_int(s, 2)),
		)
	}

	return ""
}

cli_new_project :: proc(name: string) -> string {
	project, page := create_project(name)
	fmt.printf("project %d, page %d (new-frame %d NAME adds a frame)\n", project, page, page)
	return ""
}

cli_ls :: proc(id: i64) -> string {
	s := db_prepare(`SELECT name FROM projects WHERE id = ?`, id)
	found := sqlite3_step(s) == SQLITE_ROW
	name := found ? col_text(s, 0) : ""
	sqlite3_finalize(s)
	if !found do return fmt.aprintf("no project %d (projects lists them)", id)

	p := load_designs(id)

	open: map[i64]i64
	s = db_prepare(`SELECT frame, count(*) FROM comments WHERE project = ? AND resolved_at IS NULL GROUP BY frame`, id)
	for sqlite3_step(s) == SQLITE_ROW do open[col_int(s, 0)] = col_int(s, 1)
	sqlite3_finalize(s)

	fmt.printf("project %d %s\n", id, d.quote(name))
	for pg in list_pages(id) {
		fmt.printf("page %d %s\n", pg.id, d.quote(pg.name))
		for f in p.frames {
			if f.page != pg.id || !read_design(p, f) do continue

			line := strings.builder_make()
			fmt.sbprintf(
				&line,
				"  frame %d %s %s at %s,%s <%s/>",
				f.id,
				d.quote(f.name),
				frame_size_text(f.doc),
				d.format_float(f.x),
				d.format_float(f.y),
				d.component_tag(f.name),
			)

			if is_image_frame(f) do strings.write_string(&line, " image")

			if states := d.state_names(f.doc); len(states) > 0 {
				fmt.sbprintf(&line, " states: %s", strings.join(states, ", "))
			}

			if n := open[f.id]; n > 0 do fmt.sbprintf(&line, " (%d open comments)", n)
			fmt.println(strings.to_string(line))
		}
	}
	return ""
}

frame_size_text :: proc(doc: d.Document) -> string {
	s, err := d.tree_summary(doc, doc.root.id, 0, nil)
	if err != "" do return ""
	w, h := "fit", "fit"
	if v, ok := s.w.?; ok do w = d.format_float(v)
	if v, ok := s.h.?; ok do h = d.format_float(v)
	return fmt.aprintf("%sx%s", w, h)
}

cli_new_frame :: proc(a: Cli_Args) -> string {
	if err := cli_need(a, 2, "new-frame PAGE NAME [-w W] [-h H] [-x X] [-y Y] [-styles CSS]"); err != "" do return err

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
		doc, res, serr := d.update_styles(f.doc, {f.doc.root.id}, styles, true)
		if serr != "" {
			delete_frame(f.id)
			return serr
		}
		f.doc = doc
		cli_warn(res.warnings[:])
	}

	if err = save_designs(p, {f}); err != "" {
		delete_frame(f.id)
		return err
	}

	fmt.printf("frame %d %s, root %s\n", f.id, d.quote(f.name), f.doc.root.id)
	return ""
}

cli_add_image :: proc(a: Cli_Args) -> string {
	if err := cli_need(a, 2, "add-image PAGE FILE [-x X] [-y Y] [-w W] [-name NAME]"); err != "" do return err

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

	doc, _, serr := d.update_styles(f.doc, {f.doc.root.id}, image_frame_styles(url, w, h), true)
	if serr != "" {
		delete_frame(f.id)
		return serr
	}

	f.doc = doc

	if err = save_designs(p, {f}); err != "" {
		delete_frame(f.id)
		return err
	}

	fmt.printf("frame %d %s %sx%s\n", f.id, d.quote(f.name), d.format_float(w), d.format_float(h))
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
	s := db_prepare(`SELECT project FROM pages WHERE id = ?`, page)
	found := sqlite3_step(s) == SQLITE_ROW
	pid := found ? col_int(s, 0) : 0
	sqlite3_finalize(s)
	if !found do return nil, nil, fmt.aprintf("no page %d (ls PROJECT lists them)", page)

	p := load_designs(pid)

	right, top: Maybe(f64)

	for f in p.frames {
		if f.page != page || !read_design(p, f) do continue
		right = max(right.? or_else f.x, f.x + d.frame_size(f.doc).w + 80)
		top = min(top.? or_else f.y, f.y)
	}

	if v, ok := x.?; ok do right = v
	if v, ok := y.?; ok do top = v

	f, err := new_design(p, page, name, right.? or_else 0, top.? or_else 0)
	return p, f, err
}

cli_delete_frame :: proc(id: i64) -> string {
	s := db_prepare(`SELECT g.project FROM frames f JOIN pages g ON g.id = f.page WHERE f.id = ?`, id)
	found := sqlite3_step(s) == SQLITE_ROW
	pid := found ? col_int(s, 0) : 0
	sqlite3_finalize(s)
	if !found do return fmt.aprintf("no frame %d", id)

	// Frames that placed it draw without it now.
	return save_designs(load_designs(pid), nil, {id})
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
			if !ok do return fmt.aprintf("-depth %s is not a number", d.quote(s))
			depth = n
		}

		s, err := d.tree_summary(f.doc, node, depth, &p.lib)
		if err != "" do return err

		fmt.print(d.summary_string(s))
		return ""

	case "html":
		node := a.flags["node"]
		if node == "" do node = f.doc.root.id

		out, err := d.get_html(f.doc, node, &p.lib)
		if err != "" do return err

		fmt.println(out)
		return ""

	case "write":
		e.src = cli_join(a.pos[1:])

		if e.src == "" || e.src == "-" {
			data, rerr := os.read_entire_file(os.stdin, context.allocator)
			if rerr != nil do return fmt.aprint(rerr)
			e.src = string(data)
		}

		if strings.trim_space(e.src) == "" do return "no HTML to write"
		if err := cli_edit(&e, state); err != "" do return err

		fmt.println("wrote", strings.join(e.ids, " "))
		return ""

	case "styles":
		if err := cli_need(a, 3, "styles FRAME ID[,ID...] CSS"); err != "" do return err
		if len(parse_styles(cli_join(a.pos[2:]))) == 0 do return "styles are CSS declarations, such as 'padding: 24px; background: #fff'"

		e.ids = root_ids(f, strings.split(a.pos[1], ","))
		return cli_edit(&e, state)

	case "text":
		if err := cli_need(a, 3, "text FRAME ID TEXT"); err != "" do return err
		return cli_edit(&e, state)

	case "rename":
		if err := cli_need(a, 3, "rename FRAME ID NAME"); err != "" do return err
		e.node, e.name = root_ids(f, a.pos[1:2])[0], cli_join(a.pos[2:])
		if e.node == f.doc.root.id do f.name = strings.trim_space(e.name)
		return cli_edit(&e, state)

	case "delete":
		if err := cli_need(a, 2, "delete FRAME ID[,ID...]"); err != "" do return err
		return cli_edit(&e, state)

	case "add-state":
		if err := cli_need(a, 2, "add-state FRAME NAME [-from S]"); err != "" do return err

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
		cli_warn(res.warnings[:])
		return out, err
	case "styles":
		styles := parse_styles(cli_join(a.pos[2:]))
		out, res, err := d.update_styles(doc, e.ids, styles, true)
		cli_warn(res.warnings[:])
		return out, err
	case "text":
		out, ws, err := d.set_text(doc, a.pos[1], cli_join(a.pos[2:]), true)
		cli_warn(ws[:])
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

cli_warn :: proc(ws: []d.Warning) {
	for w in ws {
		line := strings.builder_make()
		strings.write_string(&line, w.element)
		if w.property != "" do fmt.sbprintf(&line, " %s", w.property)
		fmt.sbprintf(&line, ": %s", w.problem)
		if w.suggestion != "" do fmt.sbprintf(&line, " (%s)", w.suggestion)
		if w.more > 0 do fmt.sbprintf(&line, ", and %d more", w.more)
		fmt.eprintln("warning:", strings.to_string(line))
	}
}

cli_comments :: proc(project: i64, all: bool) -> string {
	q := `SELECT c.id, c.frame, coalesce(f.name, '(deleted frame)'), c.node, c.x, c.y, c.body, c.author, c.created_at, c.resolved_at, c.resolution
		FROM comments c LEFT JOIN frames f ON f.id = c.frame WHERE c.project = ?`
	if !all do q = fmt.aprintf("%s AND c.resolved_at IS NULL", q)
	s := db_prepare(fmt.aprintf("%s ORDER BY c.created_at", q), project)
	defer sqlite3_finalize(s)

	n := 0

	for sqlite3_step(s) == SQLITE_ROW {
		n += 1

		at := fmt.aprintf(
			"frame %d %s at %.0f,%.0f",
			col_int(s, 1),
			d.quote(col_text(s, 2)),
			col_f64(s, 4),
			col_f64(s, 5),
		)

		if node := col_text(s, 3); node != "" do at = fmt.aprintf("%s on %s", at, node)
		body, _ := strings.replace_all(col_text(s, 6), "\n", "\n  ")
		fmt.printf("comment %d, %s, by %s %s\n  %s\n", col_int(s, 0), at, col_text(s, 7), cli_ago(col_int(s, 8)), body)

		if sqlite3_column_type(s, 9) != SQLITE_NULL {
			fmt.printf("  resolved %s: %s\n", cli_ago(col_int(s, 9)), col_text(s, 10))
		}
	}

	if n == 0 && !all do fmt.println("no open comments")
	return ""
}

cli_ago :: proc(t: i64) -> string {
	secs := now_unix() - t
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
	if err := cli_need(a, 1, "screenshot FRAME [-state S] [-o FILE]"); err != "" do return err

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
	append(&env_list, fmt.aprintf("DESIGNOBO_DB=%s", db_path()))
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
