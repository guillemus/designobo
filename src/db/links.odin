package db

import "core:strconv"
import "core:strings"
import "libs:dsql"

// frame_links says which frame links to which, as href="designobo:PROJECT:PAGE:FRAME" in its HTML;
// only frame_write adds to it. A link to a deleted frame keeps its row, so it shows as broken
// until its text changes or undo brings the frame back.

@(private = "file")
LINK_PREFIX :: "designobo:"

// link_targets lists the frames html links to, each once: of a link to several, the first.
link_targets :: proc(html: string, allocator := context.temp_allocator) -> []i64 {
	targets := make([dynamic]i64, allocator)

	rest := html
	outer: for {
		found := strings.index(rest, "href=")
		if found < 0 do break

		rest = strings.trim_left(rest[found + len("href="):], `"'`)
		if !strings.has_prefix(rest, LINK_PREFIX) do continue

		target := link_target(rest[len(LINK_PREFIX):]) or_continue
		for listed in targets {
			if listed == target do continue outer
		}
		append(&targets, target)
	}

	return targets[:]
}

// link_target reads FRAME off PROJECT:PAGE:FRAME, where the first two can be empty.
@(private = "file")
link_target :: proc(text: string) -> (i64, bool) {
	rest := text
	for _ in 0 ..< 2 {
		digits := digits_at(rest)
		if len(digits) == len(rest) || rest[len(digits)] != ':' {
			return 0, false
		}
		rest = rest[len(digits) + 1:]
	}

	return strconv.parse_i64_of_base(digits_at(rest), 10)
}

@(private = "file")
digits_at :: proc(text: string) -> string {
	count := 0
	for count < len(text) && text[count] >= '0' && text[count] <= '9' {
		count += 1
	}

	return text[:count]
}

// frame_set_links makes frame link to what html links to, and nothing else.
@(private)
frame_set_links :: proc(frame: i64, html: string) -> Error {
	insert :: `
		INSERT INTO frame_links (frame, target)
		VALUES (?, ?)`

	frame_drop_links(frame) or_return
	for target in link_targets(html) {
		dsql.exec(conn, insert, frame, target) or_return
	}

	return nil
}

@(private)
frame_drop_links :: proc(frame: i64) -> Error {
	query :: `
		DELETE FROM frame_links
		WHERE frame = ?`

	return dsql.exec(conn, query, frame)
}

@(private)
page_drop_links :: proc(page: i64) -> Error {
	query :: `
		DELETE FROM frame_links
		WHERE frame IN (SELECT id FROM frames WHERE page = ?)`

	return dsql.exec(conn, query, page)
}

// links_index records what every frame links to, for frames a script inserted.
links_index :: proc() -> Error {
	query :: `
		SELECT id, html
		FROM frames
		WHERE instr(html, 'designobo:') > 0`

	frames := make([dynamic]struct {
			id:   i64,
			html: string,
		}, context.temp_allocator)
	dsql.select(conn, &frames, query) or_return

	for frame in frames {
		frame_set_links(frame.id, frame.html) or_return
	}

	return nil
}

Frame_Linking :: struct {
	frame, page, project:          i64,
	name, page_name, project_name: string,
}

// frame_list_linking lists the frames that link to target, but for itself.
frame_list_linking :: proc(
	target: i64,
	allocator := context.allocator,
) -> (
	[dynamic]Frame_Linking,
	Error,
) {
	query :: `
		SELECT f.id AS frame, g.id AS page, p.id AS project, f.name AS name,
			g.name AS page_name,
			coalesce(nullif(p.name, ''), 'Untitled project') AS project_name
		FROM frame_links l
		JOIN frames f ON f.id = l.frame
		JOIN pages g ON g.id = f.page
		JOIN projects p ON p.id = g.project
		WHERE l.target = ? AND l.frame != l.target
		ORDER BY p.name, g.position, f.position, f.id`

	linking := make([dynamic]Frame_Linking, allocator)
	err := dsql.select(conn, &linking, query, target)
	return linking, err
}

Broken_Link :: struct {
	frame, target: i64,
}

// link_list_broken lists the links of page's frames to frames that are gone.
link_list_broken :: proc(
	page: i64,
	allocator := context.allocator,
) -> (
	[dynamic]Broken_Link,
	Error,
) {
	query :: `
		SELECT l.frame, l.target
		FROM frames f
		JOIN frame_links l ON l.frame = f.id
		WHERE f.page = ? AND NOT EXISTS (SELECT 1 FROM frames t WHERE t.id = l.target)`

	broken := make([dynamic]Broken_Link, allocator)
	err := dsql.select(conn, &broken, query, page)
	return broken, err
}
