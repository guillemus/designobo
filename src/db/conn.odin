package db

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

// The database: one SQLite file holding every project, page, frame and image, so a copy of the
// file is a copy of everything. A frame is its design, the HTML of its default look with its
// layer ids, plus rows for its states (src/design/stored.odin).

@(private, thread_local)
conn: ^Sqlite

@(private)
db_file: string

Blob :: distinct []u8

// $DESIGNOBO_DB; else tmp/dev.db for a binary run from a checkout's build/; else main.db in
// Application Support (~/.local/share/designobo on Linux). ":memory:" keeps nothing.
path :: proc() -> string {
	if p := os.get_env("DESIGNOBO_DB", context.temp_allocator); p != "" do return p

	if strings.contains_rune(os.args[0], '/') {
		exe, _ := os.get_absolute_path(os.args[0], context.temp_allocator)
		dir, _ := os.split_path(exe)
		_, name := os.split_path(dir)
		if name == "build" && os.exists(fmt.tprintf("%s/../mise.toml", dir)) do return fmt.tprintf("%s/../tmp/dev.db", dir)
	}

	home := os.get_env("HOME", context.temp_allocator)
	when ODIN_OS == .Darwin {
		return fmt.tprintf("%s/Library/Application Support/Designobo/main.db", home)
	} else {
		if data := os.get_env("XDG_DATA_HOME", context.temp_allocator); data != "" do return fmt.tprintf("%s/designobo/main.db", data)
		return fmt.tprintf("%s/.local/share/designobo/main.db", home)
	}
}

open :: proc(busy_ms := 0) -> bool {
	return open_at(path(), busy_ms)
}

@(private)
open_at :: proc(p: string, busy_ms := 0) -> bool {
	if p != ":memory:" {
		if dir, _ := os.split_path(p); dir != "" do _ = os.make_directory_all(dir)
	}

	if sqlite3_open(strings.clone_to_cstring(p, context.temp_allocator), &conn) != SQLITE_OK {
		fmt.eprintln("designobo: can't open", p, sqlite3_errmsg(conn))
		return false
	}

	db_file = strings.clone(p, runtime.heap_allocator())
	if busy_ms > 0 do sqlite3_busy_timeout(conn, c.int(busy_ms))
	incremental()
	exec(`PRAGMA journal_mode = WAL`)
	exec(`PRAGMA synchronous = NORMAL`)
	exec(`PRAGMA checkpoint_fullfsync = ON`)
	exec(`PRAGMA temp_store = MEMORY`)
	exec(`PRAGMA journal_size_limit = 134217728`)
	exec(`PRAGMA foreign_keys = ON`)
	if !migrate(p, busy_ms) {
		close()
		return false
	}

	return true
}

@(private)
incremental :: proc() {
	if mode, _ := one_int(`PRAGMA auto_vacuum`); mode == 2 do return

	exec(`PRAGMA auto_vacuum = INCREMENTAL`)
	tables, _ := one_int(`SELECT count(*) FROM sqlite_schema WHERE type = 'table'`)
	if tables > 0 do exec(`VACUUM`)
}

can_share :: proc() -> bool {
	return sqlite3_threadsafe() != 0 && db_file != "" && db_file != ":memory:"
}

open_reader :: proc() -> bool {
	file := strings.clone_to_cstring(db_file, context.temp_allocator)
	if sqlite3_open_v2(file, &conn, SQLITE_OPEN_READONLY, nil) != SQLITE_OK {
		fmt.eprintln("designobo: can't read", db_file, sqlite3_errmsg(conn))
		sqlite3_close(conn)
		conn = nil
		return false
	}

	sqlite3_busy_timeout(conn, 2000)
	return true
}

reader_ready :: proc() -> bool {
	return conn != nil || open_reader()
}

read_begin :: proc() {
	exec(`BEGIN`)
}

read_end :: proc() {
	exec(`COMMIT`)
}

reclaim :: proc() {
	free, _ := one_int(`PRAGMA freelist_count`)
	pages, _ := one_int(`PRAGMA page_count`)
	if free == 0 || free * 4 < pages do return

	s := prepare(`PRAGMA incremental_vacuum(1000)`)
	defer sqlite3_finalize(s)
	for sqlite3_step(s) == SQLITE_ROW {}
}

close :: proc() {
	views_close()
	if conn != nil do sqlite3_close(conn)
	conn = nil
}

// Changes when another connection commits to the database.
data_version :: proc() -> i64 {
	s := prepare(`PRAGMA data_version`)
	defer sqlite3_finalize(s)
	return sqlite3_step(s) == SQLITE_ROW ? col_int(s, 0) : 0
}

begin :: proc() {
	exec(`BEGIN IMMEDIATE`)
}

commit :: proc() {
	exec(`COMMIT`)
}

rollback :: proc() {
	exec(`ROLLBACK`)
}

now_unix :: proc() -> i64 {
	return time.time_to_unix(time.now())
}

@(private)
next_rev :: proc() -> i64 {
	query :: `
		UPDATE counters
		SET value = value + 1
		WHERE name = 'rev'
		RETURNING value`

	s := prepare(query)
	defer sqlite3_finalize(s)
	return sqlite3_step(s) == SQLITE_ROW ? col_int(s, 0) : 0
}

@(private)
prepare :: proc(sql: string, args: ..any) -> ^Stmt {
	return prepare_on(conn, sql, ..args)
}

@(private)
prepare_on :: proc(on: ^Sqlite, sql: string, args: ..any) -> ^Stmt {
	s: ^Stmt

	if sqlite3_prepare_v2(on, raw_data(sql), c.int(len(sql)), &s, nil) != SQLITE_OK {
		fmt.eprintfln("designobo: sql %q: %s", sql, sqlite3_errmsg(on))
		return nil
	}

	bind(s, ..args)
	return s
}

@(private)
bind :: proc(s: ^Stmt, args: ..any) {
	for a, i in args {
		k := c.int(i + 1)
		switch v in a {
		case string:
			// An empty string's data is nil, which SQLite takes for NULL.
			text := raw_data(v) if len(v) > 0 else raw_data(string(" "))
			sqlite3_bind_text(s, k, text, c.int(len(v)), SQLITE_TRANSIENT)
		case Blob:
			data := raw_data(v) if len(v) > 0 else raw_data(string(" "))
			sqlite3_bind_blob(s, k, data, c.int(len(v)), SQLITE_TRANSIENT)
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
			fmt.panicf("db: can't bind %v", a.id)
		}
	}
}

// Runs one statement (or, without args, a script of them).
@(private)
exec :: proc(sql: string, args: ..any) -> bool {
	return exec_on(conn, sql, ..args)
}

@(private)
exec_on :: proc(on: ^Sqlite, sql: string, args: ..any) -> bool {
	if len(args) == 0 && strings.count(sql, ";") > 1 {
		err: cstring
		if sqlite3_exec(on, strings.clone_to_cstring(sql, context.temp_allocator), nil, nil, &err) != SQLITE_OK {
			fmt.eprintln("designobo: sql:", err)
			return false
		}

		return true
	}

	s := prepare_on(on, sql, ..args)
	if s == nil do return false
	defer sqlite3_finalize(s)

	if r := sqlite3_step(s); r != SQLITE_DONE && r != SQLITE_ROW {
		fmt.eprintfln("designobo: sql %q: %s", sql, sqlite3_errmsg(on))
		return false
	}

	return true
}

@(private)
insert :: proc(sql: string, args: ..any) -> i64 {
	if !exec(sql, ..args) do return 0
	return sqlite3_last_insert_rowid(conn)
}

@(private)
changes :: proc() -> int {
	return int(sqlite3_changes(conn))
}

@(private)
one_int :: proc(sql: string, args: ..any) -> (i64, bool) {
	s := prepare(sql, ..args)
	defer sqlite3_finalize(s)
	if sqlite3_step(s) != SQLITE_ROW do return 0, false
	return col_int(s, 0), true
}

@(private)
col_text :: proc(s: ^Stmt, i: int, allocator := context.allocator) -> string {
	p := sqlite3_column_text(s, c.int(i))
	n := sqlite3_column_bytes(s, c.int(i))

	if p == nil do return ""
	return strings.clone(string(p[:n]), allocator)
}

@(private)
col_blob :: proc(s: ^Stmt, i: int, allocator := context.allocator) -> []u8 {
	b := col_bytes(s, i)
	if b == nil do return nil
	out := make([]u8, len(b), allocator)
	copy(out, b)
	return out
}

@(private)
col_bytes :: proc(s: ^Stmt, i: int) -> []u8 {
	p := ([^]u8)(sqlite3_column_blob(s, c.int(i)))
	n := sqlite3_column_bytes(s, c.int(i))

	if p == nil do return nil
	return p[:n]
}

@(private)
col_int :: proc(s: ^Stmt, i: int) -> i64 {
	return sqlite3_column_int64(s, c.int(i))
}

@(private)
col_f64 :: proc(s: ^Stmt, i: int) -> f64 {
	return sqlite3_column_double(s, c.int(i))
}

@(private)
col_null :: proc(s: ^Stmt, i: int) -> bool {
	return sqlite3_column_type(s, c.int(i)) == SQLITE_NULL
}
