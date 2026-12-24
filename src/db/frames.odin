package db

import "core:strings"
import "libs:dsql"

Frame :: struct {
	id, page:      i64,
	name:          string,
	x, y:          f64,
	position, rev: i64,
	next_id:       int,
	kind:          string,
	parent:        i64,
}

frame_list :: proc(project: i64, allocator := context.allocator) -> ([dynamic]Frame, Error) {
	query :: `
		SELECT f.id, f.page, f.name, f.x, f.y, f.position, f.rev, f.next_id, f.kind,
			coalesce(f.parent, 0) AS parent
		FROM frames f
		JOIN pages g ON g.id = f.page
		WHERE g.project = ?
		ORDER BY g.position, f.position, f.id`

	frames := make([dynamic]Frame, allocator)
	err := dsql.select(conn, &frames, query, project)
	return frames, err
}

// frame_list_placing lists the frames of project whose stored HTML holds text, such as of="12-0".
frame_list_placing :: proc(
	project: i64,
	text: string,
	allocator := context.allocator,
) -> (
	[dynamic]i64,
	Error,
) {
	query :: `
		SELECT f.id
		FROM frames f
		JOIN pages g ON g.id = f.page
		WHERE g.project = ? AND instr(f.html, ?) > 0`

	ids := make([dynamic]i64, allocator)
	err := dsql.select(conn, &ids, query, project, text)
	return ids, err
}

// frame_each_html calls visit with the id and stored HTML of each frame of project that holds
// text, the HTML only valid during the call: one pass over the project, however much it holds.
frame_each_html :: proc(
	project: i64,
	text: string,
	data: rawptr,
	visit: proc(data: rawptr, id: i64, html: string),
) -> Error {
	query :: `
		SELECT f.id, f.html
		FROM frames f
		JOIN pages g ON g.id = f.page
		WHERE g.project = ? AND instr(f.html, ?) > 0`

	rows := dsql.rows_open(conn, query, project, text) or_return
	defer dsql.rows_close(&rows)

	frame: struct {
		id:   i64,
		html: string,
	}
	for dsql.rows_next(&rows) {
		dsql.rows_scan(&rows, &frame) or_break
		visit(data, frame.id, frame.html)
	}

	return rows.err
}

frame_html :: proc(id: i64, allocator := context.allocator) -> (string, Error) {
	query :: `
		SELECT html
		FROM frames
		WHERE id = ?`

	html: string
	err := dsql.get(conn, &html, query, id, allocator = allocator)
	return html, err
}

Frame_Stored :: struct {
	html:    string,
	next_id: int,
	rev:     i64,
	name:    string,
}

frame_stored :: proc(id: i64, allocator := context.allocator) -> (Frame_Stored, Error) {
	query :: `
		SELECT html, next_id, rev, name
		FROM frames
		WHERE id = ?`

	stored: Frame_Stored
	err := dsql.get(conn, &stored, query, id, allocator = allocator)
	return stored, err
}

// frame_head is the first max_bytes bytes of frame id's HTML, read without the rest.
frame_head :: proc(id: i64, max_bytes: int, allocator := context.allocator) -> (string, Error) {
	head, err := dsql.blob_read(conn, "frames", "html", id, max_bytes, allocator = allocator)
	return string(head), err
}

frame_place :: proc(id: i64) -> (project, page: i64, err: Error) {
	query :: `
		SELECT g.project, f.page
		FROM frames f
		JOIN pages g ON g.id = f.page
		WHERE f.id = ?`

	place: struct {
		project, page: i64,
	}
	dsql.get(conn, &place, query, id) or_return
	return place.project, place.page, nil
}

frame_insert :: proc(
	page: i64,
	name: string,
	x, y: f64,
	kind := "design",
	parent: i64 = 0,
) -> (
	frame: Frame,
	err: Error,
) {
	query :: `
		INSERT INTO frames (page, name, x, y, position, html, next_id, updated_at, rev, kind, parent)
		VALUES (?, ?, ?, ?, (SELECT coalesce(max(position), -1) + 1 FROM frames WHERE page = ?), '', 1, ?, ?, ?, nullif(?, 0))
		RETURNING id, position`

	rev := next_rev() or_return
	inserted: struct {
		id, position: i64,
	}
	dsql.get(
		conn,
		&inserted,
		query,
		page,
		name,
		x,
		y,
		page,
		now_unix(),
		rev,
		kind,
		parent,
	) or_return

	frame = Frame {
		id       = inserted.id,
		page     = page,
		name     = name,
		x        = x,
		y        = y,
		position = inserted.position,
		rev      = rev,
		next_id  = 1,
		kind     = kind,
		parent   = parent,
	}
	return frame, nil
}

frame_write :: proc(frame: Frame, html: string) -> (rev: i64, err: Error) {
	same :: `
		SELECT rev
		FROM frames
		WHERE id = ? AND html = ? AND name = ? AND next_id = ? AND kind = ? AND coalesce(parent, 0) = ?`
	upsert :: `
		INSERT INTO frames (id, page, name, x, y, position, html, next_id, updated_at, rev, kind, parent)
		VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, nullif(?, 0))
		ON CONFLICT (id) DO UPDATE
		SET page = excluded.page, name = excluded.name, x = excluded.x, y = excluded.y,
			position = excluded.position, html = excluded.html, next_id = excluded.next_id,
			updated_at = excluded.updated_at, rev = excluded.rev, kind = excluded.kind,
			parent = excluded.parent`

	kind := "design"
	if frame.kind != "" do kind = frame.kind

	opened := begin_unless_open() or_return
	defer if err != nil && opened do rollback()

	same_err := dsql.get(
		conn,
		&rev,
		same,
		frame.id,
		html,
		frame.name,
		frame.next_id,
		kind,
		frame.parent,
	)
	if same_err == .No_Rows {
		rev = next_rev() or_return
	} else if same_err != nil {
		return 0, same_err
	}

	dsql.exec(
		conn,
		upsert,
		frame.id,
		frame.page,
		frame.name,
		frame.x,
		frame.y,
		frame.position,
		html,
		frame.next_id,
		now_unix(),
		rev,
		kind,
		frame.parent,
	) or_return
	frame_set_images(frame.id, html) or_return
	frame_set_links(frame.id, html) or_return
	frame_set_videos(frame.id, html) or_return

	if opened do commit() or_return
	return rev, nil
}

frame_rev :: proc(id: i64) -> (i64, Error) {
	query :: `
		SELECT rev
		FROM frames
		WHERE id = ?`

	rev: i64
	err := dsql.get(conn, &rev, query, id)
	return rev, err
}

frame_delete :: proc(id: i64) -> (err: Error) {
	query :: `
		DELETE FROM frames
		WHERE id = ?`

	opened := begin_unless_open() or_return
	defer if err != nil && opened do rollback()

	frame_drop_images(id) or_return
	frame_drop_links(id) or_return
	frame_drop_videos(id) or_return
	dsql.exec(conn, query, id) or_return

	if opened do commit() or_return
	return nil
}

// note_list_text gives the words of every note, lowercase, by frame.
note_list_text :: proc(allocator := context.allocator) -> (map[i64]string, Error) {
	query :: `
		SELECT id, html
		FROM frames
		WHERE id IN (SELECT id FROM frames WHERE kind = 'note')`

	texts := make(map[i64]string, allocator = allocator)
	rows, open_err := dsql.rows_open(conn, query)
	if open_err != nil do return texts, open_err
	defer dsql.rows_close(&rows)

	note: struct {
		id:   i64,
		html: string,
	}
	for dsql.rows_next(&rows) {
		dsql.rows_scan(&rows, &note) or_break
		texts[note.id] = html_words(note.html, allocator)
	}

	return texts, rows.err
}

// html_words is the text of html, lowercase, a space for each run of tags and white space.
html_words :: proc(html: string, allocator := context.allocator) -> string {
	words := make([]u8, len(html), context.temp_allocator)
	count := 0
	all_ascii := true
	in_tag := false
	quote: u8

	for i := 0; i < len(html); i += 1 {
		char := html[i]
		switch {
		case in_tag && quote != 0:
			if char == quote do quote = 0
			continue
		case in_tag && (char == '"' || char == '\''):
			quote = char
			continue
		case in_tag:
			in_tag = char != '>'
			continue
		case char == '<':
			in_tag = true
			// Formatting doesn't split a word.
			if is_inline_tag(strings.trim_prefix(html[i + 1:], "/")) do continue
			char = ' '
		case char == '&':
			entity, length := html_entity(html[i:])
			if length > 0 {
				char = entity
				i += length - 1
			}
		}

		blank := char == ' ' || char == '\n' || char == '\t' || char == '\r'
		if blank {
			if count == 0 || words[count - 1] == ' ' do continue
			char = ' '
		}
		if char >= 'A' && char <= 'Z' do char += 'a' - 'A'
		all_ascii &&= char < 0x80

		words[count] = char
		count += 1
	}

	text := strings.trim_space(string(words[:count]))
	if all_ascii do return strings.clone(text, allocator)

	return strings.to_lower(text, allocator)
}

// is_inline_tag reports whether a tag, from its name on, formats the text it is in.
@(private = "file")
is_inline_tag :: proc(tag: string) -> bool {
	INLINE_TAGS :: [?]string {
		"a",
		"b",
		"code",
		"del",
		"em",
		"i",
		"ins",
		"mark",
		"s",
		"small",
		"span",
		"strike",
		"strong",
		"sub",
		"sup",
		"u",
	}

	name_end := strings.index_any(tag, " \t\r\n/>")
	if name_end < 0 do return false

	for inline_tag in INLINE_TAGS {
		if strings.equal_fold(tag[:name_end], inline_tag) do return true
	}

	return false
}

@(private = "file")
html_entity :: proc(text: string) -> (char: u8, length: int) {
	entities := [?]struct {
		name: string,
		char: u8,
	} {
		{"&amp;", '&'},
		{"&lt;", '<'},
		{"&gt;", '>'},
		{"&quot;", '"'},
		{"&#34;", '"'},
		{"&#39;", '\''},
		{"&nbsp;", ' '},
	}
	for entity in entities {
		if strings.has_prefix(text, entity.name) do return entity.char, len(entity.name)
	}

	return 0, 0
}

Frame_Find :: struct {
	frame, page, project:          i64,
	name, page_name, project_name: string,
	kind:                          string,
	edited:                        i64,
	pages:                         int,
}

frame_find :: proc(allocator := context.allocator) -> ([dynamic]Frame_Find, Error) {
	query :: `
		SELECT f.id AS frame, f.name AS name, f.kind AS kind, g.id AS page, g.name AS page_name, p.id AS project,
			coalesce(nullif(p.name, ''), 'Untitled project') AS project_name,
			p.updated_at AS edited,
			(SELECT count(*) FROM pages h WHERE h.project = p.id) AS pages
		FROM frames f
		JOIN pages g ON g.id = f.page
		JOIN projects p ON p.id = g.project
		ORDER BY p.updated_at DESC, g.position, f.position, f.id`

	found := make([dynamic]Frame_Find, allocator)
	err := dsql.select(conn, &found, query)
	return found, err
}
