package designobo

import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"
import "db"
import d "design"

Box :: [4]f64

Board :: struct {
	p:          ^Designs,
	page:       i64,
	size:       map[i64][2]f64,
	nodes:      map[string]Box,
	head:       map[i64]f64,
	changed:    [dynamic]^Design,
	want_nodes: bool,
	want_keys:  [dynamic]string,
}

NOTE_INK :: "#f4f5f7"
NOTE_BODY :: "#c9cdd4"
NOTE_MUTED :: "#8a909b"
NOTE_ACCENT :: "#5aaeff"

TYPE_DISPLAY :: "font: 650 200px/1.04 Inter; letter-spacing: -5px"
TYPE_HEADING :: "font: 650 128px/1.08 Inter; letter-spacing: -3px"
TYPE_SUBHEADING :: "font: 600 72px/1.2 Inter; letter-spacing: -0.5px"
TYPE_BODY :: "font: 400 56px/1.4 Inter"
TYPE_LABEL :: "font: 600 40px/1.3 Inter; letter-spacing: 4px"
TYPE_SMALL :: "font: 400 40px/1.4 Inter"

SECTION_PAD :: 160.0
SECTION_HEAD_GAP :: 240.0
CAPTION_GAP :: 72.0

board_open :: proc(page: i64) -> (b: Board, err: string) {
	pid, found := db.page_project(page)
	if !found do return b, fmt.aprintf("no page %d (pages PROJECT lists them)", page)
	b.p = load_designs(pid)
	b.page = page
	b.changed = make([dynamic]^Design)
	err = board_measure(&b)
	return
}

board_frames :: proc(b: ^Board) -> []^Design {
	out := make([dynamic]^Design)
	for f in b.p.frames do if f.page == b.page do append(&out, f)
	return out[:]
}

board_measure :: proc(b: ^Board) -> string {
	b.size = make(map[i64][2]f64)
	b.head = make(map[i64]f64)
	b.nodes = make(map[string]Box)
	fits := b.want_nodes || len(b.want_keys) > 0
	for f in board_frames(b) {
		if !read_design(b.p, f) do continue
		s, err := d.tree_summary(f.doc, f.doc.root.id, 0, nil)
		w, wok := s.w.?
		h, hok := s.h.?
		if err != "" || !wok || !hok || !is_design(f) || f.doc.hug_w || f.doc.hug_h {
			fits = true
			continue
		}
		b.size[f.id] = {w, h}
	}
	if !fits do return ""

	for f in b.changed do write_design(f, f.edited)
	db.commit()
	defer db.begin()

	tmp, _ := os.temp_directory(context.allocator)
	out := fmt.aprintf("%s/designobo-boxes-%d-%d.txt", strings.trim_right(tmp, "/"), b.page, os.get_pid())
	defer os.remove(out)
	extra := len(b.want_keys) > 0 ? fmt.aprintf("@%s", strings.join(b.want_keys[:], ",")) : ""
	if err := run_app(fmt.aprintf("board:%d;idle;boxes:%s%s;quit", b.page, out, extra), 1600, 1000); err != "" do return err

	data, rerr := os.read_entire_file(out, context.allocator)
	if rerr != nil do return "the app measured nothing"
	for line in strings.split_lines(string(data)) {
		parts := strings.fields(line)
		if len(parts) == 6 && parts[0] == "node" {
			nb: Box
			for i in 0 ..< 4 do nb[i], _ = strconv.parse_f64(parts[2 + i])
			b.nodes[parts[1]] = nb
			continue
		}
		if len(parts) < 7 do continue
		id, _ := strconv.parse_i64(parts[0])
		w, _ := strconv.parse_f64(parts[4])
		h, _ := strconv.parse_f64(parts[5])
		head, _ := strconv.parse_f64(parts[6])
		b.size[id] = {w, h}
		if parts[1] == "section" do b.head[id] = head
	}
	return ""
}

run_app :: proc(steps: string, w, h: int) -> string {
	self, serr := os.get_executable_path(context.allocator)
	if serr != nil do return fmt.aprint("can't find this binary:", serr)

	env, _ := os.environ(context.allocator)
	list := make([dynamic]string)
	for kv in env do if !strings.has_prefix(kv, "DESIGNOBO_DB=") && !strings.has_prefix(kv, "DESIGNOBO_SIZE=") && !strings.has_prefix(kv, "DESIGNOBO_DO=") do append(&list, kv)
	append(&list, fmt.aprintf("DESIGNOBO_DB=%s", db.path()))
	append(&list, fmt.aprintf("DESIGNOBO_SIZE=%dx%d", w, h))
	append(&list, fmt.aprintf("DESIGNOBO_DO=%s", steps))

	p, perr := os.process_start({command = {self}, env = list[:], stdout = os.stderr, stderr = os.stderr})
	if perr != nil do return fmt.aprint("the app failed to start:", perr)
	state, werr := os.process_wait(p)
	if werr != nil || !state.success do return fmt.aprintf("the app failed: exit status %d", state.exit_code)
	return ""
}

box_of :: proc(b: ^Board, f: ^Design) -> Box {
	s := b.size[f.id]
	return {f.x, f.y, s[0], s[1]}
}

box_union :: proc(a, c: Box) -> Box {
	x0, y0 := min(a[0], c[0]), min(a[1], c[1])
	x1, y1 := max(a[0] + a[2], c[0] + c[2]), max(a[1] + a[3], c[1] + c[3])
	return {x0, y0, x1 - x0, y1 - y0}
}

boxes_hit :: proc(a, c: Box, margin: f64 = 0) -> bool {
	return(
		a[0] < c[0] + c[2] + margin &&
		c[0] < a[0] + a[2] + margin &&
		a[1] < c[1] + c[3] + margin &&
		c[1] < a[1] + a[3] + margin \
	)
}

children_of :: proc(b: ^Board, f: ^Design) -> []^Design {
	out := make([dynamic]^Design)
	queue := make([dynamic]i64)
	append(&queue, f.id)
	for i := 0; i < len(queue); i += 1 {
		for g in b.p.frames do if g.parent == queue[i] && g.id != f.id && !slice.contains(queue[:], g.id) {
			append(&queue, g.id)
			append(&out, g)
		}
	}
	return out[:]
}

captions_of :: proc(b: ^Board, f: ^Design) -> []^Design {
	out := make([dynamic]^Design)
	for g in b.p.frames do if g.parent == f.id && g.kind == "note" do append(&out, g)
	return out[:]
}

group_of :: proc(b: ^Board, f: ^Design) -> Box {
	box := box_of(b, f)
	for g in b.p.frames do if g.parent == f.id && is_note(g) do box = box_union(box, box_of(b, g))
	return box
}

section_of :: proc(b: ^Board, f: ^Design) -> ^Design {
	if s := find_design(b.p, f.parent); s != nil && is_section(s) do return s
	return nil
}

touch :: proc(b: ^Board, f: ^Design) {
	if !slice.contains(b.changed[:], f) do append(&b.changed, f)
}

move_to :: proc(b: ^Board, f: ^Design, x, y: f64) {
	dx, dy := math.round(x) - f.x, math.round(y) - f.y
	if dx == 0 && dy == 0 do return
	f.x, f.y = f.x + dx, f.y + dy
	touch(b, f)
	for c in children_of(b, f) {
		c.x, c.y = c.x + dx, c.y + dy
		touch(b, c)
	}
}

board_save :: proc(b: ^Board) -> string {
	if len(b.changed) == 0 do return ""
	pin_title(b)
	err := save_designs(b.p, b.changed[:])
	clear(&b.changed)
	return err
}

Placement :: struct {
	anchor:  i64,
	side:    string,
	align:   string,
	x, y:    Maybe(f64),
	section: i64,
	set:     bool,
}

PLACE_FLAGS := [4]string{"right-of", "left-of", "below", "above"}

cli_placement :: proc(a: Cli_Args) -> (pl: Placement, err: string) {
	for side in PLACE_FLAGS {
		v, ok := a.flags[side]
		if !ok do continue
		if pl.side != "" do return pl, "give one of -right-of, -left-of, -below and -above"
		id, okn := strconv.parse_i64(v)
		if !okn do return pl, fmt.aprintf("-%s %q is not a frame id", side, v)
		pl.anchor, pl.side, pl.set = id, side, true
	}
	if pl.x, err = cli_num(a, "x"); err != "" do return
	if pl.y, err = cli_num(a, "y"); err != "" do return
	pl.align = a.flags["align"]
	switch pl.align {
	case "", "start", "center", "end":
	case:
		return pl, fmt.aprintf("-align %q: start, center or end", pl.align)
	}
	if v, ok := a.flags["in"]; ok {
		id, okn := strconv.parse_i64(v)
		if !okn do return pl, fmt.aprintf("-in %q is not a section id", v)
		pl.section = id
	}
	_, xok := pl.x.?
	_, yok := pl.y.?
	pl.set ||= xok || yok
	return
}

place :: proc(b: ^Board, f: ^Design, pl: Placement) -> string {
	if pl.side == "" {
		x, y := f.x, f.y
		if v, ok := pl.x.?; ok do x = v
		if v, ok := pl.y.?; ok do y = v
		move_to(b, f, x, y)
	} else {
		anchor := find_design(b.p, pl.anchor)
		if pl.anchor == b.page && anchor == nil do return fmt.aprintf("-%s takes a frame, view or note id; %d is the page", pl.side, pl.anchor)
		if anchor == nil || anchor.page != b.page do return fmt.aprintf("no frame %d on page %d", pl.anchor, b.page)
		if anchor.id == f.id do return "a frame can't sit beside itself"

		horizontal := pl.side == "right-of" || pl.side == "left-of"
		ab := box_of(b, anchor)
		ag := horizontal ? ab : group_of(b, anchor)
		own := box_of(b, f)
		fg := group_of(b, f)
		ox0, oy0 := fg[0] - own[0], fg[1] - own[1]
		gw, gh := fg[2], fg[3]

		gap := horizontal ? 240.0 : 360.0

		gx, gy: f64
		switch pl.side {
		case "right-of":
			gx = ag[0] + ag[2] + gap
		case "left-of":
			gx = ag[0] - gap - gw
		case "below":
			gy = ag[1] + ag[3] + gap
		case "above":
			gy = ag[1] - gap - gh
		}
		if horizontal {
			switch pl.align {
			case "center":
				gy = ab[1] + (ab[3] - own[3]) / 2 + oy0
			case "end":
				gy = ab[1] + ab[3] - own[3] + oy0
			case:
				gy = ab[1] + oy0
			}
		} else {
			switch pl.align {
			case "center":
				gx = ab[0] + (ab[2] - own[2]) / 2 + ox0
			case "end":
				gx = ab[0] + ab[2] - own[2] + ox0
			case:
				gx = ab[0] + ox0
			}
		}

		mine := children_of(b, f)
		home := section_of(b, anchor)
		for _ in 0 ..< 500 {
			hit: ^Design
			want := Box{gx, gy, gw, gh}
			for o in board_frames(b) {
				if o.id == f.id || o.kind == "title" || slice.contains(mine, o) do continue
				if is_section(o) && (o == home || o.id == pl.section) do continue
				ob := is_section(o) || (horizontal && o == anchor) ? box_of(b, o) : group_of(b, o)
				if is_note(o) && find_design(b.p, o.parent) != nil && !is_section(find_design(b.p, o.parent)) do continue
				if boxes_hit(want, ob, -1) {
					hit = o
					break
				}
			}
			if hit == nil do break
			hb := is_section(hit) || (horizontal && hit == anchor) ? box_of(b, hit) : group_of(b, hit)
			switch pl.side {
			case "right-of":
				gx = hb[0] + hb[2] + gap
			case "left-of":
				gx = hb[0] - gap - gw
			case "below":
				gy = hb[1] + hb[3] + gap
			case "above":
				gy = hb[1] - gap - gh
			}
		}

		move_to(b, f, gx - ox0, gy - oy0)
		if pl.section == 0 && home != nil && !is_section(f) && f.parent != home.id {
			f.parent = home.id
			touch(b, f)
		}
	}

	if pl.section != 0 {
		s := find_design(b.p, pl.section)
		if s == nil || !is_section(s) || s.page != b.page do return fmt.aprintf("no section %d on page %d", pl.section, b.page)
		f.parent = s.id
		touch(b, f)
	}

	if s := section_of(b, f); s != nil do return fit_section(b, s)
	return ""
}

cli_place_new :: proc(page: i64, f: ^Design, a: Cli_Args) -> string {
	pl, err := cli_placement(a)
	if err != "" do return err
	if pl.side == "" && pl.section == 0 do return ""
	b, berr := board_open(page)
	if berr != "" do return berr
	g := find_design(b.p, f.id)
	if g == nil do return fmt.aprintf("no frame %d", f.id)
	if err = place(&b, g, pl); err != "" do return err
	if err = board_save(&b); err != "" do return err
	f.x, f.y, f.parent = g.x, g.y, g.parent
	return ""
}

TITLE_W :: 3200.0
TITLE_GAP :: 400.0

title_of :: proc(b: ^Board) -> ^Design {
	for f in board_frames(b) do if f.kind == "title" do return f
	return nil
}

pin_title :: proc(b: ^Board) {
	t := title_of(b)
	if t == nil do return
	u: Box
	have := false
	for f in board_frames(b) {
		if f == t || f.parent == t.id do continue
		g := box_of(b, f)
		u = have ? box_union(u, g) : g
		have = true
	}
	if !have do return
	ts := b.size[t.id]
	move_to(b, t, u[0], u[1] - TITLE_GAP - ts[1])
}

cli_title :: proc(a: Cli_Args) -> string {
	if err := cli_need(a, 2, "title"); err != "" do return err
	page, err := cli_id(a, 0)
	if err != "" do return err
	text, terr := cli_text_arg(a, 1)
	if terr != "" do return terr
	text = strings.trim_left(text, " \n")
	if !strings.has_prefix(text, "# ") do text = fmt.aprintf("# %s", text)

	b, berr := board_open(page)
	if berr != "" do return berr
	t := title_of(&b)
	if t == nil {
		if t, err = new_board_frame(&b, "Title", "title"); err != "" do return err
	}
	if err = fill_note(&b, t, text, TITLE_W); err != "" do return err
	if err = board_save(&b); err != "" do return err
	if err = board_measure(&b); err != "" do return err
	pin_title(&b)
	if err = board_save(&b); err != "" do return err
	fmt.printf("title %d %q at %s,%s\n", t.id, t.name, d.css_format_float(t.x), d.css_format_float(t.y))
	return ""
}

repin_title :: proc(page: i64) -> string {
	pid, found := db.page_project(page)
	if !found do return ""
	has := false
	for f in load_designs(pid).frames do if f.page == page && f.kind == "title" do has = true
	if !has do return ""
	b, err := board_open(page)
	if err != "" do return err
	pin_title(&b)
	t := title_of(&b)
	if t != nil do touch(&b, t)
	return board_save(&b)
}

html_escape :: proc(s: string) -> string {
	out, _ := strings.replace_all(s, "&", "&amp;")
	out, _ = strings.replace_all(out, "<", "&lt;")
	out, _ = strings.replace_all(out, ">", "&gt;")
	return out
}

NOTE_RULE :: "rgba(255, 255, 255, 0.14)"

note_numeral :: proc(body: string) -> string {
	i := 0
	for i < len(body) && body[i] >= '0' && body[i] <= '9' do i += 1
	if i > 0 && i < len(body) && body[i] >= 'a' && body[i] <= 'z' do i += 1
	if i == 0 || i >= len(body) || body[i] != ' ' do return html_escape(body)
	rest := strings.trim_left(body[i:], " ·")
	return fmt.aprintf(`<span style="color: %s">%s  </span>%s`, NOTE_MUTED, body[:i], html_escape(rest))
}

table_cells :: proc(line: string) -> []string {
	inner := strings.trim(strings.trim_space(line), "|")
	cells := strings.split(inner, "|")
	for &c in cells do c = strings.trim_space(c)
	return cells
}

note_html :: proc(text: string) -> (html, name: string) {
	b := strings.builder_make()
	text, _ := strings.replace_all(text, "\\n", "\n")
	lines := make([dynamic]string)
	for raw in strings.split_lines(text) do if line := strings.trim_space(raw); line != "" do append(&lines, line)

	for i := 0; i < len(lines); i += 1 {
		line := lines[i]

		if strings.has_prefix(line, "$ ") {
			strings.write_string(
				&b,
				`<div data-name="Stats" style="display: flex; gap: 120px; align-items: flex-start">`,
			)
			for ; i < len(lines) && strings.has_prefix(lines[i], "$ "); i += 1 {
				value, _, yard := strings.partition(lines[i][2:], "|")
				value, yard = strings.trim_space(value), strings.trim_space(yard)
				fmt.sbprintf(&b, `<div data-name="Stat" style="display: flex; flex-direction: column; gap: 12px">`)
				fmt.sbprintf(
					&b,
					`<p data-name="Value" style="margin: 0; %s; color: %s">%s</p>`,
					TYPE_DISPLAY,
					NOTE_INK,
					html_escape(value),
				)
				if yard != "" do fmt.sbprintf(&b, `<p data-name="Yardstick" style="margin: 0; %s; color: %s">%s</p>`, TYPE_SMALL, NOTE_MUTED, html_escape(yard))
				strings.write_string(&b, `</div>`)
				if name == "" do name = value
			}
			i -= 1
			strings.write_string(&b, `</div>`)
			continue
		}

		if strings.has_prefix(line, "|") {
			strings.write_string(&b, `<div data-name="Table" style="display: flex; flex-direction: column">`)
			first := true
			for ; i < len(lines) && strings.has_prefix(lines[i], "|"); i += 1 {
				cells := table_cells(lines[i])
				if len(strings.trim(strings.join(cells, ""), "-: ")) == 0 do continue
				fmt.sbprintf(
					&b,
					`<div data-name="%s" style="display: flex; gap: 48px; padding: 20px 0; border-bottom: 2px solid %s">`,
					first ? "Head" : "Row",
					NOTE_RULE,
				)
				for c in cells {
					font :=
						first ? fmt.aprintf("%s; color: %s", TYPE_LABEL, NOTE_MUTED) : fmt.aprintf("%s; color: %s", TYPE_BODY, NOTE_BODY)
					fmt.sbprintf(
						&b,
						`<p style="margin: 0; flex: 1; %s">%s</p>`,
						font,
						html_escape(first ? strings.to_upper(c) : c),
					)
				}
				strings.write_string(&b, `</div>`)
				first = false
			}
			i -= 1
			strings.write_string(&b, `</div>`)
			continue
		}

		if strings.has_prefix(line, "@ ") {
			fmt.sbprintf(
				&b,
				`<div data-name="Marker" style="display: flex; align-self: flex-start; padding: 20px 44px; border: 4px solid %s; border-radius: 999px"><p style="margin: 0; %s; color: %s">%s</p></div>`,
				NOTE_MUTED,
				TYPE_LABEL,
				NOTE_INK,
				html_escape(strings.to_upper(line[2:])),
			)
			if name == "" do name = strings.to_upper(line[2:])
			continue
		}

		if strings.trim_left(line, "-") == "" && len(line) >= 3 {
			fmt.sbprintf(&b, `<div data-name="Rule" style="height: 3px; background: %s"></div>`, NOTE_RULE)
			continue
		}

		role, style, body := "Text", "", line
		inner := ""
		switch {
		case strings.has_prefix(line, "### "):
			role, body = "Subheading", line[4:]
			style = fmt.aprintf("%s; color: %s", TYPE_SUBHEADING, NOTE_INK)
			inner = note_numeral(body)
		case strings.has_prefix(line, "## "):
			role, body = "Heading", line[3:]
			style = fmt.aprintf("%s; color: %s", TYPE_HEADING, NOTE_INK)
			inner = note_numeral(body)
		case strings.has_prefix(line, "# "):
			role, body = "Title", line[2:]
			style = fmt.aprintf("%s; color: %s", TYPE_DISPLAY, NOTE_INK)
		case strings.has_prefix(line, "! "):
			role, body = "Claim", line[2:]
			style = fmt.aprintf("%s; color: %s", TYPE_HEADING, NOTE_INK)
		case strings.has_prefix(line, "= "):
			role, body = "Answer", line[2:]
			style = fmt.aprintf("%s; font-weight: 500; color: %s", TYPE_BODY, NOTE_INK)
		case strings.has_prefix(line, "+ "):
			role, body = "Lede", line[2:]
			style = fmt.aprintf("%s; color: %s", TYPE_BODY, NOTE_BODY)
		case strings.has_prefix(line, "^ "):
			role, body = "Eyebrow", strings.to_upper(line[2:])
			style = fmt.aprintf("%s; color: %s", TYPE_LABEL, NOTE_ACCENT)
		case strings.has_prefix(line, "- "):
			role, body = "Point", fmt.aprintf("•  %s", line[2:])
			style = fmt.aprintf("%s; color: %s", TYPE_BODY, NOTE_BODY)
		case strings.has_prefix(line, "> "):
			role, body = "Quiet", line[2:]
			style = fmt.aprintf("%s; color: %s", TYPE_SMALL, NOTE_MUTED)
		case:
			style = fmt.aprintf("%s; color: %s", TYPE_BODY, NOTE_BODY)
		}
		if inner == "" do inner = html_escape(body)

		if name == "" && role != "Eyebrow" do name = strings.trim_space(body)
		fmt.sbprintf(&b, `<p data-name="%s" style="margin: 0; %s">%s</p>`, role, style, inner)
	}
	if len(name) > 48 do name = fmt.aprintf("%s…", strings.trim_space(name[:45]))
	return strings.to_string(b), name
}

NOTE_ROOT :: "display: flex; flex-direction: column; gap: 28px; background: transparent; height: fit-content"

fill_note :: proc(b: ^Board, f: ^Design, text: string, w: f64) -> string {
	html, name := note_html(text)
	if html == "" do return "a note needs some text"
	if err := fill_html(b, f, html, w); err != "" do return err
	f.name = name
	return ""
}

fill_html :: proc(b: ^Board, f: ^Design, html: string, w: f64) -> string {
	doc := f.doc
	ids := make([dynamic]string)
	for c in doc.root.children do append(&ids, d.base_of(c).id)
	if len(ids) > 0 {
		out, _, err := d.delete_nodes(doc, ids[:])
		if err != "" do return err
		doc = out
	}

	styles := parse_styles(NOTE_ROOT)
	styles["width"] = fmt.aprintf("%dpx", int(w))
	out, res, err := d.update_styles(doc, {doc.root.id}, styles)
	if err == "" do err = d.rejected(res.warnings[:])
	if err != "" do return err

	written, wres, werr := d.insert_html(out, d.Into{parent_id = out.root.id}, html, &b.p.lib)
	if werr == "" do werr = d.rejected(wres.warnings[:])
	if werr != "" do return werr

	f.doc, f.edited = written, true
	touch(b, f)
	return ""
}

new_board_frame :: proc(b: ^Board, name, kind: string, parent: i64 = 0) -> (^Design, string) {
	x := 0.0
	y := 0.0
	for g in board_frames(b) {
		if g.kind == "title" do continue
		gb := box_of(b, g)
		x = max(x, gb[0] + gb[2] + 400)
		y = min(y, gb[1])
	}
	f, err := new_design(b.p, b.page, name, x, y, kind = kind, parent = parent)
	if err != "" do return nil, err
	touch(b, f)
	return f, ""
}

cli_text_arg :: proc(a: Cli_Args, from: int) -> (string, string) {
	text := cli_join(a.pos[from:])
	if text == "" || text == "-" {
		data, err := os.read_entire_file(os.stdin, context.allocator)
		if err != nil do return "", fmt.aprint(err)
		text = string(data)
	}
	if strings.trim_space(text) == "" do return "", "no text"
	return text, ""
}

cli_note :: proc(a: Cli_Args) -> string {
	if err := cli_need(a, 2, "note"); err != "" do return err
	page, err := cli_id(a, 0)
	if err != "" do return err
	text, terr := cli_text_arg(a, 1)
	if terr != "" do return terr
	pl, perr := cli_placement(a)
	if perr != "" do return perr
	w := 1440.0
	if v, verr := cli_num(a, "w"); verr != "" do return verr
	else if n, ok := v.?; ok do w = n

	b, berr := board_open(page)
	if berr != "" do return berr

	f, ferr := new_board_frame(&b, "Note", "note")
	if ferr != "" do return ferr
	if err = fill_note(&b, f, text, w); err != "" do return err
	if err = board_save(&b); err != "" do return err
	if err = board_measure(&b); err != "" do return err
	if pl.set do if err = place(&b, f, pl); err != "" do return err
	if err = board_save(&b); err != "" do return err

	fmt.printf("note %d %q at %s,%s\n", f.id, f.name, d.css_format_float(f.x), d.css_format_float(f.y))
	return ""
}

cli_edit_note :: proc(a: Cli_Args) -> string {
	if err := cli_need(a, 2, "edit-note"); err != "" do return err
	id, err := cli_id(a, 0)
	if err != "" do return err
	text, terr := cli_text_arg(a, 1)
	if terr != "" do return terr

	_, page, found := db.frame_place(id)
	if !found do return fmt.aprintf("no note %d", id)
	b, berr := board_open(page)
	if berr != "" do return berr
	f := find_design(b.p, id)
	if f == nil || !is_note(f) do return fmt.aprintf("frame %d isn't a note", id)

	w := b.size[f.id][0]
	if v, verr := cli_num(a, "w"); verr != "" do return verr
	else if n, ok := v.?; ok do w = n
	if err = fill_note(&b, f, text, w); err != "" do return err
	if err = board_save(&b); err != "" do return err
	if s := section_of(&b, f); s != nil {
		if err = board_measure(&b); err != "" do return err
		if err = fit_section(&b, s); err != "" do return err
	}
	return board_save(&b)
}

cli_caption :: proc(a: Cli_Args) -> string {
	if err := cli_need(a, 2, "caption"); err != "" do return err
	id, err := cli_id(a, 0)
	if err != "" do return err
	text, terr := cli_text_arg(a, 1)
	if terr != "" do return terr

	_, page, found := db.frame_place(id)
	if !found do return fmt.aprintf("no frame %d", id)
	b, berr := board_open(page)
	if berr != "" do return berr
	f := find_design(b.p, id)
	if f == nil do return fmt.aprintf("no frame %d", id)
	if is_note(f) do return "a note can't have a caption"

	c, cerr := set_caption(&b, f, text)
	if cerr != "" do return cerr
	fmt.printf("caption %d under frame %d %q\n", c.id, f.id, f.name)
	return ""
}

set_caption :: proc(b: ^Board, f: ^Design, text: string, w := 0.0) -> (c: ^Design, err: string) {
	for g in captions_of(b, f) do c = g
	if c == nil {
		if c, err = new_board_frame(b, "Caption", "note", f.id); err != "" do return
	}
	fb := box_of(b, f)
	if err = fill_note(b, c, text, w > 0 ? w : fb[2]); err != "" do return
	c.x, c.y = fb[0], fb[1] + fb[3] + CAPTION_GAP
	if err = board_save(b); err != "" do return
	if s := section_of(b, f); s != nil {
		if err = board_measure(b); err != "" do return
		if err = fit_section(b, s); err != "" do return
		err = board_save(b)
	}
	return
}

SECTION_ROOT :: "display: flex; flex-direction: column; gap: 36px; padding: 120px 160px; background: rgba(255, 255, 255, 0.035); border: 3px solid rgba(255, 255, 255, 0.08); border-radius: 80px"

section_html :: proc(name, text: string) -> string {
	b := strings.builder_make()
	fmt.sbprintf(
		&b,
		`<p data-name="Heading" style="margin: 0; %s; color: %s">%s</p>`,
		TYPE_HEADING,
		NOTE_INK,
		html_escape(name),
	)
	if strings.trim_space(text) != "" {
		fmt.sbprintf(
			&b,
			`<p data-name="Description" style="margin: 0; %s; color: %s; max-width: 3200px">%s</p>`,
			TYPE_BODY,
			NOTE_BODY,
			html_escape(text),
		)
	}
	return strings.to_string(b)
}

fill_section :: proc(b: ^Board, s: ^Design, name, text: string, w, h: f64) -> string {
	doc := s.doc
	ids := make([dynamic]string)
	for c in doc.root.children do append(&ids, d.base_of(c).id)
	if len(ids) > 0 {
		out, _, err := d.delete_nodes(doc, ids[:])
		if err != "" do return err
		doc = out
	}

	styles := parse_styles(SECTION_ROOT)
	styles["width"] = fmt.aprintf("%dpx", int(w))
	styles["height"] = fmt.aprintf("%dpx", int(h))
	out, res, err := d.update_styles(doc, {doc.root.id}, styles)
	if err == "" do err = d.rejected(res.warnings[:])
	if err != "" do return err

	written, wres, werr := d.insert_html(out, d.Into{parent_id = out.root.id}, section_html(name, text), &b.p.lib)
	if werr == "" do werr = d.rejected(wres.warnings[:])
	if werr != "" do return werr

	s.doc, s.edited, s.name = written, true, name
	touch(b, s)
	return ""
}

section_texts :: proc(s: ^Design) -> (name, text: string) {
	name = s.name
	for c in s.doc.root.children {
		t, ok := c.(^d.Text)
		if ok && t.name == "Description" do text = t.text
	}
	return
}

fit_section :: proc(b: ^Board, s: ^Design) -> string {
	u: Box
	have := false
	for f in board_frames(b) {
		if f.parent != s.id do continue
		g := group_of(b, f)
		u = have ? box_union(u, g) : g
		have = true
	}
	if !have do return ""

	w := u[2] + 2 * SECTION_PAD
	x := u[0] - SECTION_PAD
	if abs(b.size[s.id][0] - w) > 0.5 || s.id not_in b.head {
		set_root_size(s, w, max(b.size[s.id][1], 400))
		touch(b, s)
		if err := board_save(b); err != "" do return err
		if err := board_measure(b); err != "" do return err
	}

	old := box_of(b, s)
	head := b.head[s.id]
	y := u[1] - head - SECTION_HEAD_GAP
	h := u[1] + u[3] + SECTION_PAD - y
	set_root_size(s, w, h)
	s.x, s.y = math.round(x), math.round(y)
	b.size[s.id] = {w, h}
	touch(b, s)
	make_room(b, s, old)
	return ""
}

make_room :: proc(b: ^Board, grown: ^Design, old: Box) {
	now := box_of(b, grown)
	down := (now[1] + now[3]) - (old[1] + old[3])
	right := (now[0] + now[2]) - (old[0] + old[2])
	for o in board_frames(b) {
		if o.id == grown.id || find_design(b.p, o.parent) != nil do continue
		ob := group_of(b, o)
		if !boxes_hit(now, ob) || boxes_hit(old, ob) do continue
		before := ob
		switch {
		case down > 0 && ob[1] >= old[1] + old[3] - 1:
			move_to(b, o, o.x, o.y + down)
		case right > 0 && ob[0] >= old[0] + old[2] - 1:
			move_to(b, o, o.x + right, o.y)
		case:
			continue
		}
		make_room(b, o, before)
	}
}

set_root_size :: proc(f: ^Design, w, h: f64) {
	styles := make(d.Styles)
	styles["width"] = fmt.aprintf("%dpx", int(math.round(w)))
	styles["height"] = fmt.aprintf("%dpx", int(math.round(h)))
	out, _, err := d.update_styles(f.doc, {f.doc.root.id}, styles)
	if err == "" do f.doc, f.edited = out, true
}

cli_ids :: proc(s: string) -> ([]i64, string) {
	out := make([dynamic]i64)
	for part in strings.split(s, ",") {
		p := strings.trim_space(part)
		if p == "" do continue
		id, ok := strconv.parse_i64(p)
		if !ok do return nil, fmt.aprintf("%q is not a frame id", p)
		append(&out, id)
	}
	return out[:], ""
}

board_items :: proc(b: ^Board, ids: []i64) -> ([]^Design, string) {
	out := make([dynamic]^Design)
	for id in ids {
		f := find_design(b.p, id)
		if f == nil || f.page != b.page do return nil, fmt.aprintf("no frame %d on page %d", id, b.page)
		append(&out, f)
	}
	return out[:], ""
}

cli_new_section :: proc(a: Cli_Args) -> string {
	if err := cli_need(a, 3, "new-section"); err != "" do return err
	page, err := cli_id(a, 0)
	if err != "" do return err
	name := strings.trim_space(a.pos[1])
	ids, ierr := cli_ids(cli_join(a.pos[2:]))
	if ierr != "" do return ierr
	if len(ids) == 0 do return "a section needs frames: new-section PAGE NAME ID,ID"

	b, berr := board_open(page)
	if berr != "" do return berr
	items, terr := board_items(&b, ids)
	if terr != "" do return terr
	for f in items do if is_section(f) do return fmt.aprintf("frame %d is a section; sections don't nest", f.id)

	as := a.flags["as"]
	if as == "" {
		as = "keep"
		for f, i in items do for g in items[i + 1:] do if boxes_hit(group_of(&b, f), group_of(&b, g)) do as = "row"
	}
	if as != "keep" {
		if err = arrange(&b, items, as, a, items[0].x, items[0].y); err != "" do return err
	}

	s, ferr := new_board_frame(&b, name, "section")
	if ferr != "" do return ferr
	for f in items {
		f.parent = s.id
		touch(&b, f)
	}
	if err = fill_section(&b, s, name, a.flags["text"], 2000, 1000); err != "" do return err
	if err = board_save(&b); err != "" do return err
	if err = board_measure(&b); err != "" do return err
	if err = fit_section(&b, s); err != "" do return err
	if err = board_save(&b); err != "" do return err

	fmt.printf(
		"section %d %q round %d frames, at %s,%s\n",
		s.id,
		name,
		len(items),
		d.css_format_float(s.x),
		d.css_format_float(s.y),
	)
	return ""
}

cli_section :: proc(a: Cli_Args) -> string {
	if err := cli_need(a, 1, "section"); err != "" do return err
	id, err := cli_id(a, 0)
	if err != "" do return err

	_, page, found := db.frame_place(id)
	if !found do return fmt.aprintf("no section %d", id)
	b, berr := board_open(page)
	if berr != "" do return berr
	s := find_design(b.p, id)
	if s == nil || !is_section(s) do return fmt.aprintf("frame %d isn't a section", id)

	name, text := section_texts(s)
	if v, ok := a.flags["name"]; ok do name = v
	if v, ok := a.flags["text"]; ok do text = v

	if v, ok := a.flags["add"]; ok {
		ids, ierr := cli_ids(v)
		if ierr != "" do return ierr
		items, terr := board_items(&b, ids)
		if terr != "" do return terr
		for f in items {
			if is_section(f) do return fmt.aprintf("frame %d is a section; sections don't nest", f.id)
			f.parent = s.id
			touch(&b, f)
		}
	}
	if v, ok := a.flags["remove"]; ok {
		ids, ierr := cli_ids(v)
		if ierr != "" do return ierr
		for rid in ids {
			f := find_design(b.p, rid)
			if f == nil || f.parent != s.id do return fmt.aprintf("frame %d isn't in section %d", rid, s.id)
			f.parent = 0
			touch(&b, f)
		}
	}

	if as := a.flags["as"]; as != "" {
		members := make([dynamic]^Design)
		for f in board_frames(&b) do if f.parent == s.id && !(is_note(f) && false) do append(&members, f)
		slice.sort_by(members[:], proc(x, y: ^Design) -> bool {return x.y < y.y || x.y == y.y && x.x < y.x})
		if len(members) > 0 {
			if err = arrange(&b, members[:], as, a, members[0].x, members[0].y); err != "" do return err
		}
	}

	sb := box_of(&b, s)
	if err = fill_section(&b, s, name, text, sb[2], sb[3]); err != "" do return err
	if err = board_save(&b); err != "" do return err
	if err = board_measure(&b); err != "" do return err
	if err = fit_section(&b, s); err != "" do return err
	return board_save(&b)
}

cli_arrange :: proc(a: Cli_Args) -> string {
	if err := cli_need(a, 2, "arrange"); err != "" do return err
	page, err := cli_id(a, 0)
	if err != "" do return err
	as := a.pos[1]

	b, berr := board_open(page)
	if berr != "" do return berr

	items: []^Design
	if len(a.pos) > 2 {
		ids, ierr := cli_ids(cli_join(a.pos[2:]))
		if ierr != "" do return ierr
		terr: string
		if items, terr = board_items(&b, ids); terr != "" do return terr
	} else if as == "flow" {
		root := a.flags["root"]
		if root == "" do return "arrange PAGE flow needs -root FRAME, or the frames"
	} else {
		return fmt.aprintf("arrange %d %s needs the frames to lay out: arrange PAGE %s ID,ID", page, as, as)
	}

	if as == "flow" && len(items) == 0 {
		rid, ok := strconv.parse_i64(a.flags["root"])
		if !ok do return fmt.aprintf("-root %q is not a frame id", a.flags["root"])
		reach := flow_reach(&b, rid)
		terr: string
		if items, terr = board_items(&b, reach); terr != "" do return terr
	}
	if len(items) == 0 do return "nothing to arrange"

	start := box_of(&b, items[0])
	for c in b.p.frames do if c.parent == items[0].id && is_note(c) && c.kind != "marker" do start = box_union(start, box_of(&b, c))
	x, y := start[0], start[1]
	if v, xerr := cli_num(a, "x"); xerr != "" do return xerr
	else if n, ok := v.?; ok do x = n
	if v, yerr := cli_num(a, "y"); yerr != "" do return yerr
	else if n, ok := v.?; ok do y = n

	if err = arrange(&b, items, as, a, x, y); err != "" do return err

	sections := make([dynamic]^Design)
	for f in items do if s := section_of(&b, f); s != nil && !slice.contains(sections[:], s) do append(&sections, s)
	for s in sections do if err = fit_section(&b, s); err != "" do return err
	if err = board_save(&b); err != "" do return err

	for f in items do fmt.printf("%s %d %q at %s,%s\n", kind_word(f), f.id, f.name, d.css_format_float(f.x), d.css_format_float(f.y))
	return ""
}

kind_word :: proc(f: ^Design) -> string {
	if is_note(f) do return "note"
	if is_section(f) do return "section"
	return "frame"
}

flow_reach :: proc(b: ^Board, root: i64) -> []i64 {
	out := make([dynamic]i64)
	append(&out, root)
	arrows := db.list_arrows(b.page)
	for i := 0; i < len(out); i += 1 {
		for ar in arrows do if ar.from_frame == out[i] && !slice.contains(out[:], ar.to_frame) do append(&out, ar.to_frame)
	}
	return out[:]
}

arrange :: proc(b: ^Board, items: []^Design, as: string, a: Cli_Args, x, y: f64) -> string {
	gap := 240.0

	put :: proc(b: ^Board, f: ^Design, gx, gy: f64) {
		g := group_of(b, f)
		move_to(b, f, gx + (f.x - g[0]), gy + (f.y - g[1]))
	}

	switch as {
	case "row":
		cx := x
		for f in items {
			put(b, f, cx, y)
			cx += group_of(b, f)[2] + gap
		}
	case "column":
		cy := y
		for f in items {
			put(b, f, x, cy)
			cy += group_of(b, f)[3] + gap
		}
	case "grid":
		per := int(math.ceil(math.sqrt(f64(len(items)))))
		if s := a.flags["per-row"]; s != "" {
			n, ok := strconv.parse_int(s)
			if !ok || n < 1 do return fmt.aprintf("-per-row %q is not a count", s)
			per = n
		}
		widths := make([]f64, per)
		rows := (len(items) + per - 1) / per
		heights := make([]f64, rows)
		for f, i in items {
			g := group_of(b, f)
			widths[i % per] = max(widths[i % per], g[2])
			heights[i / per] = max(heights[i / per], g[3])
		}
		for f, i in items {
			cx, cy := x, y
			for k in 0 ..< i % per do cx += widths[k] + gap
			for k in 0 ..< i / per do cy += heights[k] + gap * 1.5
			put(b, f, cx, cy)
		}
	case "flow":
		return arrange_flow(b, items, x, y, a)
	case:
		return fmt.aprintf("can't arrange as %q: row, column, grid or flow", as)
	}
	return ""
}

LANE_W :: 900.0
MARKER_W :: 560.0
MARKER_GAP :: 120.0

drop_frame :: proc(b: ^Board, f: ^Design) {
	db.delete_frame_arrows(f.id)
	db.delete_frame(f.id)
	for g, i in b.p.frames do if g == f {
		ordered_remove(&b.p.frames, i)
		break
	}
	for g, i in b.changed do if g == f {
		ordered_remove(&b.changed, i)
		break
	}
}

flow_note :: proc(b: ^Board, name, text: string, w: f64, owner: i64) -> (^Design, string) {
	f, err := new_board_frame(b, name, "marker", owner)
	if err != "" do return nil, err
	if err = fill_note(b, f, text, w); err != "" do return nil, err
	f.name = name
	return f, ""
}

markers_of :: proc(b: ^Board, items: []^Design) -> []^Design {
	out := make([dynamic]^Design)
	for f in b.p.frames do if f.kind == "marker" do for it in items do if f.parent == it.id do append(&out, f)
	return out[:]
}

arrange_flow :: proc(b: ^Board, items: []^Design, x, y: f64, a: Cli_Args) -> string {
	gap := 400.0
	for m in markers_of(b, items) do drop_frame(b, m)
	arrows := db.list_arrows(b.page)
	col := make(map[i64]int)
	row := make(map[i64]int)
	order := make([dynamic]i64)

	in_items :: proc(items: []^Design, id: i64) -> bool {
		for f in items do if f.id == id do return true
		return false
	}

	root := items[0].id
	col[root], row[root] = 0, 0
	append(&order, root)
	for i := 0; i < len(order); i += 1 {
		from := order[i]
		for ar in arrows {
			if ar.from_frame != from || !in_items(items, ar.to_frame) do continue
			if _, seen := col[ar.to_frame]; seen do continue
			aside := ar.dashed && (ar.color == "red" || ar.color == "gray")
			if aside {
				r := row[from] + 1
				c := col[from]
				for {
					taken := false
					for id, cc in col do if cc == c && row[id] == r do taken = true
					if !taken do break
					c += 1
				}
				col[ar.to_frame], row[ar.to_frame] = c, r
			} else {
				c := col[from] + 1
				r := row[from]
				for {
					taken := false
					for id, cc in col do if cc == c && row[id] == r do taken = true
					if !taken do break
					r += 1
				}
				col[ar.to_frame], row[ar.to_frame] = c, r
			}
			append(&order, ar.to_frame)
		}
	}

	last := 0
	for _, c in col do last = max(last, c)
	for f in items do if f.id not_in col {
		last += 1
		col[f.id], row[f.id] = last, 0
	}

	cols, rows := 0, 0
	for id, c in col {
		cols = max(cols, c + 1)
		rows = max(rows, row[id] + 1)
	}
	widths := make([]f64, cols)
	heights := make([]f64, rows)
	gaps := make([]f64, cols)
	row_gaps := make([]f64, rows)
	crossing := make([]int, rows)
	for &g in gaps do g = gap
	for &g in row_gaps do g = gap
	for f in items {
		g := group_of(b, f)
		widths[col[f.id]] = max(widths[col[f.id]], g[2])
		heights[row[f.id]] = max(heights[row[f.id]], g[3])
	}
	for ar in arrows {
		if ar.label == "" || !in_items(items, ar.from_frame) || !in_items(items, ar.to_frame) do continue
		c0, c1 := col[ar.from_frame], col[ar.to_frame]
		if c0 != c1 {
			need := 320 + 48 * f64(min(len(ar.label), 20))
			gaps[min(c0, c1)] = max(gaps[min(c0, c1)], need)
		}
		r0, r1 := row[ar.from_frame], row[ar.to_frame]
		for k in min(r0, r1) ..< max(r0, r1) do crossing[k] += 1
	}
	for n, k in crossing do row_gaps[k] = max(row_gaps[k], 240 + 260 * f64(n))

	lanes := make([dynamic]string)
	if v := a.flags["lanes"]; v != "" do for l in strings.split(v, "|") do append(&lanes, strings.trim_space(l))
	ends := a.flags["ends"] != ""
	lead := 0.0
	if len(lanes) > 0 do lead += LANE_W + gap
	if ends do lead += MARKER_W + MARKER_GAP
	x := x
	if _, set := a.flags["x"]; !set do x -= lead

	tops := make([]f64, rows)
	for r in 0 ..< rows {
		tops[r] = y
		for k in 0 ..< r do tops[r] += heights[k] + row_gaps[k]
	}
	for f in items {
		cx := x + lead
		for k in 0 ..< col[f.id] do cx += widths[k] + gaps[k]
		g := group_of(b, f)
		move_to(b, f, cx + (f.x - g[0]), math.round(tops[row[f.id]] + (f.y - g[1])))
	}
	for &ar in arrows {
		if ar.from_side != "" || ar.to_side != "" || !in_items(items, ar.from_frame) || !in_items(items, ar.to_frame) do continue
		if col[ar.from_frame] != col[ar.to_frame] || row[ar.from_frame] <= row[ar.to_frame] do continue
		ar.from_side, ar.to_side = "left", "left"
		db.update_arrow(ar)
	}
	if len(lanes) == 0 && !ends do return ""

	made := make([dynamic]^Design)
	for l, r in lanes {
		if r >= rows || l == "" do continue
		n, err := flow_note(b, fmt.aprintf("Lane · %s", l), fmt.aprintf("### %s", l), LANE_W, items[0].id)
		if err != "" do return err
		n.x, n.y = x, tops[r]
		append(&made, n)
	}
	starts := make([dynamic]^Design)
	finals := make([dynamic]^Design)
	if ends {
		for f in items {
			out := false
			for ar in arrows do if ar.from_frame == f.id && in_items(items, ar.to_frame) do out = true
			if f.id == items[0].id {
				n, err := flow_note(b, "Flow start", "@ Start", MARKER_W, f.id)
				if err != "" do return err
				append(&starts, n)
				append(&made, n)
			} else if !out && row[f.id] == 0 {
				n, err := flow_note(b, "Flow end", "@ End", MARKER_W, f.id)
				if err != "" do return err
				append(&finals, n)
				append(&made, n)
			}
		}
	}
	if err := board_save(b); err != "" do return err
	if err := board_measure(b); err != "" do return err

	place_marker :: proc(b: ^Board, n, f: ^Design, x: f64) {
		fb := box_of(b, f)
		nh := b.size[n.id][1]
		move_to(b, n, x, fb[1] + (fb[3] - nh) / 2)
	}
	for n in starts do place_marker(b, n, items[0], x + lead - MARKER_GAP - MARKER_W)
	for n in finals {
		f := find_design(b.p, n.parent)
		fb := box_of(b, f)
		place_marker(b, n, f, fb[0] + fb[2] + MARKER_GAP)
	}
	for n in made do touch(b, n)
	return ""
}

view_layer :: proc(f: ^Design, node: string) -> string {
	if node == "" || strings.contains(node, "/") || d.find_node(f.doc.root, node) != nil do return node
	_, _, n := strings.partition(node, "-")
	for c in f.doc.root.children {
		inst, ok := c.(^d.Instance)
		if ok do return fmt.aprintf("%s/%d-%s", inst.id, inst.component, n)
	}
	return node
}

cli_end :: proc(s: string) -> (frame: i64, node: string, err: string) {
	head := s
	if k := strings.index_byte(s, '-'); k > 0 {
		head = s[:k]
		node = s
	}
	id, ok := strconv.parse_i64(head)
	if !ok do return 0, "", fmt.aprintf("%q is not a frame or layer id", s)
	if node == fmt.tprintf("%d-0", id) do node = ""
	return id, node, ""
}

ARROW_COLORS := [6]string{"ink", "blue", "gray", "red", "green", "amber"}
ARROW_HEADS := [5]string{"end", "start", "both", "none", "dot"}
ARROW_SIDES := [5]string{"", "left", "right", "top", "bottom"}

arrow_flags :: proc(a: Cli_Args, ar: ^db.Arrow) -> string {
	if v, ok := a.flags["label"]; ok do ar.label = v
	if v, ok := a.flags["color"]; ok {
		if !slice.contains(ARROW_COLORS[:], v) do return fmt.aprintf("-color %q: ink, blue, gray, red, green or amber", v)
		ar.color = v
	}
	if v, ok := a.flags["heads"]; ok {
		if !slice.contains(ARROW_HEADS[:], v) do return fmt.aprintf("-heads %q: end, start, both, none or dot", v)
		ar.heads = v
	}
	if v, ok := a.flags["dashed"]; ok do ar.dashed = v != "false" && v != "0" && v != "no"
	if v, ok := a.flags["solid"]; ok && v != "" do ar.dashed = false
	for k in ([]string{"from-side", "to-side"}) {
		v, ok := a.flags[k]
		if !ok do continue
		if v == "auto" do v = ""
		if !slice.contains(ARROW_SIDES[:], v) do return fmt.aprintf("-%s %q: left, right, top, bottom or auto", k, v)
		if k == "from-side" do ar.from_side = v
		else do ar.to_side = v
	}
	return ""
}

cli_arrow :: proc(a: Cli_Args) -> string {
	if err := cli_need(a, 2, "arrow"); err != "" do return err
	ar := db.Arrow {
		color = "ink",
		heads = "end",
	}
	err: string
	if ar.from_frame, ar.from_node, err = cli_end(a.pos[0]); err != "" do return err
	if ar.to_frame, ar.to_node, err = cli_end(a.pos[1]); err != "" do return err

	_, from_page, fok := db.frame_place(ar.from_frame)
	_, to_page, tok := db.frame_place(ar.to_frame)
	if !fok do return fmt.aprintf("no frame %d", ar.from_frame)
	if !tok do return fmt.aprintf("no frame %d", ar.to_frame)
	if from_page != to_page do return fmt.aprintf("frames %d and %d are on different pages", ar.from_frame, ar.to_frame)
	if ar.from_frame == ar.to_frame && ar.from_node == ar.to_node do return "an arrow needs two different ends"
	ar.page = from_page

	if err = arrow_flags(a, &ar); err != "" do return err
	id := db.insert_arrow(ar)
	db.project_touch(project_of_page(ar.page))
	fmt.printf("arrow %d from %s to %s\n", id, a.pos[0], a.pos[1])
	return ""
}

project_of_page :: proc(page: i64) -> i64 {
	p, _ := db.page_project(page)
	return p
}

cli_edit_arrow :: proc(a: Cli_Args) -> string {
	if err := cli_need(a, 1, "edit-arrow"); err != "" do return err
	id, err := cli_id(a, 0)
	if err != "" do return err
	ar, found := db.get_arrow(id)
	if !found do return fmt.aprintf("no arrow %d (arrows PAGE lists them)", id)
	if v, ok := a.flags["from"]; ok do if ar.from_frame, ar.from_node, err = cli_end(v); err != "" do return err
	if v, ok := a.flags["to"]; ok do if ar.to_frame, ar.to_node, err = cli_end(v); err != "" do return err
	if err = arrow_flags(a, &ar); err != "" do return err
	db.update_arrow(ar)
	db.project_touch(project_of_page(ar.page))
	fmt.println(arrow_line(ar))
	return ""
}

cli_delete_arrow :: proc(a: Cli_Args) -> string {
	if err := cli_need(a, 1, "delete-arrow"); err != "" do return err
	ids, err := cli_ids(a.pos[0])
	if err != "" do return err
	for id in ids {
		ar, found := db.get_arrow(id)
		if !found do return fmt.aprintf("no arrow %d (arrows PAGE lists them)", id)
		db.delete_arrow(id)
		db.project_touch(project_of_page(ar.page))
		p := load_designs(project_of_page(ar.page))
		if n := find_design(p, ar.from_frame); n != nil && n.kind == "pointer" {
			if err = cli_delete_frame(n.id); err != "" do return err
		}
	}
	return ""
}

arrow_line :: proc(ar: db.Arrow) -> string {
	b := strings.builder_make()
	from := ar.from_node != "" ? ar.from_node : fmt.tprintf("%d", ar.from_frame)
	to := ar.to_node != "" ? ar.to_node : fmt.tprintf("%d", ar.to_frame)
	fmt.sbprintf(&b, "arrow %d %s -> %s", ar.id, from, to)
	if ar.label != "" do fmt.sbprintf(&b, " %q", ar.label)
	fmt.sbprintf(&b, " %s", ar.color)
	if ar.dashed do strings.write_string(&b, " dashed")
	if ar.heads != "end" do fmt.sbprintf(&b, " heads:%s", ar.heads)
	if ar.from_side != "" || ar.to_side != "" do fmt.sbprintf(&b, " sides:%s/%s", ar.from_side == "" ? "auto" : ar.from_side, ar.to_side == "" ? "auto" : ar.to_side)
	return strings.to_string(b)
}

cli_arrows :: proc(a: Cli_Args) -> string {
	if err := cli_need(a, 1, "arrows"); err != "" do return err
	page, err := cli_id(a, 0)
	if err != "" do return err
	if _, found := db.page_project(page); !found do return fmt.aprintf("no page %d", page)
	list := db.list_arrows(page)
	if len(list) == 0 do fmt.println("no arrows")
	for ar in list do fmt.println(arrow_line(ar))
	return ""
}

View :: struct {
	src:   ^Design,
	state: string,
	crop:  Maybe(Box),
	scale: f64,
	name:  string,
}

make_view :: proc(b: ^Board, v: View) -> (^Design, string) {
	full, measured := b.size[v.src.id]
	if !measured {
		fs := d.frame_size(v.src.doc)
		full = {fs.w, fs.h}
	}
	if full[0] <= 0 || full[1] <= 0 do return nil, fmt.aprintf("frame %d has no fixed size to show; give it a width and height", v.src.id)
	crop := v.crop.? or_else Box{0, 0, full[0], full[1]}
	scale := v.scale > 0 ? v.scale : 1
	w, h := math.round(crop[2] * scale), math.round(crop[3] * scale)

	f, err := new_board_frame(b, unique_name(b, v.name), "design")
	if err != "" do return nil, err

	styles := parse_styles("overflow: hidden; position: relative")
	styles["width"] = fmt.aprintf("%dpx", int(w))
	styles["height"] = fmt.aprintf("%dpx", int(h))
	out, res, serr := d.update_styles(f.doc, {f.doc.root.id}, styles)
	if serr == "" do serr = d.rejected(res.warnings[:])
	if serr != "" do return nil, serr

	inner := fmt.aprintf(
		`<%s of="%d-0"%s style="position: absolute; left: %spx; top: %spx%s"/>`,
		d.component_tag(v.src.name),
		v.src.id,
		v.state != "" ? fmt.aprintf(` state="%s"`, v.state) : "",
		d.css_format_float(-crop[0] * scale),
		d.css_format_float(-crop[1] * scale),
		scale != 1 ? fmt.aprintf("; transform: scale(%s); transform-origin: 0 0", d.css_format_float(scale)) : "",
	)
	written, wres, werr := d.insert_html(out, d.Into{parent_id = out.root.id}, inner, &b.p.lib)
	if werr == "" do werr = d.rejected(wres.warnings[:])
	if werr != "" do return nil, werr
	f.doc, f.edited = written, true
	b.size[f.id] = {w, h}
	return f, ""
}

unique_name :: proc(b: ^Board, name: string) -> string {
	taken :: proc(b: ^Board, name: string) -> bool {
		key := d.component_key(name, context.temp_allocator)
		for f in b.p.frames do if is_design(f) && d.component_key(f.name, context.temp_allocator) == key do return true
		return false
	}
	if !taken(b, name) do return name
	out := fmt.aprintf("%s · view", name)
	for i := 2; taken(b, out); i += 1 do out = fmt.aprintf("%s · view %d", name, i)
	return out
}

view_source :: proc(b: ^Board, s: string) -> (src: ^Design, state: string, err: string) {
	head, _, tail := strings.partition(s, "@")
	id, ok := strconv.parse_i64(head)
	if !ok do return nil, "", fmt.aprintf("%q is not a frame id (FRAME or FRAME@STATE)", s)
	src = find_design(b.p, id)
	if src == nil || !is_design(src) || !read_design(b.p, src) do return nil, "", fmt.aprintf("frame %d isn't a design in this project", id)
	state = tail
	if state == "default" do state = ""
	if state != "" && !slice.contains(d.state_names(src.doc), state) {
		names := d.state_names(src.doc)
		if len(names) == 0 do return nil, "", fmt.aprintf("frame %d has no states (add-state adds one)", id)
		return nil, "", fmt.aprintf("frame %d has no state %q; it has %s", id, state, strings.join(names, ", "))
	}
	return
}

cli_crop :: proc(a: Cli_Args) -> (crop: Maybe(Box), scale: f64, err: string) {
	scale = 1
	if v, serr := cli_num(a, "scale"); serr != "" do return nil, 0, serr
	else if n, ok := v.?; ok && n > 0 do scale = n
	v, given := a.flags["crop"]
	if !given do return nil, scale, ""
	parts := strings.split(v, ",")
	box: Box
	if len(parts) != 4 do return nil, 0, "-crop takes X,Y,W,H in the frame's px"
	for p, i in parts {
		n, ok := strconv.parse_f64(strings.trim_space(p))
		if !ok do return nil, 0, fmt.aprintf("-crop %q: X,Y,W,H in the frame's px", v)
		box[i] = n
	}
	if box[2] <= 0 || box[3] <= 0 do return nil, 0, "-crop's width and height must be more than 0"
	return box, scale, ""
}

view_line :: proc(f: ^Design, b: ^Board) {
	s := b.size[f.id]
	fmt.printf(
		"frame %d %q, %dx%d at %s,%s\n",
		f.id,
		f.name,
		int(s[0]),
		int(s[1]),
		d.css_format_float(f.x),
		d.css_format_float(f.y),
	)
}

cli_new_view :: proc(a: Cli_Args) -> string {
	if err := cli_need(a, 2, "new-view"); err != "" do return err
	page, err := cli_id(a, 0)
	if err != "" do return err
	b, berr := board_open(page)
	if berr != "" do return berr

	views := make([dynamic]View)
	for s in strings.split(a.pos[1], ",") {
		if s == "" do continue
		src, state, verr := view_source(&b, s)
		if verr != "" do return verr
		append(&views, View{src = src, state = state})
	}
	if len(views) == 0 do return "name what to show: FRAME or FRAME@STATE, several split by commas"

	names: []string
	if v := a.flags["name"]; v != "" {
		names = strings.split(v, "|")
		if len(names) != len(views) do return fmt.aprintf("-name has %d names for %d views: one each, split by |", len(names), len(views))
	}
	crop, scale, cerr := cli_crop(a)
	if cerr != "" do return cerr
	pl, perr := cli_placement(a)
	if perr != "" do return perr

	made := make([dynamic]^Design)
	for &v, i in views {
		v.crop, v.scale = crop, scale
		if names != nil {
			v.name = strings.trim_space(names[i])
		} else {
			v.name = v.state == "" ? v.src.name : fmt.aprintf("%s · %s", v.src.name, v.state)
		}
		f, ferr := make_view(&b, v)
		if ferr != "" do return ferr
		if i == 0 {
			if pl.set do if err = place(&b, f, pl); err != "" do return err
		} else {
			next := Placement {
				anchor = made[i - 1].id,
				side   = "right-of",
				set    = true,
			}
			if err = place(&b, f, next); err != "" do return err
		}
		append(&made, f)
	}
	if err = board_save(&b); err != "" do return err

	if text := a.flags["caption"]; text != "" {
		first, last := box_of(&b, made[0]), box_of(&b, made[len(made) - 1])
		if _, err = set_caption(&b, made[0], text, last[0] + last[2] - first[0]); err != "" do return err
	}
	for f in made do view_line(f, &b)
	return ""
}

cli_board :: proc(a: Cli_Args) -> string {
	if err := cli_need(a, 1, "board"); err != "" do return err
	page, err := cli_id(a, 0)
	if err != "" do return err
	if _, found := db.page_project(page); !found do return fmt.aprintf("no page %d (pages PROJECT lists them)", page)

	out := a.flags["o"]
	if out == "" {
		tmp, _ := os.temp_directory(context.allocator)
		out = fmt.aprintf("%s/designobo-board-%d.png", strings.trim_right(tmp, "/"), page)
	}
	if abs, aerr := os.get_absolute_path(out, context.allocator); aerr == nil do out = abs
	issues := fmt.aprintf("%s.issues.txt", out)
	_ = os.remove(out)
	defer os.remove(issues)

	w, h := 1600, 1000
	if v, ok := a.flags["size"]; ok {
		parts := strings.split(v, "x")
		if len(parts) == 2 {
			w, _ = strconv.parse_int(parts[0])
			h, _ = strconv.parse_int(parts[1])
		}
	}

	fit := ""
	if v := a.flags["only"]; v != "" {
		if _, ierr := cli_ids(v); ierr != "" do return ierr
		fit = fmt.aprintf("boardfit:%s;idle;", v)
	}
	steps := fmt.aprintf("board:%d;idle;boardfit;idle;issues:%s;%sshot:%s;quit", page, issues, fit, out)
	if err = run_app(steps, w, h); err != "" do return err
	if !os.exists(out) do return "the app drew nothing"

	fmt.println(out)
	if data, rerr := os.read_entire_file(issues, context.allocator); rerr == nil do fmt.print(string(data))
	fmt.println(board_link(page))
	return ""
}

board_link :: proc(page: i64) -> string {
	pid, _ := db.page_project(page)
	ids := make([dynamic]string)
	for f in load_designs(pid).frames do if f.page == page && f.parent == 0 do append(&ids, fmt.aprintf("%d", f.id))
	return fmt.aprintf(
		"share: [Open in Designobo](https://designobo.com/app/open?project=%d&frames=%s)",
		pid,
		strings.join(ids[:], ","),
	)
}

POINTER_GAP :: 160.0

cli_point :: proc(a: Cli_Args) -> string {
	if err := cli_need(a, 2, "point"); err != "" do return err
	frame, node, err := cli_end(a.pos[0])
	if err != "" do return err
	if node == "" do return "point at a layer: FRAME-LAYER, as tree prints it"
	text, terr := cli_text_arg(a, 1)
	if terr != "" do return terr
	side := a.flags["side"]
	if side == "" do side = "right"
	if side != "right" && side != "left" do return fmt.aprintf("-side %q: right or left", side)
	gap := POINTER_GAP
	w := 720.0
	if v, verr := cli_num(a, "w"); verr != "" do return verr
	else if n, ok := v.?; ok do w = n

	_, page, found := db.frame_place(frame)
	if !found do return fmt.aprintf("no frame %d", frame)
	b, berr := board_open(page)
	if berr != "" do return berr
	f := find_design(b.p, frame)
	if f == nil || !is_design(f) do return fmt.aprintf("frame %d isn't a design", frame)
	node = view_layer(f, node)
	if !strings.contains(node, "/") && d.find_node(f.doc.root, node) == nil do return fmt.aprintf("frame %d has no layer %s (tree %d lists them)", frame, node, frame)

	n, nerr := new_board_frame(&b, "Pointer", "pointer", f.id)
	if nerr != "" do return nerr
	if err = fill_note(&b, n, text, w); err != "" do return err
	if err = board_save(&b); err != "" do return err
	ar := db.Arrow {
		page       = page,
		from_frame = n.id,
		from_side  = side == "right" ? "left" : "right",
		to_frame   = f.id,
		to_node    = node,
		to_side    = side,
		color      = "amber",
		heads      = "dot",
	}
	db.insert_arrow(ar)
	b.want_nodes = true
	if err = board_measure(&b); err != "" do return err

	fb := box_of(&b, f)
	nb, shown := b.nodes[node]
	if !shown do return fmt.aprintf("frame %d has no layer %s on show (tree %d lists them)", frame, node, frame)
	ns := b.size[n.id]
	x := side == "right" ? fb[0] + fb[2] + gap : fb[0] - gap - ns[0]
	y := nb[1] + nb[3] / 2 - ns[1] / 2
	home := section_of(&b, f)
	for _ in 0 ..< 200 {
		hit: ^Design
		for o in board_frames(&b) {
			if o.id == n.id || o.id == f.id || (home != nil && o.id == home.id) do continue
			if is_section(o) && boxes_hit(fb, box_of(&b, o)) do continue
			if boxes_hit({x, y, ns[0], ns[1]}, box_of(&b, o), 40) {
				hit = o
				break
			}
		}
		if hit == nil do break
		owner := hit
		if is_note(hit) do if p := find_design(b.p, hit.parent); p != nil && !is_section(p) do owner = p
		if side == "right" && owner != f && !is_section(owner) {
			og := group_of(&b, owner)
			if og[0] >= fb[0] + fb[2] {
				before := box_of(&b, owner)
				move_to(&b, owner, owner.x + (x + ns[0] + 240 - og[0]), owner.y)
				make_room(&b, owner, before)
				continue
			}
		}
		hb := box_of(&b, hit)
		y = hb[1] + hb[3] + 40
	}
	move_to(&b, n, x, y)
	if home != nil do if err = fit_section(&b, home); err != "" do return err
	if err = board_save(&b); err != "" do return err
	fmt.printf("pointer %d on %s at %s,%s\n", n.id, node, d.css_format_float(n.x), d.css_format_float(n.y))
	return ""
}

cli_fit :: proc(a: Cli_Args) -> string {
	if err := cli_need(a, 1, "fit"); err != "" do return err
	ids, err := cli_ids(a.pos[0])
	if err != "" do return err
	_, page, found := db.frame_place(ids[0])
	if !found do return fmt.aprintf("no frame %d", ids[0])
	b, berr := board_open(page)
	if berr != "" do return berr
	items, ierr := board_items(&b, ids)
	if ierr != "" do return ierr

	for f in items {
		if !is_design(f) do return fmt.aprintf("frame %d isn't a design; notes and sections fit by themselves", f.id)
		out, res, serr := d.update_styles(f.doc, {f.doc.root.id}, parse_styles("height: fit-content"))
		if serr == "" do serr = d.rejected(res.warnings[:])
		if serr != "" do return serr
		f.doc, f.edited = out, true
		touch(&b, f)
	}
	if err = board_save(&b); err != "" do return err
	if err = board_measure(&b); err != "" do return err

	for f in items {
		h := math.round(b.size[f.id][1])
		if h <= 0 do return fmt.aprintf("frame %d measured empty", f.id)
		out, res, serr := d.update_styles(f.doc, {f.doc.root.id}, parse_styles(fmt.aprintf("height: %dpx", int(h))))
		if serr == "" do serr = d.rejected(res.warnings[:])
		if serr != "" do return serr
		f.doc, f.edited = out, true
		touch(&b, f)
		fmt.printf("frame %d %q is %dpx tall\n", f.id, f.name, int(h))
	}
	for f in items do if s := section_of(&b, f); s != nil {
		if err = board_save(&b); err != "" do return err
		if err = board_measure(&b); err != "" do return err
		if err = fit_section(&b, s); err != "" do return err
	}
	return board_save(&b)
}

DISC_SIZE :: 160.0
DISC_GAP :: 40.0
DISC_RED :: "#e5484d"

Finding :: struct {
	frame: i64,
	node:  string,
	words: string,
	text:  string,
	fix:   string,
}

cli_new_findings :: proc(a: Cli_Args) -> string {
	if err := cli_need(a, 2, "new-findings"); err != "" do return err
	page, err := cli_id(a, 0)
	if err != "" do return err
	src := a.pos[1]
	data: []u8
	rerr: os.Error
	if src == "-" do data, rerr = os.read_entire_file(os.stdin, context.allocator)
	else do data, rerr = os.read_entire_file(src, context.allocator)
	if rerr != nil do return fmt.aprintf("can't read %s: %v", src, rerr)

	list := make([dynamic]Finding)
	for raw, i in strings.split_lines(string(data)) {
		line := strings.trim_space(raw)
		if line == "" || strings.has_prefix(line, "#") do continue
		cells := strings.split(line, "|")
		for &c in cells do c = strings.trim_space(c)
		if len(cells) < 2 || cells[1] == "" do return fmt.aprintf("line %d: FRAME | what breaks | detail | fix", i + 1)
		fd: Finding
		if fd.frame, fd.node, err = cli_end(cells[0]); err != "" do return fmt.aprintf("line %d: %s", i + 1, err)
		fd.words = cells[1]
		if len(cells) > 2 do fd.text = cells[2]
		if len(cells) > 3 do fd.fix = cells[3]
		append(&list, fd)
	}
	if len(list) == 0 do return "no findings: give lines like FRAME | what breaks | detail | fix"
	pl, perr := cli_placement(a)
	if perr != "" do return perr

	b, berr := board_open(page)
	if berr != "" do return berr
	for f in board_frames(&b) do if f.kind == "disc" || is_note(f) && f.name == "Findings" do drop_frame(&b, f)

	discs := make([dynamic]^Design)
	for fd, i in list {
		f := find_design(b.p, fd.frame)
		if f == nil || f.page != page || !is_design(f) do return fmt.aprintf("finding %d: frame %d isn't a design on page %d", i + 1, fd.frame, page)
		list[i].node = view_layer(f, fd.node)
		fd := list[i]
		if fd.node != "" && !strings.contains(fd.node, "/") && d.find_node(f.doc.root, fd.node) == nil do return fmt.aprintf("finding %d: frame %d has no layer %s (tree %d lists them)", i + 1, fd.frame, fd.node, fd.frame)
		n, nerr := new_board_frame(&b, fmt.aprintf("%d · %s", i + 1, fd.words), "disc", f.id)
		if nerr != "" do return nerr
		html := fmt.aprintf(
			`<div data-name="Disc" style="display: flex; align-items: center; justify-content: center; width: %dpx; height: %dpx; border-radius: %dpx; background: %s"><p style="margin: 0; %s; font-weight: 700; color: #ffffff">%d</p></div>`,
			int(DISC_SIZE),
			int(DISC_SIZE),
			int(DISC_SIZE / 2),
			DISC_RED,
			TYPE_SUBHEADING,
			i + 1,
		)
		if err = fill_html(&b, n, html, DISC_SIZE); err != "" do return err
		append(&discs, n)
		if fd.node != "" do append(&b.want_keys, fd.node)
	}

	tb := strings.builder_make()
	strings.write_string(&tb, "^ Findings\n## Where it breaks\n")
	if v := a.flags["answer"]; v != "" do fmt.sbprintf(&tb, "= %s\n", v)
	for fd, i in list {
		fmt.sbprintf(&tb, "---\n### %d %s\n", i + 1, fd.words)
		if fd.text != "" do fmt.sbprintf(&tb, "> %s\n", fd.text)
		if fd.fix != "" do fmt.sbprintf(&tb, "- Fix: %s\n", fd.fix)
	}
	if v := a.flags["fix-first"]; v != "" do fmt.sbprintf(&tb, "---\n^ Fix first\n+ %s\n", v)
	note, nerr := new_board_frame(&b, "Findings", "note")
	if nerr != "" do return nerr
	if err = fill_note(&b, note, strings.to_string(tb), 1600); err != "" do return err
	note.name = "Findings"

	if err = board_save(&b); err != "" do return err
	if err = board_measure(&b); err != "" do return err

	sections := make([dynamic]^Design)
	placed := make([dynamic]Box)
	for fd, i in list {
		f := find_design(b.p, fd.frame)
		fb := box_of(&b, f)
		half := DISC_SIZE / 2
		x, y := fb[0] + fb[2] - DISC_SIZE - DISC_GAP, fb[1] + DISC_GAP
		if fd.node != "" {
			nb, ok := b.nodes[fd.node]
			if !ok do return fmt.aprintf("finding %d: frame %d has no layer %s on show (tree %d lists them)", i + 1, fd.frame, fd.node, fd.frame)
			x, y = nb[0] + nb[2] - half, nb[1] - half
		}
		for _ in 0 ..< 50 {
			hit := false
			for o in placed do if boxes_hit({x, y, DISC_SIZE, DISC_SIZE}, o, DISC_GAP / 2) {
				y = o[1] + o[3] + DISC_GAP / 2
				hit = true
			}
			if !hit do break
		}
		append(&placed, Box{x, y, DISC_SIZE, DISC_SIZE})
		move_to(&b, discs[i], x, y)
		if s := section_of(&b, f); s != nil && !slice.contains(sections[:], s) do append(&sections, s)
	}

	if pl.set {
		if err = place(&b, note, pl); err != "" do return err
	} else {
		x0, y0, x1 := math.F64_MAX, math.F64_MAX, -math.F64_MAX
		for f in board_frames(&b) {
			if f.id == note.id || f.kind == "title" || find_design(b.p, f.parent) != nil do continue
			g := box_of(&b, f)
			x0, y0, x1 = min(x0, g[0]), min(y0, g[1]), max(x1, g[0] + g[2])
		}
		move_to(&b, note, x1 + 400, y0)
	}
	for s in sections do if err = fit_section(&b, s); err != "" do return err
	if err = board_save(&b); err != "" do return err
	fmt.printf(
		"%d findings, list in note %d at %s,%s\n",
		len(list),
		note.id,
		d.css_format_float(note.x),
		d.css_format_float(note.y),
	)
	return ""
}
