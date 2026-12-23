package designobo

import "app:db"
import "app:design"
import "app:render"
import "core:fmt"
import "core:math"
import "core:strings"
import "libs:dui"

// Notes, the same whether written by hand or by an agent: a frame whose text is edited in place. Its
// lines are paragraphs, headings and list items (render's text_edit_newline), each a run of the
// text. What isn't text, such as an agent's table, is a layer between two of them.

// The colour is a grey as far from the default dark canvas as from white, over 4:1 on both.
NOTE_COLOR :: "#7b7d82"
NOTE_LINE_HEIGHT :: 1.5

// Read at 100% like a document.
HAND_NOTE_SIZE :: 20
HAND_NOTE_W :: 560

// Read on a board seen from afar: what agents write, and people who are zoomed out.
BOARD_NOTE_SIZE :: 56

@(private = "file")
BOARD_NOTE_ZOOM :: 0.5

// A new note's letters are at least this tall on screen, zooming in if need be.
@(private = "file")
MIN_TYPING_PX :: 9

NOTE_NAME :: "Note"

// note_new makes a note with its first line's middle at a point of the canvas. Text may be longer
// than one element holds; it's then split between lines. width 0 is the usual one.
note_new :: proc(at: [2]f64, text := "", width := 0.0) -> (^Design, string) {
	size := f64(HAND_NOTE_SIZE)
	usual_width := f64(HAND_NOTE_W)
	if render.state.camera.zoom < BOARD_NOTE_ZOOM {
		size = BOARD_NOTE_SIZE
		usual_width = NOTE_W
	}

	width := math.round(width)
	if width <= 0 do width = usual_width

	return note_new_at(at.x, at.y - size * NOTE_LINE_HEIGHT / 2, size, width, text)
}

// note_new_at makes a note with its top left at a point. title: the text is a heading.
note_new_at :: proc(x, y, size, width: f64, text: string, title := false) -> (^Design, string) {
	context.allocator = design_alloc()

	styles := parse_styles(NOTE_ROOT)
	styles["gap"] = "0px"
	styles["width"] = design.css_px(width)

	x := math.round(x)
	y := math.round(y)
	name := note_name(text)
	frame, err := new_design(app.designs, app.page, name, x, y, styles, kind = "note")
	if err != "" do return nil, err

	tx_made(frame.id)

	html := strings.builder_make()
	rest := text
	for {
		part := text_part(rest, design.MAX_TEXT_BYTES)
		rest = strings.trim_prefix(rest[len(part):], "\n")
		content := design.escape_text(part)
		if title {
			content = note_heading_html(content, 1, size)
		}
		note_text_html(&html, content, size)
		if rest == "" do break
	}

	into := design.Into {
		parent_id = frame.doc.root.id,
	}
	doc, _, insert_err := design.insert_html(
		frame.doc,
		into,
		strings.to_string(html),
		&app.designs.library,
	)
	if insert_err != "" {
		remove_design(frame.id)
		return nil, insert_err
	}

	edited(frame, doc, "")
	return frame, ""
}

// note_text_html writes a text of a note; content is its lines' HTML.
note_text_html :: proc(html: ^strings.Builder, content: string, size: f64) {
	fmt.sbprintf(
		html,
		`<p data-lists style="margin: 0; font: 400 %vpx/%v Inter; color: %s; white-space: pre-wrap; overflow-wrap: anywhere">%s</p>`,
		size,
		NOTE_LINE_HEIGHT,
		NOTE_COLOR,
		content,
	)
}

// note_heading_html is a line of a note as a heading, in a text of size.
note_heading_html :: proc(content: string, level: int, size: f64) -> string {
	return fmt.aprintf(
		`<span style="font-weight: %d; font-size: %vpx">%s</span>`,
		design.HEADING_WEIGHT,
		design.heading_size(level, size),
		content,
	)
}

// text_part is the start of text, up to a line's end if it's longer than max_bytes.
@(private = "file")
text_part :: proc(text: string, max_bytes: int) -> string {
	if len(text) <= max_bytes do return text

	if line_end := strings.last_index_byte(text[:max_bytes], '\n'); line_end > 0 {
		return text[:line_end]
	}

	return strings.truncate_to_rune(text[:max_bytes], '\uFFFD')
}

// note_write makes a note at a point of the canvas and starts writing in it. width 0 is the usual
// one.
note_write :: proc(screen_point: [2]f32, width := 0.0) {
	app.tool = .Move
	if app.designs == nil || app.page == 0 || shown_page_gone() {
		return
	}

	end_text_edit()
	text_session_begin()

	tx_begin()
	made, err := note_new(world_at(screen_point), width = width)
	made_id: i64
	if err == "" do made_id = made.id
	tx_commit()

	frame := find_design(app.designs, made_id)
	if frame == nil {
		if err != "" do toast(err)
		text_session_end()
		return
	}

	note_key := frame_key(made_id)
	text_id := strings.clone(design.base_of(frame.doc.root.children[0]).id, tick_alloc())
	adopt_into_sections({note_key})
	select_only(text_id)
	begin_text_edit(text_id, false)

	size := render.state.text_edit.base.font_size
	if size * render.state.camera.zoom < MIN_TYPING_PX {
		zoom_to_nodes({note_key}, HAND_NOTE_SIZE / size)
	}
}

// paste_note makes a note of the text pasted on the canvas.
paste_note :: proc(text: string) {
	cleaned := dui.clean_text(text, tick_alloc())
	if strings.trim_space(cleaned) == "" do return

	end_text_edit()
	at, _ := paste_point()

	tx_begin()
	made, err := note_new(at, strings.trim_right(cleaned, "\n"))
	made_id: i64
	if err == "" do made_id = made.id
	tx_commit()

	if err != "" {
		toast(err)
		return
	}

	adopt_into_sections({frame_key(made_id)})
	select_only(frame_key(made_id))
	prune_selection()
}

// note_name is what a note of text is called: its first line with words, without the marker of a
// list item.
note_name :: proc(text: string) -> string {
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		marker := design.line_marker(line)
		words := strings.trim_space(line[marker.length:])
		if words == "" do continue

		if len(words) <= NOTE_NAME_MAX do return words

		cut := NOTE_NAME_CUT
		for cut > 0 && words[cut] & 0xC0 == 0x80 {
			cut -= 1
		}
		return strings.concatenate({strings.trim_space(words[:cut]), "…"})
	}

	return NOTE_NAME
}

// note_rename names a note after its text when its name came from the text before.
note_rename :: proc(frame: ^Design, was: string) {
	if frame.kind != "note" || frame.name != note_name(was) do return

	name := note_name(note_text(frame))
	if name == frame.name do return

	frame.name = name
	names_gen += 1
}

note_text :: proc(frame: ^Design) -> string {
	lines := make([dynamic]string)
	for visited in design.all_nodes(frame.doc.root) {
		text := visited.node.(^design.Text) or_continue
		append(&lines, design.plain_text(text))
	}

	return strings.join(lines[:], "\n")
}

// note_only_text is the text of a note that holds nothing else, nil for other frames.
note_only_text :: proc(frame: ^Design) -> ^design.Text {
	if !is_note(frame) || len(frame.doc.root.children) != 1 do return nil

	text, _ := frame.doc.root.children[0].(^design.Text)
	return text
}

// note_emptied says whether text id, now empty, was all there was in a note.
note_emptied :: proc(frame: ^Design, id: string) -> bool {
	if frame.kind != "note" || len(frame.doc.root.children) != 1 do return false

	return design.base_of(frame.doc.root.children[0]).id == id
}

// --- Writing a text is one change of the canvas, however many times it was saved on the way.

@(private = "file")
SAVE_PAUSE_S :: 0.7

@(private = "file")
SAVE_AT_LEAST_S :: 10.0

Text_Session :: struct {
	// id marks the changes of the open edit, 0 when there is none (change_join).
	id:         u64,
	last_id:    u64,
	version:    u64, // of the text when it was last looked at
	changed_at: f64,
	dirty_from: f64,
	dirty:      bool,
}

text_session: Text_Session

text_session_begin :: proc() {
	if text_session.id != 0 do return

	last_id := text_session.last_id + 1
	text_session = {
		id      = last_id,
		last_id = last_id,
	}
}

text_session_end :: proc() {
	text_session.id = 0
}

// text_session_step saves the edited text once typing pauses.
text_session_step :: proc() {
	session := &text_session
	version := render.state.text_edit.version
	if session.version != version {
		session.version = version
		session.changed_at = clock.time
		if !session.dirty do session.dirty_from = clock.time
		session.dirty = true
	}
	if !session.dirty do return

	paused := clock.time - session.changed_at >= SAVE_PAUSE_S
	overdue := clock.time - session.dirty_from >= SAVE_AT_LEAST_S
	composing := render.state.text_edit.compose_from >= 0
	if composing || (!paused && !overdue) || gesture.kind != .None {
		wake_in(SAVE_PAUSE_S)
		return
	}

	session.dirty = false
	commit_text_edit()
}

// change_join makes change, just saved, and the one before it a single undo step when both are of
// the open text edit. A note made and left empty leaves no step.
change_join :: proc() {
	if text_session.id == 0 || len(app.undo) == 0 do return

	last := &app.undo[len(app.undo) - 1]
	last.session = text_session.id

	if len(app.undo) > 1 && app.undo[len(app.undo) - 2].session == text_session.id {
		joined := pop(&app.undo)
		earlier := pop(&app.undo)
		change_prepend(&joined, &earlier)
		change_free(&earlier)
		append(&app.undo, joined)
	}

	change := app.undo[len(app.undo) - 1]
	for snap in change.before {
		if snap.exists do return
	}
	for snap in change.after {
		if snap.exists do return
	}

	nothing := pop(&app.undo)
	change_free(&nothing)
}

// --- Links in the text agents give the CLI: [words](address), or [[412]] for a frame by its name.

Note_Link :: struct {
	before: string, // the text up to it
	label:  string,
	link:   string,
	frame:  i64, // it goes to, 0 for a web page
}

// note_link_next takes text up to its next link and that link off rest. Brackets that hold no
// address are words like any others.
note_link_next :: proc(rest: ^string) -> (Note_Link, bool) {
	text := rest^
	for start := 0; start < len(text); start += 1 {
		if text[start] != '[' do continue

		found, length := note_link_at(text[start:])
		if length == 0 do continue

		found.before = text[:start]
		rest^ = text[start + length:]
		return found, true
	}

	return {}, false
}

@(private = "file")
note_link_at :: proc(text: string) -> (Note_Link, int) {
	if strings.has_prefix(text, "[[") {
		end := strings.index(text, "]]")
		if end < 0 do return {}, 0

		inside := strings.trim_space(text[len("[["):end])
		reference := inside
		if !strings.has_prefix(inside, REFERENCE_PREFIX) {
			reference = strings.concatenate({REFERENCE_PREFIX, "::", inside})
		}

		frame := link_frame(reference)
		if frame == 0 do return {}, 0

		label := inside
		if stored, err := db.frame_stored(frame); err == nil do label = stored.name
		return {label = label, link = reference, frame = frame}, end + len("]]")
	}

	middle := strings.index(text, "](")
	if middle < 2 || strings.contains_any(text[1:middle], "[]") do return {}, 0

	address_from := middle + len("](")
	end := address_from
	for depth := 0; end < len(text); end += 1 {
		if text[end] == ')' && depth == 0 do break
		if text[end] == '(' do depth += 1
		if text[end] == ')' do depth -= 1
	}
	if end == len(text) do return {}, 0

	link, opens := link_target_of(text[address_from:end])
	if !opens do return {}, 0

	return {label = text[1:middle], link = link, frame = link_frame(link)}, end + 1
}

// note_inline is the HTML of a line of a note, with its links.
note_inline :: proc(text: string) -> string {
	builder := strings.builder_make()
	rest := text
	for found in note_link_next(&rest) {
		link := found.link
		if found.frame != 0 {
			project, page, err := db.frame_place(found.frame)
			if err == nil do link = frame_link(project, page, found.frame)
		}

		design.html_escape(&builder, found.before)
		fmt.sbprintf(
			&builder,
			`<a href="%s" style="%s">%s</a>`,
			design.escape_attr(link),
			design.LINK_CSS,
			html_escape(found.label),
		)
	}
	design.html_escape(&builder, rest)

	return strings.to_string(builder)
}

// note_words is a line of a note with only the words of its links.
note_words :: proc(text: string) -> string {
	builder := strings.builder_make()
	rest := text
	for found in note_link_next(&rest) {
		strings.write_string(&builder, found.before)
		strings.write_string(&builder, found.label)
	}
	strings.write_string(&builder, rest)

	return strings.to_string(builder)
}

// note_links_check says which frame a note links to isn't there, if any.
note_links_check :: proc(text: string) -> string {
	rest := text
	for found in note_link_next(&rest) {
		if found.frame == 0 do continue

		_, _, err := db.frame_place(found.frame)
		if err != nil do return cli_missing(err, "no frame %d to link to", found.frame)
	}

	return ""
}
