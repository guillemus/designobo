package db

import "core:fmt"
import "core:log"
import "libs:dsql"

@(private)
SCHEMA :: #load("schema.sql", string)

@(private, rodata)
migrations := [?]string {
	NO_CASCADES,
	VIEWS_APART,
	COVERS,
	BOARDS,
	NO_COMMENTS,
	NO_STATES,
	EDGE_ARROWS,
	THEMES,
	THEME_GUIDELINES,
	STARRED_FONTS,
	THEME_FAVORITES,
	RULES,
	DESCRIPTIONS,
	FRAME_IDS_KEPT,
	ARROW_IDS_KEPT,
	IMAGES_OWNED,
	PAGES_OPENED,
	FRAME_LINKS,
	VIDEOS,
}

@(private)
NO_CASCADES :: `
	CREATE TABLE projects_new (
		id INTEGER PRIMARY KEY,
		name TEXT NOT NULL,
		created_at INTEGER NOT NULL,
		updated_at INTEGER NOT NULL,
		page INTEGER NOT NULL
	);
	INSERT INTO projects_new (id, name, created_at, updated_at, page)
	SELECT id, name, created_at, updated_at, page
	FROM projects;
	DROP TABLE projects;
	ALTER TABLE projects_new RENAME TO projects;

	CREATE TABLE pages_new (
		id INTEGER PRIMARY KEY,
		project INTEGER NOT NULL REFERENCES projects(id),
		name TEXT NOT NULL,
		position INTEGER NOT NULL,
		cam_x REAL,
		cam_y REAL,
		zoom REAL
	);
	INSERT INTO pages_new (id, project, name, position, cam_x, cam_y, zoom)
	SELECT id, project, name, position, cam_x, cam_y, zoom
	FROM pages;
	DROP TABLE pages;
	ALTER TABLE pages_new RENAME TO pages;
	CREATE INDEX pages_project ON pages (project, position);

	CREATE TABLE frames_new (
		id INTEGER PRIMARY KEY,
		page INTEGER NOT NULL REFERENCES pages(id),
		name TEXT NOT NULL,
		x REAL NOT NULL,
		y REAL NOT NULL,
		position INTEGER NOT NULL,
		html TEXT NOT NULL,
		next_id INTEGER NOT NULL,
		updated_at INTEGER NOT NULL,
		rev INTEGER NOT NULL
	);
	INSERT INTO frames_new (id, page, name, x, y, position, html, next_id, updated_at, rev)
	SELECT id, page, name, x, y, position, html, next_id, updated_at, rev
	FROM frames;
	DROP TABLE frames;
	ALTER TABLE frames_new RENAME TO frames;
	CREATE INDEX frames_list ON frames (page, position, id, name, x, y, rev, next_id);

	CREATE TABLE states_new (
		frame INTEGER NOT NULL REFERENCES frames(id),
		name TEXT NOT NULL,
		position INTEGER NOT NULL,
		PRIMARY KEY (frame, name)
	);
	INSERT INTO states_new (frame, name, position)
	SELECT frame, name, position
	FROM states;
	DROP TABLE states;
	ALTER TABLE states_new RENAME TO states;

	CREATE TABLE state_changes_new (
		frame INTEGER NOT NULL,
		state TEXT NOT NULL,
		layer TEXT NOT NULL,
		kind TEXT NOT NULL,
		key TEXT NOT NULL,
		value TEXT NOT NULL,
		PRIMARY KEY (frame, state, layer, kind, key),
		FOREIGN KEY (frame, state) REFERENCES states(frame, name)
	);
	INSERT INTO state_changes_new (frame, state, layer, kind, key, value)
	SELECT frame, state, layer, kind, key, value
	FROM state_changes;
	DROP TABLE state_changes;
	ALTER TABLE state_changes_new RENAME TO state_changes;

	CREATE TABLE comments_new (
		id INTEGER PRIMARY KEY,
		project INTEGER NOT NULL REFERENCES projects(id),
		frame INTEGER NOT NULL,
		node TEXT NOT NULL,
		x REAL NOT NULL,
		y REAL NOT NULL,
		body TEXT NOT NULL,
		author TEXT NOT NULL,
		created_at INTEGER NOT NULL,
		resolved_at INTEGER,
		resolution TEXT NOT NULL
	);
	INSERT INTO comments_new (id, project, frame, node, x, y, body, author, created_at, resolved_at, resolution)
	SELECT id, project, frame, node, x, y, body, author, created_at, resolved_at, resolution
	FROM comments;
	DROP TABLE comments;
	ALTER TABLE comments_new RENAME TO comments;
	CREATE INDEX comments_project ON comments (project, created_at);

	CREATE TABLE favorites_new (
		project INTEGER PRIMARY KEY REFERENCES projects(id),
		position INTEGER NOT NULL
	);
	INSERT INTO favorites_new (project, position)
	SELECT project, position
	FROM favorites;
	DROP TABLE favorites;
	ALTER TABLE favorites_new RENAME TO favorites;`

@(private)
VIEWS_APART :: `DROP TABLE frame_views`

@(private)
COVERS :: `ALTER TABLE projects ADD COLUMN cover_frame INTEGER`

@(private)
BOARDS :: `
	ALTER TABLE frames ADD COLUMN kind TEXT NOT NULL DEFAULT 'design';
	ALTER TABLE frames ADD COLUMN parent INTEGER;
	DROP INDEX frames_list;
	CREATE INDEX frames_list ON frames (page, position, id, name, x, y, rev, next_id, kind, parent);

	CREATE TABLE arrows (
		id INTEGER PRIMARY KEY,
		page INTEGER NOT NULL REFERENCES pages(id),
		from_frame INTEGER NOT NULL,
		from_node TEXT NOT NULL,
		from_side TEXT NOT NULL,
		to_frame INTEGER NOT NULL,
		to_node TEXT NOT NULL,
		to_side TEXT NOT NULL,
		label TEXT NOT NULL,
		color TEXT NOT NULL,
		dashed INTEGER NOT NULL,
		heads TEXT NOT NULL
	);
	CREATE INDEX arrows_page ON arrows (page);`

@(private)
NO_COMMENTS :: `DROP TABLE comments`

@(private)
NO_STATES :: `
	DROP TABLE state_changes;
	DROP TABLE states;
`

@(private)
EDGE_ARROWS :: `
	UPDATE arrows
	SET color = CASE
		WHEN color = 'red' THEN 'red'
		WHEN color = 'gray' AND dashed = 1 THEN 'yellow'
		ELSE 'ink'
	END;
	ALTER TABLE arrows DROP COLUMN from_node;
`

@(private)
THEMES :: `
	CREATE TABLE themes (
		id INTEGER PRIMARY KEY,
		name TEXT NOT NULL,
		rev INTEGER NOT NULL,
		updated_at INTEGER NOT NULL
	);
	CREATE TABLE theme_vars (
		theme INTEGER NOT NULL REFERENCES themes(id),
		name TEXT NOT NULL,
		light TEXT NOT NULL,
		dark TEXT NOT NULL,
		PRIMARY KEY (theme, name)
	);
	ALTER TABLE projects ADD COLUMN theme INTEGER REFERENCES themes(id);
`

@(private)
THEME_GUIDELINES :: `
	ALTER TABLE themes ADD COLUMN guidelines TEXT NOT NULL DEFAULT '';
`

@(private)
STARRED_FONTS :: `
	CREATE TABLE starred_fonts (
		family TEXT PRIMARY KEY,
		position INTEGER NOT NULL
	);
`

@(private)
THEME_FAVORITES :: `
	CREATE TABLE theme_favorites (
		theme INTEGER PRIMARY KEY REFERENCES themes(id),
		position INTEGER NOT NULL
	);
`

@(private)
RULES :: `
	ALTER TABLE projects ADD COLUMN rules TEXT NOT NULL DEFAULT '';
	ALTER TABLE pages ADD COLUMN rules TEXT NOT NULL DEFAULT '';
`

@(private)
DESCRIPTIONS :: `
	ALTER TABLE projects ADD COLUMN description TEXT NOT NULL DEFAULT '';
	ALTER TABLE pages ADD COLUMN description TEXT NOT NULL DEFAULT '';
`

// Frame ids are never reused: a deleted frame's id would make the instances, arrows and undo
// that name it point at another frame.
@(private)
FRAME_IDS_KEPT :: `
	CREATE TABLE frames_new (
		id INTEGER PRIMARY KEY AUTOINCREMENT,
		page INTEGER NOT NULL REFERENCES pages(id),
		name TEXT NOT NULL,
		x REAL NOT NULL,
		y REAL NOT NULL,
		position INTEGER NOT NULL,
		html TEXT NOT NULL,
		next_id INTEGER NOT NULL,
		updated_at INTEGER NOT NULL,
		rev INTEGER NOT NULL,
		kind TEXT NOT NULL DEFAULT 'design',
		parent INTEGER
	);
	INSERT INTO frames_new (id, page, name, x, y, position, html, next_id, updated_at, rev, kind, parent)
	SELECT id, page, name, x, y, position, html, next_id, updated_at, rev, kind, parent
	FROM frames;
	DROP TABLE frames;
	ALTER TABLE frames_new RENAME TO frames;
	CREATE INDEX frames_list
		ON frames (page, position, id, name, x, y, rev, next_id, kind, parent);
`

// Arrow ids are never reused either: undo puts arrows back by id, over any that took it.
@(private)
ARROW_IDS_KEPT :: `
	CREATE TABLE arrows_new (
		id INTEGER PRIMARY KEY AUTOINCREMENT,
		page INTEGER NOT NULL REFERENCES pages(id),
		from_frame INTEGER NOT NULL,
		from_side TEXT NOT NULL,
		to_frame INTEGER NOT NULL,
		to_node TEXT NOT NULL,
		to_side TEXT NOT NULL,
		label TEXT NOT NULL,
		color TEXT NOT NULL,
		dashed INTEGER NOT NULL,
		heads TEXT NOT NULL
	);
	INSERT INTO arrows_new (id, page, from_frame, from_side, to_frame, to_node, to_side, label, color, dashed, heads)
	SELECT id, page, from_frame, from_side, to_frame, to_node, to_side, label, color, dashed, heads
	FROM arrows;
	DROP TABLE arrows;
	ALTER TABLE arrows_new RENAME TO arrows;
	CREATE INDEX arrows_page
		ON arrows (page);
`

// Images belong to the frames that use them. Web images are named by sha like the rest, which
// leaves image_urls nothing to do, and the images no frame uses go.
@(private)
IMAGES_OWNED :: `
	CREATE TABLE url_forms (
		n INTEGER PRIMARY KEY,
		old TEXT NOT NULL,
		new TEXT NOT NULL
	);
	INSERT INTO url_forms (old, new)
	SELECT DISTINCT opening || spelled || closing, opening || 'image:' || sha || closing
	FROM (
		SELECT url AS spelled, sha FROM image_urls
		UNION
		SELECT replace(url, '&', '&amp;'), sha FROM image_urls
	)
	JOIN (
		SELECT '="' AS opening, '"' AS closing
		UNION ALL SELECT 'url(&quot;', '&quot;'
		UNION ALL SELECT 'url(''', ''''
		UNION ALL SELECT 'url(', ')'
	);

	UPDATE counters
	SET value = value + 1
	WHERE name = 'rev';
	UPDATE frames
	SET rev = (SELECT value FROM counters WHERE name = 'rev'),
		html = (
			WITH RECURSIVE swapped (n, html) AS (
				SELECT 0, frames.html
				UNION ALL
				SELECT f.n, replace(s.html, f.old, f.new)
				FROM swapped s
				JOIN url_forms f ON f.n = s.n + 1
			)
			SELECT html
			FROM swapped
			ORDER BY n DESC
			LIMIT 1
		)
	WHERE instr(html, 'http') > 0
		AND EXISTS (SELECT 1 FROM url_forms WHERE instr(frames.html, old) > 0);
	DROP TABLE url_forms;
	DROP TABLE image_urls;

	CREATE TABLE frame_images (
		frame INTEGER NOT NULL REFERENCES frames(id),
		image TEXT NOT NULL REFERENCES images(sha),
		PRIMARY KEY (frame, image)
	) WITHOUT ROWID;
	CREATE INDEX frame_images_image
		ON frame_images (image);
	WITH RECURSIVE named (frame, rest) AS (
		SELECT id, substr(html, instr(html, 'image:') + 6)
		FROM frames
		WHERE instr(html, 'image:') > 0
		UNION ALL
		SELECT frame, substr(rest, instr(rest, 'image:') + 6)
		FROM named
		WHERE instr(rest, 'image:') > 0
	)
	INSERT OR IGNORE INTO frame_images (frame, image)
	SELECT n.frame, i.sha
	FROM named n
	JOIN images i ON i.sha = substr(n.rest, 1, 64);

	DELETE FROM images
	WHERE sha NOT IN (SELECT image FROM frame_images);
`

// When the user last opened each page, for ⌘K. Pages opened before this (they have a camera) start
// from their last edit.
@(private)
PAGES_OPENED :: `
	ALTER TABLE pages ADD COLUMN opened_at INTEGER;
	UPDATE pages
	SET opened_at = (SELECT max(updated_at) FROM frames WHERE page = pages.id)
	WHERE zoom IS NOT NULL;
`

// The rows of frames that already link to others: rest is what follows each href="designobo:, up to
// its frame, whose layer or further frames the cast drops.
@(private)
FRAME_LINKS :: `
	CREATE TABLE frame_links (
		frame INTEGER NOT NULL REFERENCES frames(id),
		target INTEGER NOT NULL,
		PRIMARY KEY (frame, target)
	) WITHOUT ROWID;
	CREATE INDEX frame_links_target
		ON frame_links (target);

	WITH RECURSIVE linking (frame, rest) AS (
		SELECT id, replace(html, 'href=''designobo:', 'href="designobo:')
		FROM frames
		WHERE instr(html, 'designobo:') > 0
		UNION ALL
		SELECT frame, substr(rest, instr(rest, 'href="designobo:') + 16)
		FROM linking
		WHERE instr(rest, 'href="designobo:') > 0
	),
	projects_cut (frame, project, rest) AS (
		SELECT frame, substr(rest, 1, instr(rest, ':') - 1), substr(rest, instr(rest, ':') + 1)
		FROM linking
		WHERE instr(rest, ':') > 0
	),
	pages_cut (frame, project, page, target) AS (
		SELECT frame, project, substr(rest, 1, instr(rest, ':') - 1),
			CAST(substr(rest, instr(rest, ':') + 1, 20) AS INTEGER)
		FROM projects_cut
		WHERE instr(rest, ':') > 0
	)
	INSERT OR IGNORE INTO frame_links (frame, target)
	SELECT frame, target
	FROM pages_cut
	WHERE target > 0 AND project NOT GLOB '*[^0-9]*' AND page NOT GLOB '*[^0-9]*';
`

@(private)
VIDEOS :: `
	CREATE TABLE videos (
		path TEXT PRIMARY KEY,
		bookmark BLOB NOT NULL,
		size INTEGER NOT NULL,
		modified INTEGER NOT NULL,
		still BLOB NOT NULL
	);

	CREATE TABLE frame_videos (
		frame INTEGER NOT NULL REFERENCES frames(id),
		path TEXT NOT NULL REFERENCES videos(path),
		PRIMARY KEY (frame, path)
	) WITHOUT ROWID;

	CREATE INDEX frame_videos_path
		ON frame_videos (path);
`

@(private)
steps: []string = migrations[:]

@(private)
schema_version :: proc() -> (int, Error) {
	version: int
	err := dsql.get(conn, &version, `PRAGMA user_version`)
	return version, err
}

@(private = "file")
MIGRATE_BUSY_TIMEOUT_MS :: 10_000

// Brings the database to the schema: makes an empty one, runs the steps an older one missed and
// refuses a newer one. Each step is a transaction of its own.
@(private)
migrate :: proc(file_path: string, busy_ms: int) -> Open_Error {
	version := schema_version() or_return
	empty := schema_empty() or_return
	if version == len(steps) && !empty do return nil

	dsql.busy_timeout_set(conn, MIGRATE_BUSY_TIMEOUT_MS)
	defer dsql.busy_timeout_set(conn, busy_ms)

	dsql.exec(conn, `PRAGMA foreign_keys = OFF`) or_return
	steps_err := migrate_steps(file_path)
	keys_err := dsql.exec(conn, `PRAGMA foreign_keys = ON`)

	if steps_err != nil do return steps_err

	return keys_err
}

@(private = "file")
migrate_steps :: proc(file_path: string) -> Open_Error {
	for {
		begin() or_return

		done, step_err := migrate_next(file_path)
		if step_err != nil {
			if dsql.transaction_active(conn) do rollback()

			return step_err
		}

		commit() or_return
		if done do return nil
	}
}

// Takes the database one step closer to the schema, in the open transaction: done once it's there.
@(private = "file")
migrate_next :: proc(file_path: string) -> (done: bool, err: Open_Error) {
	version := schema_version() or_return
	if version < 0 {
		log.errorf("%s is at version %d, which designobo never writes", file_path, version)
		return false, Schema_Error.Bad_Version
	}
	if version > len(steps) {
		log.errorf(
			"%s is at version %d, this build reads up to %d; update designobo",
			file_path,
			version,
			len(steps),
		)
		return false, Schema_Error.Too_New
	}

	empty := schema_empty() or_return
	if empty {
		if create_err := dsql.exec_script(conn, SCHEMA); create_err != nil {
			log.errorf("%s: can't create the database", file_path)
			return false, create_err
		}

		latest_version := fmt.tprintf("PRAGMA user_version = %d", len(steps))
		dsql.exec(conn, latest_version) or_return
		return true, nil
	}

	if version == len(steps) do return true, nil

	step_err := dsql.exec_script(conn, steps[version])
	if step_err == nil do step_err = keys_check()

	if step_err != nil {
		log.errorf(
			"%s: migration %d failed, the database is left at version %d",
			file_path,
			version + 1,
			version,
		)
		return false, step_err
	}

	next_version := fmt.tprintf("PRAGMA user_version = %d", version + 1)
	dsql.exec(conn, next_version) or_return
	return false, nil
}

@(private)
schema_empty :: proc() -> (bool, Error) {
	query :: `
		SELECT count(*)
		FROM sqlite_schema
		WHERE type = 'table'`

	table_count: int
	err := dsql.get(conn, &table_count, query)
	return table_count == 0, err
}

// .Foreign_Key when a row points at one that doesn't exist.
@(private)
keys_check :: proc() -> Error {
	query :: `
		SELECT count(*)
		FROM pragma_foreign_key_check`

	broken_rows: int
	dsql.get(conn, &broken_rows, query) or_return
	if broken_rows == 0 do return nil

	log.errorf("%d rows point at rows that don't exist", broken_rows)
	return .Foreign_Key
}
