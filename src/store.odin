package designobo

import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

// The library: one SQLite file holding every project, page, frame document and image, so a
// copy of the file is a copy of everything. Frames store the document the renderer draws.

db: ^Sqlite

SCHEMA :: `
PRAGMA journal_mode = WAL;
PRAGMA foreign_keys = ON;
CREATE TABLE IF NOT EXISTS projects (
	id         INTEGER PRIMARY KEY,
	name       TEXT NOT NULL,
	created_at INTEGER NOT NULL,
	updated_at INTEGER NOT NULL,
	page       INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE IF NOT EXISTS pages (
	id       INTEGER PRIMARY KEY,
	project  INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
	name     TEXT NOT NULL,
	position INTEGER NOT NULL,
	cam_x    REAL,
	cam_y    REAL,
	zoom     REAL
);
CREATE INDEX IF NOT EXISTS pages_project ON pages(project, position);
CREATE TABLE IF NOT EXISTS frames (
	id         INTEGER PRIMARY KEY,
	page       INTEGER NOT NULL REFERENCES pages(id) ON DELETE CASCADE,
	name       TEXT NOT NULL,
	x          REAL NOT NULL,
	y          REAL NOT NULL,
	position   INTEGER NOT NULL,
	doc        TEXT NOT NULL,
	updated_at INTEGER NOT NULL,
	-- The design document doc was drawn from, when they differ (frames placing components, or
	-- with hidden layers): the CLI edits it. Editing doc here flattens the frame.
	source     TEXT
);
CREATE INDEX IF NOT EXISTS frames_page ON frames(page, position);
CREATE TABLE IF NOT EXISTS images (
	sha   TEXT PRIMARY KEY,
	bytes BLOB NOT NULL
);
CREATE TABLE IF NOT EXISTS image_urls (
	url TEXT PRIMARY KEY,
	sha TEXT NOT NULL REFERENCES images(sha)
);
CREATE TABLE IF NOT EXISTS prefs (key TEXT PRIMARY KEY, value TEXT);
-- A frame's other looks, as the canvas draws them: states named like the web app's (hover,
-- variant=destructive). No foreign key, so undoing a frame's delete brings its states back.
CREATE TABLE IF NOT EXISTS frame_states (
	frame    INTEGER NOT NULL,
	name     TEXT NOT NULL,
	position INTEGER NOT NULL,
	doc      TEXT NOT NULL,
	PRIMARY KEY (frame, name)
);
-- Comments pinned to frames for the agent: x, y from the frame's top left, node the layer under
-- the pin. Like states they outlive a deleted frame, for undo.
CREATE TABLE IF NOT EXISTS comments (
	id          INTEGER PRIMARY KEY,
	project     INTEGER NOT NULL REFERENCES projects(id) ON DELETE CASCADE,
	frame       INTEGER NOT NULL,
	node        TEXT NOT NULL DEFAULT '',
	x           REAL NOT NULL,
	y           REAL NOT NULL,
	body        TEXT NOT NULL,
	author      TEXT NOT NULL DEFAULT 'you',
	created_at  INTEGER NOT NULL,
	resolved_at INTEGER,
	resolution  TEXT NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS comments_project ON comments(project, created_at);
-- Starred projects, shown first on the projects page in the order dragged into.
CREATE TABLE IF NOT EXISTS favorites (
	project  INTEGER PRIMARY KEY REFERENCES projects(id) ON DELETE CASCADE,
	position INTEGER NOT NULL
);
`

// $DESIGNOBO_DB, or the library in Application Support. ":memory:" keeps nothing.
db_path :: proc() -> string {
	if p := os.get_env("DESIGNOBO_DB", context.temp_allocator); p != "" do return p
	home := os.get_env("HOME", context.temp_allocator)
	return fmt.tprintf("%s/Library/Application Support/Designobo/library.db", home)
}

db_open :: proc() -> bool {
	path := db_path()
	if path != ":memory:" {
		if dir, _ := os.split_path(path); dir != "" do _ = os.make_directory_all(dir)
	}
	if sqlite3_open(strings.clone_to_cstring(path, context.temp_allocator), &db) != SQLITE_OK {
		fmt.eprintln("designobo: can't open", path, sqlite3_errmsg(db))
		return false
	}
	db_exec(SCHEMA)
	s := db_prepare(`SELECT count(*) FROM pragma_table_info('frames') WHERE name = 'source'`)
	has := sqlite3_step(s) == SQLITE_ROW && col_int(s, 0) > 0
	sqlite3_finalize(s)
	if !has do db_exec(`ALTER TABLE frames ADD COLUMN source TEXT`)
	return true
}

// Changes when another connection commits to the library.
db_data_version :: proc() -> i64 {
	s := db_prepare(`PRAGMA data_version`)
	defer sqlite3_finalize(s)
	return sqlite3_step(s) == SQLITE_ROW ? col_int(s, 0) : 0
}

db_close :: proc() {
	if db != nil do sqlite3_close(db)
	db = nil
}

now_unix :: proc() -> i64 {
	return time.time_to_unix(time.now())
}

Blob :: distinct []u8

db_prepare :: proc(sql: string, args: ..any) -> ^Stmt {
	s: ^Stmt
	if sqlite3_prepare_v2(db, raw_data(sql), c.int(len(sql)), &s, nil) != SQLITE_OK {
		fmt.eprintfln("designobo: sql %q: %s", sql, sqlite3_errmsg(db))
		return nil
	}
	for a, i in args {
		k := c.int(i + 1)
		switch v in a {
		case string:
			sqlite3_bind_text(s, k, raw_data(v), c.int(len(v)), SQLITE_TRANSIENT)
		case Blob:
			sqlite3_bind_blob(s, k, raw_data(v), c.int(len(v)), SQLITE_TRANSIENT)
		case int:
			sqlite3_bind_int64(s, k, i64(v))
		case i64:
			sqlite3_bind_int64(s, k, v)
		case f64:
			sqlite3_bind_double(s, k, v)
		case f32:
			sqlite3_bind_double(s, k, f64(v))
		case bool:
			sqlite3_bind_int64(s, k, v ? 1 : 0)
		case nil:
			sqlite3_bind_null(s, k)
		case:
			fmt.panicf("db_prepare: can't bind %v", a.id)
		}
	}
	return s
}

// Runs one statement (or, without args, a script of them).
db_exec :: proc(sql: string, args: ..any) {
	if len(args) == 0 && strings.count(sql, ";") > 1 {
		err: cstring
		if sqlite3_exec(db, strings.clone_to_cstring(sql, context.temp_allocator), nil, nil, &err) != SQLITE_OK {
			fmt.eprintln("designobo: sql:", err)
		}
		return
	}
	s := db_prepare(sql, ..args)
	if s == nil do return
	if r := sqlite3_step(s); r != SQLITE_DONE && r != SQLITE_ROW {
		fmt.eprintfln("designobo: sql %q: %s", sql, sqlite3_errmsg(db))
	}
	sqlite3_finalize(s)
}

db_insert :: proc(sql: string, args: ..any) -> i64 {
	db_exec(sql, ..args)
	return sqlite3_last_insert_rowid(db)
}

col_text :: proc(s: ^Stmt, i: int, allocator := context.allocator) -> string {
	p := sqlite3_column_text(s, c.int(i))
	n := sqlite3_column_bytes(s, c.int(i))
	if p == nil do return ""
	return strings.clone(string(p[:n]), allocator)
}

col_blob :: proc(s: ^Stmt, i: int, allocator := context.allocator) -> []u8 {
	p := ([^]u8)(sqlite3_column_blob(s, c.int(i)))
	n := sqlite3_column_bytes(s, c.int(i))
	if p == nil do return nil
	out := make([]u8, n, allocator)
	copy(out, p[:n])
	return out
}

col_int :: proc(s: ^Stmt, i: int) -> i64 {
	return sqlite3_column_int64(s, c.int(i))
}

col_f64 :: proc(s: ^Stmt, i: int) -> f64 {
	return sqlite3_column_double(s, c.int(i))
}

db_begin :: proc() {db_exec("BEGIN")}
db_commit :: proc() {db_exec("COMMIT")}

// --- What the app reads and writes.

Project :: struct {
	id:         i64,
	name:       string,
	updated_at: i64,
	page:       i64,
	frames:     int,
	cover:      i64, // the largest frame of the first page, 0 for none
	favorite:   bool,
}

Page :: struct {
	id:      i64,
	name:    string,
	cam:     [3]f64, // x, y, zoom; zoom 0 when never opened
}

Frame_Row :: struct {
	id:   i64,
	name: string,
	x, y: f64,
	doc:  string,
}

Project_Sort :: enum {
	Edited,
	Name,
}

// Projects by sort; favorites_only gives the starred ones in their dragged order.
list_projects :: proc(sort := Project_Sort.Edited, favorites_only := false, allocator := context.allocator) -> [dynamic]Project {
	out := make([dynamic]Project, allocator)
	order := favorites_only ? "v.position" : sort == .Name ? "p.name COLLATE NOCASE, p.id" : "p.updated_at DESC, p.id DESC"
	sql := fmt.tprintf(`
		SELECT p.id, p.name, p.updated_at, p.page,
			(SELECT count(*) FROM frames f JOIN pages g ON g.id = f.page WHERE g.project = p.id),
			coalesce((SELECT f.id FROM frames f JOIN pages g ON g.id = f.page WHERE g.project = p.id
				ORDER BY g.position, coalesce(json_extract(f.doc, '$.w'), 0) * coalesce(json_extract(f.doc, '$.h'), 0) DESC LIMIT 1), 0),
			v.project IS NOT NULL
		FROM projects p %s JOIN favorites v ON v.project = p.id
		ORDER BY %s`, favorites_only ? "" : "LEFT", order)
	s := db_prepare(sql)
	defer sqlite3_finalize(s)
	for sqlite3_step(s) == SQLITE_ROW {
		append(&out, Project{col_int(s, 0), col_text(s, 1, allocator), col_int(s, 2), col_int(s, 3), int(col_int(s, 4)), col_int(s, 5), col_int(s, 6) != 0})
	}
	return out
}

set_favorite :: proc(project: i64, on: bool) {
	if on {
		db_exec(`INSERT OR IGNORE INTO favorites (project, position) SELECT ?, coalesce(max(position) + 1, 0) FROM favorites`, project)
	} else {
		db_exec(`DELETE FROM favorites WHERE project = ?`, project)
	}
}

// Puts favorite project at index to among the favorites.
move_favorite :: proc(project: i64, to: int) {
	ids := make([dynamic]i64, context.temp_allocator)
	s := db_prepare(`SELECT project FROM favorites WHERE project != ? ORDER BY position`, project)
	for sqlite3_step(s) == SQLITE_ROW do append(&ids, col_int(s, 0))
	sqlite3_finalize(s)
	inject_at(&ids, clamp(to, 0, len(ids)), project)
	db_begin()
	for id, i in ids do db_exec(`UPDATE favorites SET position = ? WHERE project = ?`, i, id)
	db_commit()
}

list_pages :: proc(project: i64, allocator := context.allocator) -> [dynamic]Page {
	out := make([dynamic]Page, allocator)
	s := db_prepare(`SELECT id, name, coalesce(cam_x, 0), coalesce(cam_y, 0), coalesce(zoom, 0) FROM pages WHERE project = ? ORDER BY position, id`, project)
	defer sqlite3_finalize(s)
	for sqlite3_step(s) == SQLITE_ROW {
		append(&out, Page{col_int(s, 0), col_text(s, 1, allocator), {col_f64(s, 2), col_f64(s, 3), col_f64(s, 4)}})
	}
	return out
}

list_frames :: proc(page: i64, allocator := context.allocator) -> [dynamic]Frame_Row {
	out := make([dynamic]Frame_Row, allocator)
	s := db_prepare(`SELECT id, name, x, y, doc FROM frames WHERE page = ? ORDER BY position, id`, page)
	defer sqlite3_finalize(s)
	for sqlite3_step(s) == SQLITE_ROW {
		append(&out, Frame_Row{col_int(s, 0), col_text(s, 1, allocator), col_f64(s, 2), col_f64(s, 3), col_text(s, 4, allocator)})
	}
	return out
}

get_frame :: proc(id: i64, allocator := context.allocator) -> (f: Frame_Row, ok: bool) {
	s := db_prepare(`SELECT id, name, x, y, doc FROM frames WHERE id = ?`, id)
	defer sqlite3_finalize(s)
	if sqlite3_step(s) != SQLITE_ROW do return
	return Frame_Row{col_int(s, 0), col_text(s, 1, allocator), col_f64(s, 2), col_f64(s, 3), col_text(s, 4, allocator)}, true
}

project_touch :: proc(project: i64) {
	db_exec(`UPDATE projects SET updated_at = ? WHERE id = ?`, now_unix(), project)
}

create_project :: proc(name: string) -> (project, page: i64) {
	t := now_unix()
	project = db_insert(`INSERT INTO projects (name, created_at, updated_at) VALUES (?, ?, ?)`, name, t, t)
	page = db_insert(`INSERT INTO pages (project, name, position) VALUES (?, 'Page 1', 0)`, project)
	db_exec(`UPDATE projects SET page = ? WHERE id = ?`, page, project)
	return
}

create_page :: proc(project: i64, name: string) -> i64 {
	s := db_prepare(`SELECT coalesce(max(position), -1) + 1 FROM pages WHERE project = ?`, project)
	pos: i64
	if sqlite3_step(s) == SQLITE_ROW do pos = col_int(s, 0)
	sqlite3_finalize(s)
	return db_insert(`INSERT INTO pages (project, name, position) VALUES (?, ?, ?)`, project, name, pos)
}

insert_frame :: proc(page: i64, name: string, x, y: f64, doc: string) -> i64 {
	s := db_prepare(`SELECT coalesce(max(position), -1) + 1 FROM frames WHERE page = ?`, page)
	pos: i64
	if sqlite3_step(s) == SQLITE_ROW do pos = col_int(s, 0)
	sqlite3_finalize(s)
	return db_insert(`INSERT INTO frames (page, name, x, y, position, doc, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?)`, page, name, x, y, pos, doc, now_unix())
}

// Puts a frame back exactly as it was (undo of a delete keeps its id).
restore_frame :: proc(page: i64, f: Frame_Row) {
	db_exec(`INSERT OR REPLACE INTO frames (id, page, name, x, y, position, doc, updated_at) VALUES (?, ?, ?, ?, ?, (SELECT coalesce(max(position), -1) + 1 FROM frames WHERE page = ?), ?, ?)`, f.id, page, f.name, f.x, f.y, page, f.doc, now_unix())
}

save_frame :: proc(f: Frame_Row) {
	db_exec(`UPDATE frames SET name = ?, x = ?, y = ?, source = CASE WHEN doc = ? THEN source END, doc = ?, updated_at = ? WHERE id = ?`, f.name, f.x, f.y, f.doc, f.doc, now_unix(), f.id)
}

delete_frame :: proc(id: i64) {
	db_exec(`DELETE FROM frames WHERE id = ?`, id)
}

Frame_State :: struct {
	name: string,
	doc:  string,
}

list_states :: proc(frame: i64, allocator := context.allocator) -> [dynamic]Frame_State {
	out := make([dynamic]Frame_State, allocator)
	s := db_prepare(`SELECT name, doc FROM frame_states WHERE frame = ? ORDER BY position`, frame)
	defer sqlite3_finalize(s)
	for sqlite3_step(s) == SQLITE_ROW do append(&out, Frame_State{col_text(s, 0, allocator), col_text(s, 1, allocator)})
	return out
}

// The names of every frame's states on a page, by frame id.
page_state_names :: proc(page: i64, allocator := context.allocator) -> map[i64][dynamic]string {
	out := make(map[i64][dynamic]string, allocator)
	s := db_prepare(`SELECT st.frame, st.name FROM frame_states st JOIN frames f ON f.id = st.frame WHERE f.page = ? ORDER BY st.frame, st.position`, page)
	defer sqlite3_finalize(s)
	for sqlite3_step(s) == SQLITE_ROW {
		id := col_int(s, 0)
		if id not_in out do out[id] = make([dynamic]string, allocator)
		append(&out[id], col_text(s, 1, allocator))
	}
	return out
}

Comment :: struct {
	id, frame:   i64,
	node:        string,
	x, y:        f64,
	body:        string,
	author:      string,
	created_at:  i64,
	resolved_at: i64, // 0 while open
	resolution:  string,
	page:        i64, // the frame's page, 0 when the frame is gone
	frame_name:  string,
}

list_comments :: proc(project: i64, allocator := context.allocator) -> [dynamic]Comment {
	out := make([dynamic]Comment, allocator)
	s := db_prepare(`
		SELECT c.id, c.frame, c.node, c.x, c.y, c.body, c.author, c.created_at,
			coalesce(c.resolved_at, 0), c.resolution, coalesce(f.page, 0), coalesce(f.name, '')
		FROM comments c LEFT JOIN frames f ON f.id = c.frame
		WHERE c.project = ? ORDER BY c.created_at DESC, c.id DESC`, project)
	defer sqlite3_finalize(s)
	for sqlite3_step(s) == SQLITE_ROW {
		append(&out, Comment{
			id = col_int(s, 0), frame = col_int(s, 1), node = col_text(s, 2, allocator),
			x = col_f64(s, 3), y = col_f64(s, 4), body = col_text(s, 5, allocator),
			author = col_text(s, 6, allocator), created_at = col_int(s, 7), resolved_at = col_int(s, 8),
			resolution = col_text(s, 9, allocator), page = col_int(s, 10), frame_name = col_text(s, 11, allocator),
		})
	}
	return out
}

add_comment :: proc(project, frame: i64, node: string, x, y: f64, body: string) -> i64 {
	return db_insert(`INSERT INTO comments (project, frame, node, x, y, body, created_at) VALUES (?, ?, ?, ?, ?, ?, ?)`, project, frame, node, x, y, body, now_unix())
}

// States of frames that no longer exist anywhere, after a project is deleted (comments cascade with it).
drop_orphans :: proc() {
	db_exec(`DELETE FROM frame_states WHERE frame NOT IN (SELECT id FROM frames)`)
}

save_camera :: proc(page: i64, cam: [3]f64) {
	db_exec(`UPDATE pages SET cam_x = ?, cam_y = ?, zoom = ? WHERE id = ?`, cam.x, cam.y, cam.z, page)
}

image_bytes :: proc(url: string, allocator := context.allocator) -> []u8 {
	sha := url
	if strings.has_prefix(url, "image:") {
		sha = url[6:]
		s := db_prepare(`SELECT bytes FROM images WHERE sha = ?`, sha)
		defer sqlite3_finalize(s)
		if sqlite3_step(s) == SQLITE_ROW do return col_blob(s, 0, allocator)
		return nil
	}
	s := db_prepare(`SELECT i.bytes FROM image_urls u JOIN images i ON i.sha = u.sha WHERE u.url = ?`, url)
	defer sqlite3_finalize(s)
	if sqlite3_step(s) == SQLITE_ROW do return col_blob(s, 0, allocator)
	return nil
}

pref_get :: proc(key: string, allocator := context.allocator) -> string {
	s := db_prepare(`SELECT value FROM prefs WHERE key = ?`, key)
	defer sqlite3_finalize(s)
	if sqlite3_step(s) == SQLITE_ROW do return col_text(s, 0, allocator)
	return ""
}

pref_set :: proc(key, value: string) {
	if app.bare do return
	db_exec(`INSERT OR REPLACE INTO prefs (key, value) VALUES (?, ?)`, key, value)
}
