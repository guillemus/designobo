package designobo

import "app:db"
import "app:design"
import "app:render"
import "core:fmt"
import "core:math"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:strings"

Box :: [4]f64

Board :: struct {
	designs:       ^Designs,
	page:          i64,
	size:          map[i64][2]f64,
	nodes:         map[string]Box,
	section_heads: map[i64]f64,
	changed:       [dynamic]^Design,
	want_nodes:    bool,
	want_keys:     [dynamic]string,
}

// What sections, drawn as dark panels, say.
SECTION_INK :: "#f4f5f7"
SECTION_BODY :: "#c9cdd4"

NOTE_ACCENT :: "#4078e8"
NOTE_SMALL :: 0.7 // of the text's size

TYPE_DISPLAY :: "font: 650 200px/1.04 Inter; letter-spacing: -5px"
TYPE_HEADING :: "font: 650 128px/1.08 Inter; letter-spacing: -3px"
TYPE_SUBHEADING :: "font: 600 72px/1.2 Inter; letter-spacing: -0.5px"
TYPE_BODY :: "font: 400 56px/1.4 Inter"
TYPE_LABEL :: "font: 600 40px/1.3 Inter; letter-spacing: 4px"
TYPE_SMALL :: "font: 400 40px/1.4 Inter"

SECTION_PAD :: 160.0
SECTION_HEAD_GAP :: 240.0
CAPTION_GAP :: 72.0

board_open :: proc(page: i64) -> (Board, string) {
	board: Board
	project_id, err := cli_page_project(page)
	if err != "" do return board, err

	board.designs = load_designs(project_id)
	board.page = page
	board.changed = make([dynamic]^Design)
	err = board_measure(&board)

	return board, err
}

board_frames :: proc(board: ^Board) -> []^Design {
	frames := make([dynamic]^Design)
	for frame in board.designs.frames {
		if frame.page == board.page {
			append(&frames, frame)
		}
	}
	return frames[:]
}

board_measure :: proc(board: ^Board) -> string {
	board.size = make(map[i64][2]f64)
	board.section_heads = make(map[i64]f64)
	board.nodes = make(map[string]Box)

	// Frames that fit their content, and the ones holding the layers asked for, are laid out.
	measured := make([dynamic]^Design)
	for frame in board_frames(board) {
		if !read_design(board.designs, frame) do continue

		summary, err := design.tree_summary(frame.doc, frame.doc.root.id, 0, nil)
		width, has_width := summary.w.?
		height, has_height := summary.h.?
		unsized := err != "" || !has_width || !has_height
		hugs := !is_design(frame) || frame.doc.hug_w || frame.doc.hug_h
		if unsized || hugs {
			append(&measured, frame)
			continue
		}

		board.size[frame.id] = {width, height}
	}

	nodes := slice.clone_to_dynamic(board.want_keys[:])
	if board.want_nodes {
		for arrow in db.arrow_list(board.page) or_else nil {
			if arrow.to_node != "" do append(&nodes, arrow.to_node)
		}
	}
	for node in nodes {
		frame := find_design(board.designs, key_frame(node))
		if frame != nil && !slice.contains(measured[:], frame) {
			append(&measured, frame)
		}
	}
	if len(measured) == 0 do return ""

	if err := cli_renderer_open(); err != "" do return err
	for frame in measured {
		scene_put(board.designs, frame)
	}
	scene_lay_out()

	for frame in measured {
		box := frame_rect(frame.id) or_continue
		board.size[frame.id] = {box[2], box[3]}
		if is_section(frame) {
			board.section_heads[frame.id] = section_head_height(frame, box)
		}
	}
	for node in nodes {
		board.nodes[node] = render.node_world_rect(node) or_continue
	}

	return ""
}

box_of :: proc(board: ^Board, frame: ^Design) -> Box {
	size := board.size[frame.id]
	return {frame.x, frame.y, size[0], size[1]}
}

box_union :: proc(a, c: Box) -> Box {
	x0 := min(a[0], c[0])
	y0 := min(a[1], c[1])
	x1 := max(a[0] + a[2], c[0] + c[2])
	y1 := max(a[1] + a[3], c[1] + c[3])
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

children_of :: proc(board: ^Board, frame: ^Design) -> []^Design {
	children := make([dynamic]^Design)
	queue := make([dynamic]i64)
	append(&queue, frame.id)

	// queue grows while we walk it
	for parent_id in queue {
		for candidate in board.designs.frames {
			is_child := candidate.parent == parent_id && candidate.id != frame.id
			if !is_child || slice.contains(queue[:], candidate.id) {
				continue
			}

			append(&queue, candidate.id)
			append(&children, candidate)
		}
	}

	return children[:]
}

captions_of :: proc(board: ^Board, frame: ^Design) -> []^Design {
	captions := make([dynamic]^Design)
	for candidate in board.designs.frames {
		if candidate.parent == frame.id && candidate.kind == "note" {
			append(&captions, candidate)
		}
	}
	return captions[:]
}

group_of :: proc(board: ^Board, frame: ^Design) -> Box {
	box := box_of(board, frame)
	for candidate in board.designs.frames {
		if candidate.parent == frame.id && is_note(candidate) {
			caption_box := box_of(board, candidate)
			box = box_union(box, caption_box)
		}
	}
	return box
}

section_of :: proc(board: ^Board, frame: ^Design) -> ^Design {
	parent := find_design(board.designs, frame.parent)
	if parent != nil && is_section(parent) {
		return parent
	}

	return nil
}

touch :: proc(board: ^Board, frame: ^Design) {
	if !slice.contains(board.changed[:], frame) {
		append(&board.changed, frame)
	}
}

move_to :: proc(board: ^Board, frame: ^Design, x, y: f64) {
	dx := math.round(x) - frame.x
	dy := math.round(y) - frame.y
	if dx == 0 && dy == 0 {
		return
	}

	frame.x += dx
	frame.y += dy
	touch(board, frame)

	for child in children_of(board, frame) {
		child.x += dx
		child.y += dy
		touch(board, child)
	}
}

board_save :: proc(board: ^Board) -> string {
	if len(board.changed) == 0 do return ""

	pin_title(board)
	err := save_designs(board.designs, board.changed[:])
	clear(&board.changed)

	return err
}

Placement :: struct {
	anchor:  i64,
	side:    string,
	align:   string,
	x, y:    Maybe(f64),
	section: i64,
}

placement_given :: proc(placement: Placement) -> bool {
	_, has_x := placement.x.?
	_, has_y := placement.y.?
	return placement.side != "" || placement.section != 0 || has_x || has_y
}

PLACE_FLAGS := [4]string{"right-of", "left-of", "below", "above"}

PLACE_GAP_BESIDE :: 240.0
PLACE_GAP_STACKED :: 360.0
PLACE_MAX_TRIES :: 500

cli_placement :: proc(args: Cli_Args) -> (Placement, string) {
	placement: Placement
	for side in PLACE_FLAGS {
		value := args.flags[side] or_continue
		if placement.side != "" {
			return placement, "give one of -right-of, -left-of, -below and -above"
		}

		id, is_number := strconv.parse_i64(value)
		if !is_number {
			return placement, fmt.aprintf("-%s %q is not a frame id", side, value)
		}

		placement.anchor = id
		placement.side = side
	}

	err: string
	placement.x, placement.y, err = cli_xy(args)
	if err != "" do return placement, err

	placement.align = args.flags["align"]
	switch placement.align {
	case "", "start", "center", "end":
	case:
		return placement, fmt.aprintf("-align %q: start, center or end", placement.align)
	}

	if value, ok := args.flags["in"]; ok {
		id, is_number := strconv.parse_i64(value)
		if !is_number {
			return placement, fmt.aprintf("-in %q is not a section id", value)
		}

		placement.section = id
	}

	return placement, ""
}

placement_check :: proc(designs: ^Designs, page: i64, placement: Placement) -> string {
	if placement.side != "" {
		anchor := find_design(designs, placement.anchor)
		if placement.anchor == page && anchor == nil {
			return fmt.aprintf(
				"-%s takes a frame, view or note id; %d is the page",
				placement.side,
				placement.anchor,
			)
		}
		if anchor == nil || anchor.page != page {
			return fmt.aprintf("no frame %d on page %d", placement.anchor, page)
		}
	}

	if placement.section != 0 {
		target := find_design(designs, placement.section)
		if target == nil || !is_section(target) || target.page != page {
			return fmt.aprintf("no section %d on page %d", placement.section, page)
		}
	}

	return ""
}

place :: proc(board: ^Board, frame: ^Design, placement: Placement) -> string {
	if err := placement_check(board.designs, board.page, placement); err != "" {
		return err
	}
	if placement.section != 0 && is_section(frame) {
		return fmt.aprintf("frame %d is a section; sections don't nest", frame.id)
	}

	if placement.side == "" {
		x := placement.x.? or_else frame.x
		y := placement.y.? or_else frame.y
		move_to(board, frame, x, y)
	} else {
		anchor := find_design(board.designs, placement.anchor)
		if anchor.id == frame.id {
			return "a frame can't sit beside itself"
		}

		horizontal := placement.side == "right-of" || placement.side == "left-of"
		anchor_box := box_of(board, anchor)
		anchor_group := anchor_box
		if !horizontal do anchor_group = group_of(board, anchor)

		own_box := box_of(board, frame)
		own_group := group_of(board, frame)
		offset_x := own_group[0] - own_box[0]
		offset_y := own_group[1] - own_box[1]
		group_w := own_group[2]
		group_h := own_group[3]

		gap := PLACE_GAP_STACKED
		if horizontal do gap = PLACE_GAP_BESIDE

		group_x: f64
		group_y: f64
		switch placement.side {
		case "right-of":
			group_x = anchor_group[0] + anchor_group[2] + gap
		case "left-of":
			group_x = anchor_group[0] - gap - group_w
		case "below":
			group_y = anchor_group[1] + anchor_group[3] + gap
		case "above":
			group_y = anchor_group[1] - gap - group_h
		}

		if horizontal {
			switch placement.align {
			case "center":
				group_y = anchor_box[1] + (anchor_box[3] - own_box[3]) / 2 + offset_y
			case "end":
				group_y = anchor_box[1] + anchor_box[3] - own_box[3] + offset_y
			case:
				group_y = anchor_box[1] + offset_y
			}
		} else {
			switch placement.align {
			case "center":
				group_x = anchor_box[0] + (anchor_box[2] - own_box[2]) / 2 + offset_x
			case "end":
				group_x = anchor_box[0] + anchor_box[2] - own_box[2] + offset_x
			case:
				group_x = anchor_box[0] + offset_x
			}
		}

		own_children := children_of(board, frame)
		home := section_of(board, anchor)
		for _ in 0 ..< PLACE_MAX_TRIES {
			hit: ^Design
			wanted := Box{group_x, group_y, group_w, group_h}
			for other in board_frames(board) {
				if other.id == frame.id ||
				   other.kind == "title" ||
				   slice.contains(own_children, other) {
					continue
				}
				if is_section(other) && (other == home || other.id == placement.section) {
					continue
				}

				other_box: Box
				if is_section(other) || (horizontal && other == anchor) {
					other_box = box_of(board, other)
				} else {
					other_box = group_of(board, other)
				}

				if is_note(other) {
					owner := find_design(board.designs, other.parent)
					if owner != nil && !is_section(owner) {
						continue
					}
				}

				if boxes_hit(wanted, other_box, -1) {
					hit = other
					break
				}
			}

			if hit == nil do break

			hit_box: Box
			if is_section(hit) || (horizontal && hit == anchor) {
				hit_box = box_of(board, hit)
			} else {
				hit_box = group_of(board, hit)
			}

			switch placement.side {
			case "right-of":
				group_x = hit_box[0] + hit_box[2] + gap
			case "left-of":
				group_x = hit_box[0] - gap - group_w
			case "below":
				group_y = hit_box[1] + hit_box[3] + gap
			case "above":
				group_y = hit_box[1] - gap - group_h
			}
		}

		move_to(board, frame, group_x - offset_x, group_y - offset_y)

		joins_home :=
			placement.section == 0 && home != nil && !is_section(frame) && frame.parent != home.id
		if joins_home {
			frame.parent = home.id
			touch(board, frame)
		}
	}

	if placement.section != 0 {
		target := find_design(board.designs, placement.section)
		frame.parent = target.id
		touch(board, frame)
	}

	if own_section := section_of(board, frame); own_section != nil {
		return fit_section(board, own_section)
	}

	return ""
}

cli_place_new :: proc(page: i64, frame: ^Design, args: Cli_Args) -> string {
	placement, err := cli_placement(args)
	if err != "" do return err

	if placement.side == "" && placement.section == 0 {
		return ""
	}

	board, board_err := board_open(page)
	if board_err != "" do return board_err

	board_frame := find_design(board.designs, frame.id)
	if board_frame == nil {
		return fmt.aprintf("no frame %d", frame.id)
	}

	if err = place(&board, board_frame, placement); err != "" {
		return err
	}
	if err = board_save(&board); err != "" {
		return err
	}

	frame.x = board_frame.x
	frame.y = board_frame.y
	frame.parent = board_frame.parent

	return ""
}

TITLE_W :: 3200.0
TITLE_SIZE :: 84.0
TITLE_GAP :: 400.0

title_of :: proc(board: ^Board) -> ^Design {
	for frame in board_frames(board) {
		if frame.kind == "title" do return frame
	}
	return nil
}

pin_title :: proc(board: ^Board) {
	title := title_of(board)
	if title == nil do return

	content: Box
	has_content := false
	for frame in board_frames(board) {
		if frame == title || frame.parent == title.id {
			continue
		}

		frame_box := box_of(board, frame)
		if has_content {
			content = box_union(content, frame_box)
		} else {
			content = frame_box
		}
		has_content = true
	}

	if !has_content do return

	title_size := board.size[title.id]
	move_to(board, title, content[0], content[1] - TITLE_GAP - title_size[1])
}

cli_title :: proc(args: Cli_Args) -> string {
	page, err := cli_need_id(args, 2, "title")
	if err != "" do return err

	text, text_err := cli_text_arg(args, 1)
	if text_err != "" do return text_err

	text = strings.trim_left(text, " \n")
	if !strings.has_prefix(text, "# ") do text = fmt.aprintf("# %s", text)

	board, board_err := board_open(page)
	if board_err != "" do return board_err

	title := title_of(&board)
	if title == nil {
		title, err = new_board_frame(&board, "Title", "title")
		if err != "" do return err
	}

	if err = fill_note(&board, title, text, TITLE_W); err != "" {
		return err
	}
	if err = board_save(&board); err != "" {
		return err
	}
	if err = board_measure(&board); err != "" {
		return err
	}

	pin_title(&board)
	if err = board_save(&board); err != "" {
		return err
	}

	title_x := design.css_format_float(title.x)
	title_y := design.css_format_float(title.y)
	fmt.printf("title %d %q at %s,%s\n", title.id, title.name, title_x, title_y)

	return ""
}

repin_title :: proc(page: i64) -> string {
	page_row, db_err := db.page_get(page, context.temp_allocator)
	if db_err != nil do return ""

	project_id := page_row.project

	has_title := false
	project_designs := load_designs(project_id)
	for frame in project_designs.frames {
		if frame.page == page && frame.kind == "title" {
			has_title = true
		}
	}
	if !has_title do return ""

	board, err := board_open(page)
	if err != "" do return err

	pin_title(&board)
	title := title_of(&board)
	if title != nil do touch(&board, title)

	return board_save(&board)
}

html_escape :: proc(text: string) -> string {
	builder := strings.builder_make()
	design.html_escape(&builder, text)
	return strings.to_string(builder)
}

NOTE_RULE :: "rgba(123, 125, 130, 0.4)"

NOTE_NAME_MAX :: 48
NOTE_NAME_CUT :: 45

// note_numeral is a heading's text, with the step number it starts with set lighter.
note_numeral :: proc(body: string) -> string {
	numeral_end := 0
	for numeral_end < len(body) && body[numeral_end] >= '0' && body[numeral_end] <= '9' {
		numeral_end += 1
	}

	has_letter :=
		numeral_end > 0 &&
		numeral_end < len(body) &&
		body[numeral_end] >= 'a' &&
		body[numeral_end] <= 'z'
	if has_letter do numeral_end += 1

	has_numeral := numeral_end > 0 && numeral_end < len(body) && body[numeral_end] == ' '
	if !has_numeral do return note_inline(body)

	rest := strings.trim_left(body[numeral_end:], " ·")
	return fmt.aprintf(
		`<span style="font-weight: 400">%s  </span>%s`,
		body[:numeral_end],
		note_inline(rest),
	)
}

table_cells :: proc(line: string) -> []string {
	trimmed := strings.trim_space(line)
	inner := strings.trim(trimmed, "|")
	cells := strings.split(inner, "|")
	for &cell in cells {
		cell = strings.trim_space(cell)
	}
	return cells
}

// The lines of a note's text not written yet.
@(private = "file")
Note_Lines :: struct {
	html:  strings.Builder,
	bytes: int,
	spans: int, // at most
	blank: int, // lines, written once more text follows
}

@(private = "file")
note_lines_flush :: proc(builder: ^strings.Builder, lines: ^Note_Lines, size: f64) {
	if lines.bytes > 0 do note_text_html(builder, strings.to_string(lines.html), size)

	lines^ = {}
}

// note_lines_add adds a line to the text, or starts another if it wouldn't fit in one.
@(private = "file")
note_lines_add :: proc(
	builder: ^strings.Builder,
	lines: ^Note_Lines,
	line, line_html: string,
	size: f64,
) {
	bytes := len(line) + lines.blank + len("•  \n")
	spans := 2 * strings.count(line_html, "<") + 2
	too_long := lines.bytes + bytes > design.MAX_TEXT_BYTES
	if too_long || lines.spans + spans > design.MAX_SPANS {
		note_lines_flush(builder, lines, size)
	}

	if lines.html.buf == nil do lines.html = strings.builder_make()
	if lines.bytes > 0 {
		for _ in 0 ..= lines.blank {
			strings.write_string(&lines.html, "<br>")
		}
	}
	strings.write_string(&lines.html, line_html)

	lines.bytes += bytes
	lines.spans += spans
	lines.blank = 0
}

// note_html is the HTML of a note agents write, and its name: what typing the lines by hand makes,
// with what can't be typed, such as a table, between the texts.
note_html :: proc(text: string, size: f64) -> (string, string) {
	builder := strings.builder_make()
	name := ""
	note_text, _ := strings.replace_all(text, "\\n", "\n")

	text_lines: Note_Lines
	lines := strings.split_lines(note_text)
	for &line in lines {
		line = strings.trim_space(line)
	}

	for i := 0; i < len(lines); i += 1 {
		line := lines[i]
		if line == "" {
			text_lines.blank += 1
			continue
		}

		if strings.has_prefix(line, "$ ") {
			note_lines_flush(&builder, &text_lines, size)
			strings.write_string(
				&builder,
				`<div data-name="Stats" style="display: flex; gap: 120px; align-items: flex-start">`,
			)
			for ; i < len(lines) && strings.has_prefix(lines[i], "$ "); i += 1 {
				value, _, yardstick := strings.partition(lines[i][2:], "|")
				value = strings.trim_space(value)
				yardstick = strings.trim_space(yardstick)

				fmt.sbprintf(
					&builder,
					`<div data-name="Stat" style="display: flex; flex-direction: column; gap: 12px">`,
				)
				fmt.sbprintf(
					&builder,
					`<p data-name="Value" style="margin: 0; %s; color: %s">%s</p>`,
					TYPE_DISPLAY,
					NOTE_COLOR,
					html_escape(value),
				)
				if yardstick != "" {
					fmt.sbprintf(
						&builder,
						`<p data-name="Yardstick" style="margin: 0; %s; color: %s">%s</p>`,
						TYPE_SMALL,
						NOTE_COLOR,
						html_escape(yardstick),
					)
				}
				strings.write_string(&builder, `</div>`)

				if name == "" do name = value
			}
			i -= 1
			strings.write_string(&builder, `</div>`)
			continue
		}

		if strings.has_prefix(line, "|") {
			note_lines_flush(&builder, &text_lines, size)
			strings.write_string(
				&builder,
				`<div data-name="Table" style="display: flex; flex-direction: column">`,
			)
			is_head := true
			for ; i < len(lines) && strings.has_prefix(lines[i], "|"); i += 1 {
				cells := table_cells(lines[i])
				joined := strings.join(cells, "")
				if len(strings.trim(joined, "-: ")) == 0 {
					continue
				}

				row_name := "Row"
				if is_head do row_name = "Head"
				fmt.sbprintf(
					&builder,
					`<div data-name="%s" style="display: flex; gap: 48px; padding: 20px 0; border-bottom: 2px solid %s">`,
					row_name,
					NOTE_RULE,
				)

				for cell in cells {
					font: string
					cell_html: string
					if is_head {
						font = fmt.aprintf("%s; color: %s", TYPE_LABEL, NOTE_COLOR)
						cell_html = html_escape(strings.to_upper(cell))
					} else {
						font = fmt.aprintf("%s; color: %s", TYPE_BODY, NOTE_COLOR)
						cell_html = note_inline(cell)
					}
					fmt.sbprintf(
						&builder,
						`<p style="margin: 0; flex: 1; %s">%s</p>`,
						font,
						cell_html,
					)
				}

				strings.write_string(&builder, `</div>`)
				is_head = false
			}
			i -= 1
			strings.write_string(&builder, `</div>`)
			continue
		}

		if strings.has_prefix(line, "@ ") {
			note_lines_flush(&builder, &text_lines, size)
			marker := strings.to_upper(line[2:])
			fmt.sbprintf(
				&builder,
				`<div data-name="Marker" style="display: flex; align-self: flex-start; padding: 20px 44px; border: 4px solid %s; border-radius: 999px"><p style="margin: 0; %s; color: %s">%s</p></div>`,
				NOTE_COLOR,
				TYPE_LABEL,
				NOTE_COLOR,
				html_escape(marker),
			)
			if name == "" do name = marker
			continue
		}

		if strings.trim_left(line, "-") == "" && len(line) >= 3 {
			note_lines_flush(&builder, &text_lines, size)
			fmt.sbprintf(
				&builder,
				`<div data-name="Rule" style="height: 3px; background: %s"></div>`,
				NOTE_RULE,
			)
			continue
		}

		body := line
		inner := ""
		is_name := true
		switch {
		case strings.has_prefix(line, "### "):
			body = line[4:]
			inner = note_heading_html(note_numeral(body), 3, size)
		case strings.has_prefix(line, "## "):
			body = line[3:]
			inner = note_heading_html(note_numeral(body), 2, size)
		case strings.has_prefix(line, "# "):
			body = line[2:]
			inner = note_heading_html(note_inline(body), 1, size)
		case strings.has_prefix(line, "! "):
			body = line[2:]
			inner = note_heading_html(note_inline(body), 2, size)
		case strings.has_prefix(line, "= "):
			body = line[2:]
			inner = fmt.aprintf(
				`<span style="font-weight: %d">%s</span>`,
				design.BOLD_WEIGHT,
				note_inline(body),
			)
		case strings.has_prefix(line, "+ "):
			body = line[2:]
			inner = note_inline(body)
		case strings.has_prefix(line, "^ "):
			body = strings.to_upper(line[2:])
			inner = fmt.aprintf(
				`<span style="font-weight: 600; font-size: %vpx; color: %s">%s</span>`,
				math.round(size * NOTE_SMALL),
				NOTE_ACCENT,
				html_escape(body),
			)
			is_name = false
		case strings.has_prefix(line, "- "):
			body = line[2:]
			inner = fmt.aprintf("•  %s", note_inline(body))
		case strings.has_prefix(line, "> "):
			body = line[2:]
			inner = fmt.aprintf(
				`<span style="font-size: %vpx">%s</span>`,
				math.round(size * NOTE_SMALL),
				note_inline(body),
			)
		case:
			inner = note_inline(body)
		}

		note_lines_add(&builder, &text_lines, body, inner, size)
		if name == "" && is_name do name = note_words(body)
	}
	note_lines_flush(&builder, &text_lines, size)

	return strings.to_string(builder), note_name(name)
}

NOTE_ROOT :: "display: flex; flex-direction: column; gap: 28px; background: transparent; height: fit-content"

NOTE_W :: 1440.0
NEW_FRAME_GAP :: 400.0
SECTION_MIN_H :: 400.0

fill_note :: proc(board: ^Board, frame: ^Design, text: string, width: f64) -> string {
	if err := note_links_check(text); err != "" do return err

	// Rewritten, it keeps its size.
	size := note_body_size(frame.doc)
	if size == 0 {
		size = BOARD_NOTE_SIZE
		if frame.kind == "title" do size = TITLE_SIZE
	}
	html, name := note_html(text, size)
	if html == "" do return "a note needs some text"

	if err := fill_html(board, frame, html, width); err != "" {
		return err
	}

	frame.name = name
	names_gen += 1
	return ""
}

fill_html :: proc(board: ^Board, frame: ^Design, html: string, width: f64) -> string {
	doc := frame.doc
	child_ids := make([dynamic]string)
	for child in doc.root.children {
		append(&child_ids, design.base_of(child).id)
	}
	if len(child_ids) > 0 {
		cleared, _, err := design.delete_nodes(doc, child_ids[:])
		if err != "" do return err

		doc = cleared
	}

	styles := parse_styles(NOTE_ROOT)
	styles["width"] = fmt.aprintf("%dpx", int(width))
	styled, style_result, err := design.update_styles(doc, {doc.root.id}, styles)
	if err == "" {
		err = design.rejected(style_result.warnings[:])
	}
	if err != "" do return err

	into := design.Into {
		parent_id = styled.root.id,
	}
	written, insert_result, insert_err := design.insert_html(
		styled,
		into,
		html,
		&board.designs.library,
	)
	if insert_err == "" {
		insert_err = design.rejected(insert_result.warnings[:])
	}
	if insert_err != "" do return insert_err

	frame.doc = written
	frame.edited = true
	touch(board, frame)

	return ""
}

new_board_frame :: proc(board: ^Board, name, kind: string, parent: i64 = 0) -> (^Design, string) {
	x := 0.0
	y := 0.0
	for other in board_frames(board) {
		if other.kind == "title" do continue

		other_box := box_of(board, other)
		x = max(x, other_box[0] + other_box[2] + NEW_FRAME_GAP)
		y = min(y, other_box[1])
	}

	frame, err := new_design(board.designs, board.page, name, x, y, kind = kind, parent = parent)
	if err != "" do return nil, err

	touch(board, frame)
	return frame, ""
}

cli_text_arg :: proc(args: Cli_Args, from: int) -> (string, string) {
	text := cli_join(args.positional[from:])
	if text == "" || text == "-" {
		data, err := os.read_entire_file(os.stdin, context.allocator)
		if err != nil do return "", fmt.aprint(err)

		text = string(data)
	}

	if strings.trim_space(text) == "" do return "", "no text"

	return text, ""
}

cli_note :: proc(args: Cli_Args) -> string {
	page, err := cli_need_id(args, 2, "note")
	if err != "" do return err

	text, text_err := cli_text_arg(args, 1)
	if text_err != "" do return text_err

	placement, placement_err := cli_placement(args)
	if placement_err != "" do return placement_err

	width_flag, width_err := cli_num(args, "w")
	if width_err != "" do return width_err

	width := width_flag.? or_else NOTE_W

	board, board_err := board_open(page)
	if board_err != "" do return board_err

	if err = placement_check(board.designs, page, placement); err != "" {
		return err
	}

	note, note_err := new_board_frame(&board, "Note", "note")
	if note_err != "" {
		return note_err
	}
	if err = fill_note(&board, note, text, width); err != "" {
		return err
	}
	if err = board_save(&board); err != "" {
		return err
	}
	if err = board_measure(&board); err != "" {
		return err
	}
	if placement_given(placement) {
		if err = place(&board, note, placement); err != "" {
			return err
		}
	}
	if err = board_save(&board); err != "" {
		return err
	}

	note_x := design.css_format_float(note.x)
	note_y := design.css_format_float(note.y)
	fmt.printf("note %d %q at %s,%s\n", note.id, note.name, note_x, note_y)

	return ""
}

cli_edit_note :: proc(args: Cli_Args) -> string {
	id, err := cli_need_id(args, 2, "edit-note")
	if err != "" do return err

	text, text_err := cli_text_arg(args, 1)
	if text_err != "" do return text_err

	_, page, db_err := db.frame_place(id)
	if db_err != nil do return cli_missing(db_err, "no note %d", id)

	board, board_err := board_open(page)
	if board_err != "" do return board_err

	note := find_design(board.designs, id)
	if note == nil || !is_note(note) {
		return fmt.aprintf("frame %d isn't a note", id)
	}

	width_flag, width_err := cli_num(args, "w")
	if width_err != "" do return width_err

	width := width_flag.? or_else board.size[note.id][0]

	if err = fill_note(&board, note, text, width); err != "" {
		return err
	}
	if err = board_save(&board); err != "" {
		return err
	}

	if own_section := section_of(&board, note); own_section != nil {
		if err = board_measure(&board); err != "" {
			return err
		}
		if err = fit_section(&board, own_section); err != "" {
			return err
		}
	}

	return board_save(&board)
}

cli_caption :: proc(args: Cli_Args) -> string {
	id, err := cli_need_id(args, 2, "caption")
	if err != "" do return err

	text, text_err := cli_text_arg(args, 1)
	if text_err != "" do return text_err

	_, page, db_err := db.frame_place(id)
	if db_err != nil do return cli_missing(db_err, "no frame %d", id)

	board, board_err := board_open(page)
	if board_err != "" do return board_err

	frame := find_design(board.designs, id)
	if frame == nil do return fmt.aprintf("no frame %d", id)
	if is_note(frame) do return "a note can't have a caption"

	caption, caption_err := set_caption(&board, frame, text)
	if caption_err != "" do return caption_err

	fmt.printf("caption %d under frame %d %q\n", caption.id, frame.id, frame.name)
	return ""
}

set_caption :: proc(board: ^Board, frame: ^Design, text: string, w := 0.0) -> (^Design, string) {
	caption: ^Design
	for existing in captions_of(board, frame) {
		caption = existing
	}

	err: string
	if caption == nil {
		caption, err = new_board_frame(board, "Caption", "note", frame.id)
		if err != "" do return caption, err
	}

	frame_box := box_of(board, frame)
	caption_w := frame_box[2]
	if w > 0 {
		caption_w = w
	}
	if err = fill_note(board, caption, text, caption_w); err != "" {
		return caption, err
	}

	caption.x = frame_box[0]
	caption.y = frame_box[1] + frame_box[3] + CAPTION_GAP
	if err = board_save(board); err != "" {
		return caption, err
	}

	if own_section := section_of(board, frame); own_section != nil {
		if err = board_measure(board); err != "" {
			return caption, err
		}
		if err = fit_section(board, own_section); err != "" {
			return caption, err
		}

		err = board_save(board)
	}

	return caption, err
}

SECTION_ROOT :: "display: flex; flex-direction: column; gap: 36px; padding: 120px 160px; background: rgba(255, 255, 255, 0.035); border: 3px solid rgba(255, 255, 255, 0.08); border-radius: 80px"

section_html :: proc(name, text: string) -> string {
	builder := strings.builder_make()
	fmt.sbprintf(
		&builder,
		`<p data-name="Heading" style="margin: 0; %s; color: %s">%s</p>`,
		TYPE_HEADING,
		SECTION_INK,
		html_escape(name),
	)

	if strings.trim_space(text) != "" {
		fmt.sbprintf(
			&builder,
			`<p data-name="Description" style="margin: 0; %s; color: %s; max-width: 3200px">%s</p>`,
			TYPE_BODY,
			SECTION_BODY,
			html_escape(text),
		)
	}

	return strings.to_string(builder)
}

fill_section :: proc(
	board: ^Board,
	section_frame: ^Design,
	name, text: string,
	width, height: f64,
) -> string {
	doc := section_frame.doc
	child_ids := make([dynamic]string)
	for child in doc.root.children {
		append(&child_ids, design.base_of(child).id)
	}
	if len(child_ids) > 0 {
		cleared, _, err := design.delete_nodes(doc, child_ids[:])
		if err != "" do return err

		doc = cleared
	}

	styles := parse_styles(SECTION_ROOT)
	styles["width"] = fmt.aprintf("%dpx", int(width))
	styles["height"] = fmt.aprintf("%dpx", int(height))
	styled, style_result, err := design.update_styles(doc, {doc.root.id}, styles)
	if err == "" {
		err = design.rejected(style_result.warnings[:])
	}
	if err != "" do return err

	into := design.Into {
		parent_id = styled.root.id,
	}
	html := section_html(name, text)
	written, insert_result, insert_err := design.insert_html(
		styled,
		into,
		html,
		&board.designs.library,
	)
	if insert_err == "" {
		insert_err = design.rejected(insert_result.warnings[:])
	}
	if insert_err != "" do return insert_err

	section_frame.doc = written
	section_frame.edited = true
	section_frame.name = name
	names_gen += 1
	touch(board, section_frame)

	return ""
}

section_texts :: proc(section_frame: ^Design) -> (string, string) {
	description := ""
	for child in section_frame.doc.root.children {
		text_node := child.(^design.Text) or_continue
		if text_node.name == "Description" do description = text_node.text
	}

	return section_frame.name, description
}

fit_section :: proc(board: ^Board, section_frame: ^Design) -> string {
	content: Box
	has_content := false
	for frame in board_frames(board) {
		if frame.parent != section_frame.id {
			continue
		}

		group := group_of(board, frame)
		if has_content {
			content = box_union(content, group)
		} else {
			content = group
		}
		has_content = true
	}

	if !has_content do return ""

	width := content[2] + 2 * SECTION_PAD
	x := content[0] - SECTION_PAD
	current_size := board.size[section_frame.id]
	width_changed := abs(current_size[0] - width) > 0.5
	if width_changed || section_frame.id not_in board.section_heads {
		set_root_size(section_frame, width, max(current_size[1], SECTION_MIN_H))
		touch(board, section_frame)
		if err := board_save(board); err != "" {
			return err
		}
		if err := board_measure(board); err != "" {
			return err
		}
	}

	old_box := box_of(board, section_frame)
	head_height := board.section_heads[section_frame.id]
	y := content[1] - head_height - SECTION_HEAD_GAP
	height := content[1] + content[3] + SECTION_PAD - y
	set_root_size(section_frame, width, height)
	section_frame.x = math.round(x)
	section_frame.y = math.round(y)
	board.size[section_frame.id] = {width, height}
	touch(board, section_frame)
	make_room(board, section_frame, old_box)

	return ""
}

make_room :: proc(board: ^Board, grown: ^Design, old_box: Box) {
	new_box := box_of(board, grown)
	grew_down := (new_box[1] + new_box[3]) - (old_box[1] + old_box[3])
	grew_right := (new_box[0] + new_box[2]) - (old_box[0] + old_box[2])

	for other in board_frames(board) {
		if other.id == grown.id || find_design(board.designs, other.parent) != nil {
			continue
		}

		other_group := group_of(board, other)
		if !boxes_hit(new_box, other_group) || boxes_hit(old_box, other_group) {
			continue
		}

		below_old := other_group[1] >= old_box[1] + old_box[3] - 1
		right_of_old := other_group[0] >= old_box[0] + old_box[2] - 1
		switch {
		case grew_down > 0 && below_old:
			move_to(board, other, other.x, other.y + grew_down)
		case grew_right > 0 && right_of_old:
			move_to(board, other, other.x + grew_right, other.y)
		case:
			continue
		}

		make_room(board, other, other_group)
	}
}

set_root_size :: proc(frame: ^Design, w, h: f64) {
	styles := make(design.Styles)
	styles["width"] = fmt.aprintf("%dpx", int(math.round(w)))
	styles["height"] = fmt.aprintf("%dpx", int(math.round(h)))

	resized, _, err := design.update_styles(frame.doc, {frame.doc.root.id}, styles)
	if err == "" {
		frame.doc = resized
		frame.edited = true
	}
}

cli_ids :: proc(text: string) -> ([]i64, string) {
	ids := make([dynamic]i64)
	for part in strings.split(text, ",") {
		trimmed := strings.trim_space(part)
		if trimmed == "" do continue

		id, ok := strconv.parse_i64(trimmed)
		if !ok do return nil, fmt.aprintf("%q is not a frame id", trimmed)

		append(&ids, id)
	}
	if len(ids) == 0 {
		return nil, fmt.aprintf("%q has no frame ids: give them split by commas", text)
	}

	return ids[:], ""
}

board_items :: proc(board: ^Board, ids: []i64) -> ([]^Design, string) {
	items := make([dynamic]^Design)
	for id in ids {
		frame := find_design(board.designs, id)
		if frame == nil || frame.page != board.page {
			return nil, fmt.aprintf("no frame %d on page %d", id, board.page)
		}

		append(&items, frame)
	}

	return items[:], ""
}

NEW_SECTION_W :: 2000
NEW_SECTION_H :: 1000

cli_new_section :: proc(args: Cli_Args) -> string {
	page, err := cli_need_id(args, 3, "new-section")
	if err != "" do return err

	name := strings.trim_space(args.positional[1])
	if len(args.positional) < 3 {
		return "a section needs frames: new-section PAGE NAME ID,ID"
	}

	ids, ids_err := cli_ids(cli_join(args.positional[2:]))
	if ids_err != "" do return ids_err

	board, board_err := board_open(page)
	if board_err != "" do return board_err

	items, items_err := board_items(&board, ids)
	if items_err != "" do return items_err

	for item in items {
		if is_section(item) {
			return fmt.aprintf("frame %d is a section; sections don't nest", item.id)
		}
	}

	layout := args.flags["as"]
	if layout == "" {
		layout = "keep"
		for item, i in items {
			for other in items[i + 1:] {
				item_group := group_of(&board, item)
				other_group := group_of(&board, other)
				if boxes_hit(item_group, other_group) do layout = "row"
			}
		}
	}

	if layout != "keep" {
		first := items[0]
		if err = arrange(&board, items, layout, args, first.x, first.y); err != "" {
			return err
		}
	}

	section_frame, section_err := new_board_frame(&board, name, "section")
	if section_err != "" do return section_err

	for item in items {
		item.parent = section_frame.id
		touch(&board, item)
	}

	description := args.flags["text"]
	err = fill_section(&board, section_frame, name, description, NEW_SECTION_W, NEW_SECTION_H)
	if err != "" do return err

	if err = board_save(&board); err != "" {
		return err
	}
	if err = board_measure(&board); err != "" {
		return err
	}
	if err = fit_section(&board, section_frame); err != "" {
		return err
	}
	if err = board_save(&board); err != "" {
		return err
	}

	section_x := design.css_format_float(section_frame.x)
	section_y := design.css_format_float(section_frame.y)
	fmt.printf(
		"section %d %q round %d frames, at %s,%s\n",
		section_frame.id,
		name,
		len(items),
		section_x,
		section_y,
	)

	return ""
}

cli_section :: proc(args: Cli_Args) -> string {
	id, err := cli_need_id(args, 1, "section")
	if err != "" do return err

	_, page, db_err := db.frame_place(id)
	if db_err != nil do return cli_missing(db_err, "no section %d", id)

	board, board_err := board_open(page)
	if board_err != "" do return board_err

	section_frame := find_design(board.designs, id)
	if section_frame == nil || !is_section(section_frame) {
		return fmt.aprintf("frame %d isn't a section", id)
	}

	old_name, old_text := section_texts(section_frame)
	name := args.flags["name"] or_else old_name
	text := args.flags["text"] or_else old_text

	if value, ok := args.flags["add"]; ok {
		ids, ids_err := cli_ids(value)
		if ids_err != "" do return ids_err

		items, items_err := board_items(&board, ids)
		if items_err != "" do return items_err

		for item in items {
			if is_section(item) {
				return fmt.aprintf("frame %d is a section; sections don't nest", item.id)
			}

			item.parent = section_frame.id
			touch(&board, item)
		}
	}

	if value, ok := args.flags["remove"]; ok {
		ids, ids_err := cli_ids(value)
		if ids_err != "" do return ids_err

		for removed_id in ids {
			member := find_design(board.designs, removed_id)
			if member == nil || member.parent != section_frame.id {
				return fmt.aprintf("frame %d isn't in section %d", removed_id, section_frame.id)
			}

			member.parent = 0
			touch(&board, member)
		}
	}

	if layout := args.flags["as"]; layout != "" {
		members := make([dynamic]^Design)
		for frame in board_frames(&board) {
			if frame.parent == section_frame.id {
				append(&members, frame)
			}
		}

		top_left_first :: proc(a, b: ^Design) -> bool {
			return a.y < b.y || (a.y == b.y && a.x < b.x)
		}
		slice.sort_by(members[:], top_left_first)

		if len(members) > 0 {
			first := members[0]
			if err = arrange(&board, members[:], layout, args, first.x, first.y); err != "" {
				return err
			}
		}
	}

	section_box := box_of(&board, section_frame)
	err = fill_section(&board, section_frame, name, text, section_box[2], section_box[3])
	if err != "" do return err

	if err = board_save(&board); err != "" {
		return err
	}
	if err = board_measure(&board); err != "" {
		return err
	}
	if err = fit_section(&board, section_frame); err != "" {
		return err
	}

	return board_save(&board)
}

cli_arrange :: proc(args: Cli_Args) -> string {
	page, err := cli_need_id(args, 2, "arrange")
	if err != "" do return err

	layout := args.positional[1]

	board, board_err := board_open(page)
	if board_err != "" do return board_err

	items: []^Design
	if len(args.positional) > 2 {
		ids, ids_err := cli_ids(cli_join(args.positional[2:]))
		if ids_err != "" do return ids_err

		items_err: string
		items, items_err = board_items(&board, ids)
		if items_err != "" do return items_err
	} else if layout == "flow" {
		root := args.flags["root"]
		if root == "" do return "arrange PAGE flow needs -root FRAME, or the frames"
	} else {
		return fmt.aprintf(
			"arrange %d %s needs the frames to lay out: arrange PAGE %s ID,ID",
			page,
			layout,
			layout,
		)
	}

	if layout == "flow" && len(items) == 0 {
		root_id, ok := strconv.parse_i64(args.flags["root"])
		if !ok {
			return fmt.aprintf("-root %q is not a frame id", args.flags["root"])
		}

		reach := flow_reach(&board, root_id)
		items_err: string
		if items, items_err = board_items(&board, reach); items_err != "" {
			return items_err
		}
	}

	if len(items) == 0 do return "nothing to arrange"

	for item in items {
		if item.kind == "title" {
			return fmt.aprintf(
				"title %d stays above everything on its page by itself: arrange the frames without it",
				item.id,
			)
		}
	}

	first := items[0]
	start := box_of(&board, first)
	for candidate in board.designs.frames {
		is_caption :=
			candidate.parent == first.id && is_note(candidate) && candidate.kind != "marker"
		if is_caption {
			caption_box := box_of(&board, candidate)
			start = box_union(start, caption_box)
		}
	}

	x_flag, y_flag, xy_err := cli_xy(args)
	if xy_err != "" do return xy_err

	x := x_flag.? or_else start[0]
	y := y_flag.? or_else start[1]
	err = arrange(&board, items, layout, args, x, y)
	if err != "" do return err

	sections := make([dynamic]^Design)
	for item in items {
		own_section := section_of(&board, item)
		if own_section != nil && !slice.contains(sections[:], own_section) {
			append(&sections, own_section)
		}
	}

	for own_section in sections {
		if err = fit_section(&board, own_section); err != "" {
			return err
		}
	}

	if err = board_save(&board); err != "" {
		return err
	}
	if err = repin_title(page); err != "" {
		return err
	}

	for item in items {
		item_kind := kind_word(item)
		item_x := design.css_format_float(item.x)
		item_y := design.css_format_float(item.y)
		fmt.printf("%s %d %q at %s,%s\n", item_kind, item.id, item.name, item_x, item_y)
	}

	return ""
}

kind_word :: proc(frame: ^Design) -> string {
	if is_note(frame) do return "note"
	if is_section(frame) do return "section"

	return "frame"
}

flow_reach :: proc(board: ^Board, root: i64) -> []i64 {
	reached := make([dynamic]i64)
	append(&reached, root)

	arrows, _ := db.arrow_list(board.page)
	// reached grows while we walk it
	for current_id in reached {
		for arrow in arrows {
			if arrow.heads == "dot" {
				continue
			}
			if arrow.from_frame == current_id && !slice.contains(reached[:], arrow.to_frame) {
				append(&reached, arrow.to_frame)
			}
			if arrow.to_frame == current_id && !slice.contains(reached[:], arrow.from_frame) {
				append(&reached, arrow.from_frame)
			}
		}
	}

	return reached[:]
}

arrange :: proc(
	board: ^Board,
	items: []^Design,
	layout: string,
	args: Cli_Args,
	x, y: f64,
) -> string {
	gap := 240.0

	put :: proc(board: ^Board, frame: ^Design, group_x, group_y: f64) {
		group := group_of(board, frame)
		move_to(board, frame, group_x + (frame.x - group[0]), group_y + (frame.y - group[1]))
	}

	switch layout {
	case "row":
		cursor_x := x
		for item in items {
			put(board, item, cursor_x, y)
			item_group := group_of(board, item)
			cursor_x += item_group[2] + gap
		}
	case "column":
		cursor_y := y
		for item in items {
			put(board, item, x, cursor_y)
			item_group := group_of(board, item)
			cursor_y += item_group[3] + gap
		}
	case "grid":
		per_row := int(math.ceil(math.sqrt(f64(len(items)))))
		if per_row_flag := args.flags["per-row"]; per_row_flag != "" {
			count, ok := strconv.parse_int(per_row_flag)
			if !ok || count < 1 {
				return fmt.aprintf("-per-row %q is not a count", per_row_flag)
			}

			per_row = min(count, len(items))
		}

		widths := make([]f64, per_row)
		row_count := (len(items) + per_row - 1) / per_row
		heights := make([]f64, row_count)
		for item, i in items {
			item_group := group_of(board, item)
			column := i % per_row
			row := i / per_row
			widths[column] = max(widths[column], item_group[2])
			heights[row] = max(heights[row], item_group[3])
		}

		for item, i in items {
			cell_x := x
			cell_y := y
			for column in 0 ..< i % per_row {
				cell_x += widths[column] + gap
			}
			for row in 0 ..< i / per_row {
				cell_y += heights[row] + gap * 1.5
			}
			put(board, item, cell_x, cell_y)
		}
	case "flow":
		return arrange_flow(board, items, x, y, args)
	case:
		return fmt.aprintf("can't arrange as %q: row, column, grid or flow", layout)
	}

	return ""
}

FLOW_COLUMN_GAP :: 400.0
FLOW_LABEL_ROOM :: 400.0
FLOW_LABEL_ROOM_PER_CHAR :: 64.0
FLOW_LABEL_MAX_CHARS :: 20
FLOW_ROW_GAP :: 360.0
FLOW_ROW_LABEL_GAP :: 640.0
FLOW_BRANCH_ROOM :: 200.0

drop_frame :: proc(board: ^Board, frame: ^Design) -> string {
	if db_err := db.arrow_delete_by_frame(frame.id); db_err != nil do return cli_db_error(db_err)
	if db_err := db.frame_delete(frame.id); db_err != nil do return cli_db_error(db_err)

	for other, i in board.designs.frames {
		if other == frame {
			ordered_remove(&board.designs.frames, i)
			names_gen += 1
			break
		}
	}

	for other, i in board.changed {
		if other == frame {
			ordered_remove(&board.changed, i)
			break
		}
	}

	return ""
}

markers_of :: proc(board: ^Board, items: []^Design) -> []^Design {
	markers := make([dynamic]^Design)
	for frame in board.designs.frames {
		if frame.kind != "marker" do continue

		for item in items {
			if frame.parent == item.id {
				append(&markers, frame)
			}
		}
	}
	return markers[:]
}

Flow_Cell :: struct {
	column, row, heading: int,
}

arrange_flow :: proc(board: ^Board, items: []^Design, x, y: f64, args: Cli_Args) -> string {
	for marker in markers_of(board, items) {
		fmt.printf(
			"removed marker %d %q: flows have no lanes or start and end markers\n",
			marker.id,
			marker.name,
		)
		if err := drop_frame(board, marker); err != "" do return err
	}

	above := make(map[i64]bool)
	if above_flag := args.flags["above"]; above_flag != "" {
		ids, err := cli_ids(above_flag)
		if err != "" do return err

		for id in ids {
			above[id] = true
		}
	}

	in_items :: proc(items: []^Design, id: i64) -> bool {
		for item in items {
			if item.id == id do return true
		}
		return false
	}

	taken :: proc(cells: map[i64]Flow_Cell, column, row: int) -> bool {
		for _, cell in cells {
			if cell.column == column && cell.row == row {
				return true
			}
		}
		return false
	}

	arrows, _ := db.arrow_list(board.page)
	flow_arrows := make([dynamic]db.Arrow)
	for arrow in arrows {
		is_pointer := arrow.heads == "dot"
		if !is_pointer && in_items(items, arrow.from_frame) && in_items(items, arrow.to_frame) {
			append(&flow_arrows, arrow)
		}
	}

	cells := make(map[i64]Flow_Cell)
	order := make([dynamic]i64)
	root := items[0].id
	cells[root] = {}
	append(&order, root)

	next := 0
	for {
		for ; next < len(order); next += 1 {
			from_id := order[next]
			from := cells[from_id]

			leads_on: i64
			if from.heading == 0 {
				for arrow in flow_arrows {
					_, seen := cells[arrow.to_frame]
					if arrow.from_frame == from_id &&
					   arrow.color == "ink" &&
					   !above[arrow.to_frame] &&
					   !seen {
						leads_on = arrow.to_frame
						break
					}
				}
			}

			for arrow in flow_arrows {
				if arrow.from_frame != from_id {
					continue
				}
				if _, seen := cells[arrow.to_frame]; seen {
					continue
				}

				cell := from
				if arrow.to_frame == leads_on {
					cell.column += 1
					for taken(cells, cell.column, cell.row) {
						cell.row += 1
					}
				} else {
					if cell.heading == 0 {
						cell.heading = 1
						if above[arrow.to_frame] {
							cell.heading = -1
						}
					}

					cell.row += cell.heading
					for taken(cells, cell.column, cell.row) {
						cell.row += cell.heading
					}
				}

				cells[arrow.to_frame] = cell
				append(&order, arrow.to_frame)
			}
		}

		feeder: i64
		fed: Flow_Cell
		for item in items {
			if item.id in cells do continue

			for arrow in flow_arrows {
				if arrow.from_frame == item.id && arrow.to_frame in cells {
					feeder = item.id
					fed = cells[arrow.to_frame]
					break
				}
			}
			if feeder != 0 do break
		}
		if feeder == 0 do break

		cell := fed
		if cell.heading == 0 || cell.column == 0 {
			if cell.heading == 0 {
				cell.heading = 1
				if above[feeder] {
					cell.heading = -1
				}
			}
			cell.row += cell.heading
		} else {
			cell.column -= 1
		}
		for taken(cells, cell.column, cell.row) {
			cell.row += cell.heading
		}

		cells[feeder] = cell
		append(&order, feeder)
	}

	last_column := 0
	for _, cell in cells {
		last_column = max(last_column, cell.column)
	}
	for item in items {
		if item.id not_in cells {
			last_column += 1
			cells[item.id] = {
				column = last_column,
			}
		}
	}

	first_row := 0
	last_row := 0
	for _, cell in cells {
		first_row = min(first_row, cell.row)
		last_row = max(last_row, cell.row)
	}

	column_count := last_column + 1
	row_count := last_row - first_row + 1
	widths := make([]f64, column_count)
	heights := make([]f64, row_count)
	column_gaps := make([]f64, column_count)
	row_gaps := make([]f64, row_count)
	for &column_gap in column_gaps {
		column_gap = FLOW_COLUMN_GAP
	}
	for &row_gap in row_gaps {
		row_gap = FLOW_ROW_GAP
	}

	for item in items {
		item_group := group_of(board, item)
		cell := cells[item.id]
		widths[cell.column] = max(widths[cell.column], item_group[2])
		heights[cell.row - first_row] = max(heights[cell.row - first_row], item_group[3])
	}

	branches := make(map[i64]int)
	for arrow in flow_arrows {
		from := cells[arrow.from_frame]
		to := cells[arrow.to_frame]
		if from.column == to.column && (to.row > from.row) == (from.heading >= 0) {
			branches[arrow.from_frame] += 1
		}
	}

	for arrow in flow_arrows {
		from := cells[arrow.from_frame]
		to := cells[arrow.to_frame]
		label_chars := min(len(arrow.label), FLOW_LABEL_MAX_CHARS)
		if from.column != to.column && arrow.label != "" {
			label_room := FLOW_LABEL_ROOM + FLOW_LABEL_ROOM_PER_CHAR * f64(label_chars)
			left_column := min(from.column, to.column)
			column_gaps[left_column] = max(column_gaps[left_column], label_room)
		}

		if from.column == to.column && arrow.label != "" {
			for row in min(from.row, to.row) ..< max(from.row, to.row) {
				row_gaps[row - first_row] = max(row_gaps[row - first_row], FLOW_ROW_LABEL_GAP)
			}
		}
	}

	for id, count in branches {
		column := cells[id].column
		column_gaps[column] += FLOW_BRANCH_ROOM * f64(max(count - 1, 0))
	}

	row_tops := make([]f64, row_count)
	for row in 0 ..< row_count {
		row_tops[row] = 0
		for above_row in 0 ..< row {
			row_tops[row] += heights[above_row] + row_gaps[above_row]
		}
	}
	top := y
	if _, y_set := args.flags["y"]; !y_set {
		for item in items {
			top = min(top, group_of(board, item)[1])
		}
	}
	shift_y := top - row_tops[0]
	if first_row == 0 do shift_y = y

	for item in items {
		cell := cells[item.id]
		cell_x := x
		for column in 0 ..< cell.column {
			cell_x += widths[column] + column_gaps[column]
		}

		item_group := group_of(board, item)
		row_top := row_tops[cell.row - first_row] + shift_y
		cell_y := math.round(row_top + (item.y - item_group[1]))
		move_to(board, item, cell_x + (item.x - item_group[0]), cell_y)
	}

	for &arrow in flow_arrows {
		from := cells[arrow.from_frame]
		to := cells[arrow.to_frame]
		goes_back := from.column == to.column && abs(to.row) < abs(from.row)

		arrow.from_side = ""
		arrow.to_side = ""
		if goes_back {
			arrow.from_side = "left"
			arrow.to_side = "left"
		}
		if db_err := db.arrow_update(arrow); db_err != nil do return cli_db_error(db_err)
	}

	return ""
}

view_layer :: proc(frame: ^Design, node: string) -> string {
	if node == "" || strings.contains(node, "/") || design.find_node(frame.doc.root, node) != nil {
		return node
	}

	_, _, local_id := strings.partition(node, "-")
	for child in frame.doc.root.children {
		instance := child.(^design.Instance) or_continue
		return fmt.aprintf("%s/%d-%s", instance.id, instance.component, local_id)
	}

	return node
}

cli_frame_end :: proc(text: string) -> (i64, string) {
	id, node, err := cli_end(text)
	if err != "" do return 0, err

	if node != "" {
		return 0, fmt.aprintf(
			"%s is a layer: arrows join whole frames, edge to edge; say which button in -label",
			text,
		)
	}
	return id, ""
}

cli_end :: proc(text: string) -> (i64, string, string) {
	head := text
	node := ""
	if dash := strings.index_byte(text, '-'); dash > 0 {
		head = text[:dash]
		node = text
	}

	id, ok := strconv.parse_i64(head)
	if !ok do return 0, "", fmt.aprintf("%q is not a frame or layer id", text)

	if node == fmt.tprintf("%d-0", id) {
		node = ""
	}

	return id, node, ""
}

ARROW_COLORS := [3]string{"ink", "red", "yellow"}
ARROW_HEADS := [5]string{"end", "start", "both", "none", "dot"}
ARROW_SIDES := [5]string{"", "left", "right", "top", "bottom"}

arrow_flags :: proc(args: Cli_Args, arrow: ^db.Arrow) -> string {
	if value, ok := args.flags["label"]; ok {
		arrow.label = value
	}

	if value, ok := args.flags["color"]; ok {
		if !slice.contains(ARROW_COLORS[:], value) {
			return fmt.aprintf("-color %q: ink, red for a failure or yellow for waiting", value)
		}

		arrow.color = value
	}

	if value, ok := args.flags["heads"]; ok {
		if !slice.contains(ARROW_HEADS[:], value) {
			return fmt.aprintf("-heads %q: end, start, both, none or dot", value)
		}

		arrow.heads = value
	}

	if value, ok := args.flags["dashed"]; ok {
		arrow.dashed = value == "1"
	}

	if args.flags["solid"] == "1" do arrow.dashed = false

	for flag in ([]string{"from-side", "to-side"}) {
		side := args.flags[flag] or_continue
		if side == "auto" {
			side = ""
		}
		if !slice.contains(ARROW_SIDES[:], side) {
			return fmt.aprintf("-%s %q: left, right, top, bottom or auto", flag, side)
		}

		if flag == "from-side" {
			arrow.from_side = side
		} else {
			arrow.to_side = side
		}
	}

	return ""
}

arrow_ends :: proc(arrow: ^db.Arrow) -> string {
	_, from_page, from_err := db.frame_place(arrow.from_frame)
	_, to_page, to_err := db.frame_place(arrow.to_frame)
	if from_err != nil {
		return cli_missing(from_err, "no frame %d", arrow.from_frame)
	}
	if to_err != nil {
		return cli_missing(to_err, "no frame %d", arrow.to_frame)
	}
	if from_page != to_page {
		return fmt.aprintf(
			"frames %d and %d are on different pages",
			arrow.from_frame,
			arrow.to_frame,
		)
	}
	if arrow.from_frame == arrow.to_frame {
		return "an arrow needs two different frames"
	}

	arrow.page = from_page
	return ""
}

cli_arrow :: proc(args: Cli_Args) -> string {
	if err := cli_need(args, 2, "arrow"); err != "" {
		return err
	}

	arrow := db.Arrow {
		color = "ink",
		heads = "end",
	}
	err: string
	arrow.from_frame, err = cli_frame_end(args.positional[0])
	if err != "" do return err

	arrow.to_frame, err = cli_frame_end(args.positional[1])
	if err != "" do return err

	if err = arrow_ends(&arrow); err != "" {
		return err
	}

	if err = arrow_flags(args, &arrow); err != "" {
		return err
	}

	id, insert_err := db.arrow_insert(arrow)
	if insert_err != nil do return cli_db_error(insert_err)
	project_id := project_of_page(arrow.page)
	if db_err := db.project_touch(project_id); db_err != nil do return cli_db_error(db_err)
	fmt.printf("arrow %d from %s to %s\n", id, args.positional[0], args.positional[1])

	return ""
}

project_of_page :: proc(page: i64) -> i64 {
	page_row, _ := db.page_get(page, context.temp_allocator)
	return page_row.project
}

cli_edit_arrow :: proc(args: Cli_Args) -> string {
	id, err := cli_need_id(args, 1, "edit-arrow")
	if err != "" do return err

	arrow, db_err := db.arrow_get(id)
	if db_err != nil do return cli_missing(db_err, "no arrow %d (arrows PAGE lists them)", id)

	if value, ok := args.flags["from"]; ok {
		if arrow.from_frame, err = cli_frame_end(value); err != "" {
			return err
		}
	}
	if value, ok := args.flags["to"]; ok {
		if arrow.to_frame, err = cli_frame_end(value); err != "" {
			return err
		}

		arrow.to_node = ""
	}
	if "from" in args.flags || "to" in args.flags {
		page := arrow.page
		if err = arrow_ends(&arrow); err != "" {
			return err
		}
		if arrow.page != page {
			return fmt.aprintf("arrow %d is on page %d; its frames must be too", id, page)
		}
	}
	if err = arrow_flags(args, &arrow); err != "" {
		return err
	}

	if db_err := db.arrow_update(arrow); db_err != nil do return cli_db_error(db_err)
	project_id := project_of_page(arrow.page)
	if db_err := db.project_touch(project_id); db_err != nil do return cli_db_error(db_err)
	fmt.println(arrow_line(arrow))

	return ""
}

cli_delete_arrow :: proc(args: Cli_Args) -> string {
	if err := cli_need(args, 1, "delete-arrow"); err != "" {
		return err
	}

	ids, err := cli_ids(args.positional[0])
	if err != "" do return err

	for id in ids {
		arrow, db_err := db.arrow_get(id)
		if db_err != nil do return cli_missing(db_err, "no arrow %d (arrows PAGE lists them)", id)

		if db_err := db.arrow_delete(id); db_err != nil do return cli_db_error(db_err)
		project_id := project_of_page(arrow.page)
		if db_err := db.project_touch(project_id); db_err != nil do return cli_db_error(db_err)

		project_designs := load_designs(project_id)
		pointer := find_design(project_designs, arrow.from_frame)
		if pointer != nil && pointer.kind == "pointer" {
			if err = cli_delete_frame(pointer.id); err != "" {
				return err
			}
		}
	}

	return ""
}

arrow_line :: proc(arrow: db.Arrow) -> string {
	builder := strings.builder_make()

	from := fmt.tprintf("%d", arrow.from_frame)
	to := arrow.to_node
	if arrow.to_node == "" {
		to = fmt.tprintf("%d", arrow.to_frame)
	}
	fmt.sbprintf(&builder, "arrow %d %s -> %s", arrow.id, from, to)

	if arrow.label != "" {
		fmt.sbprintf(&builder, " %q", arrow.label)
	}
	fmt.sbprintf(&builder, " %s", arrow.color)
	if arrow.dashed {
		strings.write_string(&builder, " dashed")
	}
	if arrow.heads != "end" {
		fmt.sbprintf(&builder, " heads:%s", arrow.heads)
	}

	if arrow.from_side != "" || arrow.to_side != "" {
		from_side := arrow.from_side
		if from_side == "" do from_side = "auto"
		to_side := arrow.to_side
		if to_side == "" do to_side = "auto"
		fmt.sbprintf(&builder, " sides:%s/%s", from_side, to_side)
	}

	return strings.to_string(builder)
}

cli_arrows :: proc(args: Cli_Args) -> string {
	page, err := cli_need_id(args, 1, "arrows")
	if err != "" do return err

	if _, page_err := cli_page_project(page); page_err != "" {
		return page_err
	}

	arrows, _ := db.arrow_list(page)
	if len(arrows) == 0 do fmt.println("no arrows")
	for arrow in arrows {
		fmt.println(arrow_line(arrow))
	}

	return ""
}

View :: struct {
	source: ^Design,
	crop:   Maybe(Box),
	scale:  f64,
	name:   string,
}

make_view :: proc(board: ^Board, view: View) -> (^Design, string) {
	full_size, measured := board.size[view.source.id]
	if !measured {
		frame_size := design.frame_size(view.source.doc)
		full_size = {frame_size.w, frame_size.h}
	}
	if full_size[0] <= 0 || full_size[1] <= 0 {
		return nil, fmt.aprintf(
			"frame %d has no fixed size to show; give it a width and height",
			view.source.id,
		)
	}

	crop := view.crop.? or_else Box{0, 0, full_size[0], full_size[1]}
	scale: f64 = 1
	if view.scale > 0 do scale = view.scale
	width := math.round(crop[2] * scale)
	height := math.round(crop[3] * scale)

	view_name := unique_name(board, view.name)
	frame, err := new_board_frame(board, view_name, "design")
	if err != "" do return nil, err

	styles := parse_styles("overflow: hidden; position: relative")
	styles["width"] = fmt.aprintf("%dpx", int(width))
	styles["height"] = fmt.aprintf("%dpx", int(height))
	styled, style_result, style_err := design.update_styles(frame.doc, {frame.doc.root.id}, styles)
	if style_err == "" {
		style_err = design.rejected(style_result.warnings[:])
	}
	if style_err != "" do return nil, style_err

	tag := design.component_tag(view.source.name)
	left := design.css_format_float(-crop[0] * scale)
	top := design.css_format_float(-crop[1] * scale)
	scale_style := ""
	if scale != 1 {
		scale_style = fmt.aprintf(
			"; transform: scale(%s); transform-origin: 0 0",
			design.css_format_float(scale),
		)
	}
	instance_html := fmt.aprintf(
		`<%s of="%d-0" style="position: absolute; left: %spx; top: %spx%s"/>`,
		tag,
		view.source.id,
		left,
		top,
		scale_style,
	)

	into := design.Into {
		parent_id = styled.root.id,
	}
	written, insert_result, insert_err := design.insert_html(
		styled,
		into,
		instance_html,
		&board.designs.library,
	)
	if insert_err == "" {
		insert_err = design.rejected(insert_result.warnings[:])
	}
	if insert_err != "" do return nil, insert_err

	frame.doc = written
	frame.edited = true
	board.size[frame.id] = {width, height}

	return frame, ""
}

unique_name :: proc(board: ^Board, name: string) -> string {
	taken :: proc(board: ^Board, name: string) -> bool {
		key := design.component_key(name, context.temp_allocator)
		for frame in board.designs.frames {
			if !is_design(frame) do continue

			if design.component_key(frame.name, context.temp_allocator) == key {
				return true
			}
		}
		return false
	}

	if !taken(board, name) do return name

	candidate := fmt.aprintf("%s · view", name)
	for i := 2; taken(board, candidate); i += 1 {
		candidate = fmt.aprintf("%s · view %d", name, i)
	}

	return candidate
}

view_source :: proc(board: ^Board, text: string) -> (^Design, string) {
	id, ok := strconv.parse_i64(text)
	if !ok do return nil, fmt.aprintf("%q is not a frame id", text)

	source := find_design(board.designs, id)
	if source == nil || !is_design(source) || !read_design(board.designs, source) {
		return nil, fmt.aprintf("frame %d isn't a design in this project", id)
	}

	return source, ""
}

cli_crop :: proc(args: Cli_Args) -> (Maybe(Box), f64, string) {
	scale := 1.0
	scale_flag, scale_err := cli_num(args, "scale")
	if scale_err != "" do return nil, 0, scale_err

	scale_value := scale_flag.? or_else 0
	if scale_value > 0 do scale = scale_value

	crop_flag, given := args.flags["crop"]
	if !given do return nil, scale, ""

	parts := strings.split(crop_flag, ",")
	crop: Box
	if len(parts) != 4 do return nil, 0, "-crop takes X,Y,W,H in the frame's px"

	for part, i in parts {
		number, ok := strconv.parse_f64(strings.trim_space(part))
		if !ok || math.is_nan(number) || math.is_inf(number) {
			return nil, 0, fmt.aprintf("-crop %q: X,Y,W,H in the frame's px", crop_flag)
		}

		crop[i] = number
	}

	if crop[2] <= 0 || crop[3] <= 0 {
		return nil, 0, "-crop's width and height must be more than 0"
	}

	return crop, scale, ""
}

view_line :: proc(frame: ^Design, board: ^Board) {
	size := board.size[frame.id]
	frame_x := design.css_format_float(frame.x)
	frame_y := design.css_format_float(frame.y)
	fmt.printf(
		"frame %d %q, %dx%d at %s,%s\n",
		frame.id,
		frame.name,
		int(size[0]),
		int(size[1]),
		frame_x,
		frame_y,
	)
}

cli_new_view :: proc(args: Cli_Args) -> string {
	page, err := cli_need_id(args, 2, "new-view")
	if err != "" do return err

	board, board_err := board_open(page)
	if board_err != "" do return board_err

	views := make([dynamic]View)
	for source_id in strings.split(args.positional[1], ",") {
		if source_id == "" do continue

		source, source_err := view_source(&board, source_id)
		if source_err != "" do return source_err

		append(&views, View{source = source})
	}

	if len(views) == 0 do return "name what to show: frame ids split by commas"

	names: []string
	if names_flag := args.flags["name"]; names_flag != "" {
		names = strings.split(names_flag, "|")
		if len(names) != len(views) {
			return fmt.aprintf(
				"-name has %d names for %d views: one each, split by |",
				len(names),
				len(views),
			)
		}
	}

	crop, scale, crop_err := cli_crop(args)
	if crop_err != "" do return crop_err

	placement, placement_err := cli_placement(args)
	if placement_err != "" do return placement_err

	if err = placement_check(board.designs, page, placement); err != "" {
		return err
	}

	made := make([dynamic]^Design)
	for &view, i in views {
		view.crop = crop
		view.scale = scale
		if names != nil {
			view.name = strings.trim_space(names[i])
		} else {
			view.name = view.source.name
		}

		frame, frame_err := make_view(&board, view)
		if frame_err != "" do return frame_err

		if i == 0 {
			if placement_given(placement) {
				if err = place(&board, frame, placement); err != "" {
					return err
				}
			}
		} else {
			next := Placement {
				anchor = made[i - 1].id,
				side   = "right-of",
			}
			if err = place(&board, frame, next); err != "" {
				return err
			}
		}

		append(&made, frame)
	}

	if err = board_save(&board); err != "" {
		return err
	}

	if caption_text := args.flags["caption"]; caption_text != "" {
		first_box := box_of(&board, made[0])
		last_box := box_of(&board, made[len(made) - 1])
		caption_w := last_box[0] + last_box[2] - first_box[0]
		if _, err = set_caption(&board, made[0], caption_text, caption_w); err != "" {
			return err
		}
	}

	for frame in made {
		view_line(frame, &board)
	}

	return ""
}

BOARD_SHOT_W :: 1600
BOARD_SHOT_H :: 1000

cli_board :: proc(args: Cli_Args) -> string {
	page, err := cli_need_id(args, 1, "board")
	if err != "" do return err

	if _, page_err := cli_page_project(page); page_err != "" {
		return page_err
	}

	out_path := args.flags["o"]
	if out_path == "" {
		temp_dir, _ := os.temp_directory(context.allocator)
		temp_dir = strings.trim_right(temp_dir, "/")
		out_path = fmt.aprintf("%s/designobo-board-%d.png", temp_dir, page)
	}
	absolute_path, absolute_err := os.get_absolute_path(out_path, context.allocator)
	if absolute_err == nil do out_path = absolute_path

	width := BOARD_SHOT_W
	height := BOARD_SHOT_H
	if size_flag, ok := args.flags["size"]; ok {
		parts := strings.split(size_flag, "x")
		if len(parts) == 2 {
			width, _ = strconv.parse_int(parts[0])
			height, _ = strconv.parse_int(parts[1])
		}
	}

	only := args.flags["only"]
	if only != "" {
		if _, ids_err := cli_ids(only); ids_err != "" {
			return ids_err
		}
	}

	designs := load_designs(project_of_page(page))
	if err = page_open(designs, page, only, width, height); err != "" {
		return err
	}

	pixels, pixels_w, pixels_h := page_picture()
	if pixels == nil do return "can't draw the page"
	if !save_png(out_path, pixels, pixels_w, pixels_h) {
		return fmt.aprintf("can't save %s", out_path)
	}

	fmt.println(out_path)
	picture := picture_image(pixels, pixels_w, pixels_h)
	rects := board_rects(only)
	alike := look_alikes(&picture, rects)
	report := strings.clone(board_issues(only))
	duplicates, duplicates_err := duplicate_issues(designs, rects, alike)
	if duplicates_err != "" do return duplicates_err

	if len(duplicates) > 0 {
		report, _ = strings.replace_all(report, "no issues\n", "")
	}
	fmt.print(report)
	for duplicate in duplicates {
		fmt.printf("issue: %s\n", duplicate)
	}
	fmt.println(board_link(page))

	return ""
}

board_link :: proc(page: i64) -> string {
	project_id := project_of_page(page)
	frame_ids := make([dynamic]string)
	project_designs := load_designs(project_id)
	for frame in project_designs.frames {
		if frame.page == page && frame.parent == 0 {
			append(&frame_ids, fmt.aprintf("%d", frame.id))
		}
	}

	joined_ids := strings.join(frame_ids[:], ",")
	return fmt.aprintf(
		"share: [Open in Designobo](https://designobo.com/open/projects/%d?frames=%s)",
		project_id,
		joined_ids,
	)
}

POINTER_GAP :: 160.0
POINTER_W :: 720.0
POINTER_CLEARANCE :: 40.0
POINTER_MAX_TRIES :: 200

cli_point :: proc(args: Cli_Args) -> string {
	if err := cli_need(args, 2, "point"); err != "" {
		return err
	}

	frame_id, node, err := cli_end(args.positional[0])
	if err != "" do return err
	if node == "" do return "point at a layer: FRAME-LAYER, as tree prints it"

	text, text_err := cli_text_arg(args, 1)
	if text_err != "" do return text_err

	side := args.flags["side"]
	if side == "" {
		side = "right"
	}
	if side != "right" && side != "left" {
		return fmt.aprintf("-side %q: right or left", side)
	}

	gap := POINTER_GAP
	width_flag, width_err := cli_num(args, "w")
	if width_err != "" do return width_err

	width := width_flag.? or_else POINTER_W

	_, page, db_err := db.frame_place(frame_id)
	if db_err != nil do return cli_missing(db_err, "no frame %d", frame_id)

	board, board_err := board_open(page)
	if board_err != "" do return board_err

	target := find_design(board.designs, frame_id)
	if target == nil || !is_design(target) {
		return fmt.aprintf("frame %d isn't a design", frame_id)
	}

	node = view_layer(target, node)
	if !strings.contains(node, "/") && design.find_node(target.doc.root, node) == nil {
		return fmt.aprintf(
			"frame %d has no layer %s (tree %d lists them)",
			frame_id,
			node,
			frame_id,
		)
	}

	pointer, pointer_err := new_board_frame(&board, "Pointer", "pointer", target.id)
	if pointer_err != "" {
		return pointer_err
	}
	if err = fill_note(&board, pointer, text, width); err != "" {
		return err
	}
	if err = board_save(&board); err != "" {
		return err
	}

	pointer_side := "right"
	if side == "right" do pointer_side = "left"
	arrow := db.Arrow {
		page       = page,
		from_frame = pointer.id,
		from_side  = pointer_side,
		to_frame   = target.id,
		to_node    = node,
		to_side    = side,
		color      = "ink",
		heads      = "dot",
	}
	if _, db_err := db.arrow_insert(arrow); db_err != nil do return cli_db_error(db_err)

	board.want_nodes = true
	if err = board_measure(&board); err != "" {
		return err
	}

	target_box := box_of(&board, target)
	node_box, shown := board.nodes[node]
	if !shown {
		return fmt.aprintf(
			"frame %d has no layer %s on show (tree %d lists them)",
			frame_id,
			node,
			frame_id,
		)
	}

	pointer_size := board.size[pointer.id]
	x := target_box[0] - gap - pointer_size[0]
	if side == "right" {
		x = target_box[0] + target_box[2] + gap
	}
	y := node_box[1] + node_box[3] / 2 - pointer_size[1] / 2

	home := section_of(&board, target)
	for _ in 0 ..< POINTER_MAX_TRIES {
		hit: ^Design
		for other in board_frames(&board) {
			is_home := home != nil && other.id == home.id
			if other.id == pointer.id || other.id == target.id || is_home {
				continue
			}

			other_box := box_of(&board, other)
			if is_section(other) && boxes_hit(target_box, other_box) {
				continue
			}

			pointer_box := Box{x, y, pointer_size[0], pointer_size[1]}
			if boxes_hit(pointer_box, other_box, POINTER_CLEARANCE) {
				hit = other
				break
			}
		}

		if hit == nil do break

		owner := hit
		if is_note(hit) {
			parent := find_design(board.designs, hit.parent)
			if parent != nil && !is_section(parent) {
				owner = parent
			}
		}

		if side == "right" && owner != target && !is_section(owner) {
			owner_group := group_of(&board, owner)
			if owner_group[0] >= target_box[0] + target_box[2] {
				owner_before := box_of(&board, owner)
				shift := x + pointer_size[0] + 240 - owner_group[0]
				move_to(&board, owner, owner.x + shift, owner.y)
				make_room(&board, owner, owner_before)
				continue
			}
		}

		hit_box := box_of(&board, hit)
		y = hit_box[1] + hit_box[3] + POINTER_CLEARANCE
	}

	move_to(&board, pointer, x, y)
	if home != nil {
		if err = fit_section(&board, home); err != "" {
			return err
		}
	}
	if err = board_save(&board); err != "" {
		return err
	}

	pointer_x := design.css_format_float(pointer.x)
	pointer_y := design.css_format_float(pointer.y)
	fmt.printf("pointer %d on %s at %s,%s\n", pointer.id, node, pointer_x, pointer_y)

	return ""
}

cli_fit :: proc(args: Cli_Args) -> string {
	if err := cli_need(args, 1, "fit"); err != "" {
		return err
	}

	ids, err := cli_ids(args.positional[0])
	if err != "" do return err

	_, page, db_err := db.frame_place(ids[0])
	if db_err != nil {
		return cli_missing(db_err, "no frame %d", ids[0])
	}

	board, board_err := board_open(page)
	if board_err != "" do return board_err

	items, items_err := board_items(&board, ids)
	if items_err != "" do return items_err

	for item in items {
		if !is_design(item) {
			return fmt.aprintf(
				"frame %d isn't a design; notes and sections fit by themselves",
				item.id,
			)
		}
		if !read_design(board.designs, item) {
			return fmt.aprintf("frame %d can't be read as a design: %s", item.id, item.err)
		}

		fit_styles := parse_styles("height: fit-content")
		fitted, style_result, style_err := design.update_styles(
			item.doc,
			{item.doc.root.id},
			fit_styles,
		)
		if style_err == "" {
			style_err = design.rejected(style_result.warnings[:])
		}
		if style_err != "" do return style_err

		item.doc = fitted
		item.edited = true
		touch(&board, item)
	}

	if err = board_save(&board); err != "" {
		return err
	}
	if err = board_measure(&board); err != "" {
		return err
	}

	for item in items {
		height := math.round(board.size[item.id][1])
		if height <= 0 {
			return fmt.aprintf("frame %d measured empty", item.id)
		}

		height_styles := parse_styles(fmt.aprintf("height: %dpx", int(height)))
		fixed, style_result, style_err := design.update_styles(
			item.doc,
			{item.doc.root.id},
			height_styles,
		)
		if style_err == "" {
			style_err = design.rejected(style_result.warnings[:])
		}
		if style_err != "" do return style_err

		item.doc = fixed
		item.edited = true
		touch(&board, item)
		fmt.printf("frame %d %q is %dpx tall\n", item.id, item.name, int(height))
	}

	for item in items {
		own_section := section_of(&board, item)
		if own_section == nil do continue

		if err = board_save(&board); err != "" {
			return err
		}
		if err = board_measure(&board); err != "" {
			return err
		}
		if err = fit_section(&board, own_section); err != "" {
			return err
		}
	}

	return board_save(&board)
}

DISC_SIZE :: 160.0
DISC_GAP :: 40.0
DISC_RED :: "#e5484d"
DISC_MAX_TRIES :: 50
FINDINGS_W :: 1600.0

Finding :: struct {
	frame: i64,
	node:  string,
	words: string,
	text:  string,
	fix:   string,
}

cli_new_findings :: proc(args: Cli_Args) -> string {
	page, err := cli_need_id(args, 2, "new-findings")
	if err != "" do return err

	source_path := args.positional[1]
	data: []u8
	read_err: os.Error
	if source_path == "-" {
		data, read_err = os.read_entire_file(os.stdin, context.allocator)
	} else {
		data, read_err = os.read_entire_file(source_path, context.allocator)
	}
	if read_err != nil {
		return fmt.aprintf("can't read %s: %v", source_path, read_err)
	}

	findings := make([dynamic]Finding)
	for raw_line, i in strings.split_lines(string(data)) {
		line := strings.trim_space(raw_line)
		if line == "" || strings.has_prefix(line, "#") {
			continue
		}

		cells := strings.split(line, "|")
		for &cell in cells {
			cell = strings.trim_space(cell)
		}
		if len(cells) < 2 || cells[1] == "" {
			return fmt.aprintf("line %d: FRAME | what breaks | detail | fix", i + 1)
		}

		finding: Finding
		finding.frame, finding.node, err = cli_end(cells[0])
		if err != "" {
			return fmt.aprintf("line %d: %s", i + 1, err)
		}

		finding.words = cells[1]
		if len(cells) > 2 do finding.text = cells[2]
		if len(cells) > 3 do finding.fix = cells[3]
		append(&findings, finding)
	}

	if len(findings) == 0 {
		return "no findings: give lines like FRAME | what breaks | detail | fix"
	}

	placement, placement_err := cli_placement(args)
	if placement_err != "" do return placement_err

	board, board_err := board_open(page)
	if board_err != "" do return board_err

	if err := placement_check(board.designs, page, placement); err != "" {
		return err
	}

	for frame in board_frames(&board) {
		if frame.kind == "disc" || is_note(frame) && frame.name == "Findings" {
			if err := drop_frame(&board, frame); err != "" do return err
		}
	}

	discs := make([dynamic]^Design)
	for finding, i in findings {
		finding_number := i + 1
		frame := find_design(board.designs, finding.frame)
		if frame == nil || frame.page != page || !is_design(frame) {
			return fmt.aprintf(
				"finding %d: frame %d isn't a design on page %d",
				finding_number,
				finding.frame,
				page,
			)
		}

		findings[i].node = view_layer(frame, finding.node)
		resolved := findings[i]
		layer_missing :=
			resolved.node != "" &&
			!strings.contains(resolved.node, "/") &&
			design.find_node(frame.doc.root, resolved.node) == nil
		if layer_missing {
			return fmt.aprintf(
				"finding %d: frame %d has no layer %s (tree %d lists them)",
				finding_number,
				resolved.frame,
				resolved.node,
				resolved.frame,
			)
		}

		disc_name := fmt.aprintf("%d · %s", finding_number, resolved.words)
		disc, disc_err := new_board_frame(&board, disc_name, "disc", frame.id)
		if disc_err != "" do return disc_err

		html := fmt.aprintf(
			`<div data-name="Disc" style="display: flex; align-items: center; justify-content: center; width: %dpx; height: %dpx; border-radius: %dpx; background: %s"><p style="margin: 0; %s; font-weight: 700; color: #ffffff">%d</p></div>`,
			int(DISC_SIZE),
			int(DISC_SIZE),
			int(DISC_SIZE / 2),
			DISC_RED,
			TYPE_SUBHEADING,
			finding_number,
		)
		if err = fill_html(&board, disc, html, DISC_SIZE); err != "" {
			return err
		}

		append(&discs, disc)
		if resolved.node != "" {
			append(&board.want_keys, resolved.node)
		}
	}

	list_builder := strings.builder_make()
	strings.write_string(&list_builder, "^ Findings\n## Where it breaks\n")
	if answer := args.flags["answer"]; answer != "" {
		fmt.sbprintf(&list_builder, "= %s\n", answer)
	}
	for finding, i in findings {
		fmt.sbprintf(&list_builder, "---\n### %d %s\n", i + 1, finding.words)
		if finding.text != "" {
			fmt.sbprintf(&list_builder, "> %s\n", finding.text)
		}
		if finding.fix != "" {
			fmt.sbprintf(&list_builder, "- Fix: %s\n", finding.fix)
		}
	}
	if fix_first := args.flags["fix-first"]; fix_first != "" {
		fmt.sbprintf(&list_builder, "---\n^ Fix first\n+ %s\n", fix_first)
	}

	note, note_err := new_board_frame(&board, "Findings", "note")
	if note_err != "" do return note_err

	if err = fill_note(&board, note, strings.to_string(list_builder), FINDINGS_W); err != "" {
		return err
	}

	note.name = "Findings"

	if err = board_save(&board); err != "" {
		return err
	}
	if err = board_measure(&board); err != "" {
		return err
	}

	sections := make([dynamic]^Design)
	placed := make([dynamic]Box)
	for finding, i in findings {
		frame := find_design(board.designs, finding.frame)
		frame_box := box_of(&board, frame)
		half := DISC_SIZE / 2
		x := frame_box[0] + frame_box[2] - DISC_SIZE - DISC_GAP
		y := frame_box[1] + DISC_GAP
		if finding.node != "" {
			node_box, ok := board.nodes[finding.node]
			if !ok {
				return fmt.aprintf(
					"finding %d: frame %d has no layer %s on show (tree %d lists them)",
					i + 1,
					finding.frame,
					finding.node,
					finding.frame,
				)
			}
			x = node_box[0] + node_box[2] - half
			y = node_box[1] - half
		}

		for _ in 0 ..< DISC_MAX_TRIES {
			hit := false
			for placed_box in placed {
				disc_box := Box{x, y, DISC_SIZE, DISC_SIZE}
				if boxes_hit(disc_box, placed_box, DISC_GAP / 2) {
					y = placed_box[1] + placed_box[3] + DISC_GAP / 2
					hit = true
				}
			}
			if !hit do break
		}

		append(&placed, Box{x, y, DISC_SIZE, DISC_SIZE})
		move_to(&board, discs[i], x, y)

		own_section := section_of(&board, frame)
		if own_section != nil && !slice.contains(sections[:], own_section) {
			append(&sections, own_section)
		}
	}

	if placement_given(placement) {
		if err = place(&board, note, placement); err != "" {
			return err
		}
	} else {
		min_y := math.F64_MAX
		max_x := -math.F64_MAX
		for frame in board_frames(&board) {
			is_top_level := find_design(board.designs, frame.parent) == nil
			if frame.id == note.id || frame.kind == "title" || !is_top_level {
				continue
			}

			frame_box := box_of(&board, frame)
			min_y = min(min_y, frame_box[1])
			max_x = max(max_x, frame_box[0] + frame_box[2])
		}
		move_to(&board, note, max_x + NEW_FRAME_GAP, min_y)
	}

	for own_section in sections {
		if err = fit_section(&board, own_section); err != "" {
			return err
		}
	}
	if err = board_save(&board); err != "" {
		return err
	}

	note_x := design.css_format_float(note.x)
	note_y := design.css_format_float(note.y)
	fmt.printf("%d findings, list in note %d at %s,%s\n", len(findings), note.id, note_x, note_y)

	return ""
}
