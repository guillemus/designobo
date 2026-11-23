package db

import "../applog"
import "base:runtime"
import "core:c"
import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"
import "core:time"

// The database: one SQLite file holding every project, page, frame and image, so a copy of the
// file is a copy of everything. A frame is its design, its HTML with its layer ids
// (src/design/stored.odin).

@(private, thread_local)
conn: ^Sqlite

@(private)
db_file: string

Blob :: distinct []u8

@(private)
BUSY_TIMEOUT_MS :: 2000

// $DESIGNOBO_DB; else tmp/dev.db for a binary run from a checkout's build/; else main.db in
// Application Support (~/.local/share/designobo on Linux). ":memory:" keeps nothing.
path :: proc() -> string {
	if env_path := os.get_env("DESIGNOBO_DB", context.temp_allocator); env_path != "" {
		return env_path
	}

	if checkout, ok := applog.checkout_dir(); ok {
		return fmt.tprintf("%s/tmp/dev.db", checkout)
	}

	home := os.get_env("HOME", context.temp_allocator)
	when ODIN_OS == .Darwin {
		return fmt.tprintf("%s/Library/Application Support/Designobo/main.db", home)
	} else {
		if xdg_data_home := os.get_env("XDG_DATA_HOME", context.temp_allocator); xdg_data_home != "" {
			return fmt.tprintf("%s/designobo/main.db", xdg_data_home)
		}

		return fmt.tprintf("%s/.local/share/designobo/main.db", home)
	}
}

open :: proc(busy_ms := 0) -> bool {
	return open_at(path(), busy_ms)
}

@(private)
open_at :: proc(file_path: string, busy_ms := 0) -> bool {
	if file_path != ":memory:" {
		if dir, _ := os.split_path(file_path); dir != "" {
			_ = os.make_directory_all(dir)
		}
	}

	file_cstring := strings.clone_to_cstring(file_path, context.temp_allocator)
	if sqlite3_open(file_cstring, &conn) != SQLITE_OK {
		log.error("can't open", file_path, sqlite3_errmsg(conn))
		return false
	}

	db_file = strings.clone(file_path, runtime.heap_allocator())
	if busy_ms > 0 {
		sqlite3_busy_timeout(conn, c.int(busy_ms))
	}

	incremental()
	exec(`PRAGMA journal_mode = WAL`)
	exec(`PRAGMA synchronous = NORMAL`)
	exec(`PRAGMA checkpoint_fullfsync = ON`)
	exec(`PRAGMA temp_store = MEMORY`)
	exec(`PRAGMA journal_size_limit = 134217728`)
	exec(`PRAGMA foreign_keys = ON`)

	if !migrate(file_path, busy_ms) {
		close()
		return false
	}

	return true
}

@(private = "file")
AUTO_VACUUM_INCREMENTAL :: 2

@(private)
incremental :: proc() {
	if mode, _ := one_int(`PRAGMA auto_vacuum`); mode == AUTO_VACUUM_INCREMENTAL {
		return
	}

	exec(`PRAGMA auto_vacuum = INCREMENTAL`)
	tables, _ := one_int(`SELECT count(*) FROM sqlite_schema WHERE type = 'table'`)
	if tables > 0 {
		exec(`VACUUM`)
	}
}

can_share :: proc() -> bool {
	return sqlite3_threadsafe() != 0 && db_file != "" && db_file != ":memory:"
}

open_reader :: proc() -> bool {
	file := strings.clone_to_cstring(db_file, context.temp_allocator)
	if sqlite3_open_v2(file, &conn, SQLITE_OPEN_READONLY, nil) != SQLITE_OK {
		log.error("can't read", db_file, sqlite3_errmsg(conn))
		sqlite3_close(conn)
		conn = nil
		return false
	}

	sqlite3_busy_timeout(conn, BUSY_TIMEOUT_MS)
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
	free_pages, _ := one_int(`PRAGMA freelist_count`)
	total_pages, _ := one_int(`PRAGMA page_count`)
	under_a_quarter_free := free_pages * 4 < total_pages
	if free_pages == 0 || under_a_quarter_free {
		return
	}

	stmt := prepare(`PRAGMA incremental_vacuum(1000)`)
	defer sqlite3_finalize(stmt)

	for sqlite3_step(stmt) == SQLITE_ROW {}
}

close :: proc() {
	views_close()
	if conn != nil {
		sqlite3_close(conn)
	}

	conn = nil
}

// Changes when another connection commits to the database.
data_version :: proc() -> i64 {
	version, _ := one_int(`PRAGMA data_version`)
	return version
}

begin :: proc() -> bool {
	return exec(`BEGIN IMMEDIATE`)
}

commit :: proc() -> bool {
	return exec(`COMMIT`)
}

rollback :: proc() -> bool {
	return exec(`ROLLBACK`)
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

	rev, _ := one_int(query)
	return rev
}

@(private)
prepare :: proc(sql: string, args: ..any) -> ^Stmt {
	return prepare_on(conn, sql, ..args)
}

@(private)
prepare_on :: proc(connection: ^Sqlite, sql: string, args: ..any) -> ^Stmt {
	stmt: ^Stmt

	if sqlite3_prepare_v2(connection, raw_data(sql), c.int(len(sql)), &stmt, nil) != SQLITE_OK {
		log.errorf("sql %q: %s", sql, sqlite3_errmsg(connection))
		return nil
	}

	bind(stmt, ..args)
	return stmt
}

@(private)
bind :: proc(stmt: ^Stmt, args: ..any) {
	for arg, i in args {
		param_index := c.int(i + 1)
		switch value in arg {
		case string:
			// An empty string's data is nil, which SQLite takes for NULL.
			text := raw_data(string(" "))
			if len(value) > 0 {
				text = raw_data(value)
			}

			sqlite3_bind_text(stmt, param_index, text, c.int(len(value)), SQLITE_TRANSIENT)
		case Blob:
			data := raw_data(string(" "))
			if len(value) > 0 {
				data = raw_data(value)
			}

			sqlite3_bind_blob(stmt, param_index, data, c.int(len(value)), SQLITE_TRANSIENT)
		case int:
			sqlite3_bind_int64(stmt, param_index, i64(value))
		case i64:
			sqlite3_bind_int64(stmt, param_index, value)
		case f64:
			sqlite3_bind_double(stmt, param_index, value)
		case f32:
			sqlite3_bind_double(stmt, param_index, f64(value))
		case bool:
			flag: i64 = 0
			if value {
				flag = 1
			}

			sqlite3_bind_int64(stmt, param_index, flag)
		case nil:
			sqlite3_bind_null(stmt, param_index)
		case:
			fmt.panicf("db: can't bind %v", arg.id)
		}
	}
}

// Runs one statement (or, without args, a script of them).
@(private)
exec :: proc(sql: string, args: ..any) -> bool {
	return exec_on(conn, sql, ..args)
}

@(private)
exec_on :: proc(connection: ^Sqlite, sql: string, args: ..any) -> bool {
	is_script := len(args) == 0 && strings.count(sql, ";") > 1
	if is_script {
		err: cstring
		script := strings.clone_to_cstring(sql, context.temp_allocator)
		if sqlite3_exec(connection, script, nil, nil, &err) != SQLITE_OK {
			log.error("sql:", err)
			return false
		}

		return true
	}

	stmt := prepare_on(connection, sql, ..args)
	if stmt == nil {
		return false
	}
	defer sqlite3_finalize(stmt)

	step_result := sqlite3_step(stmt)
	if step_result != SQLITE_DONE && step_result != SQLITE_ROW {
		log.errorf("sql %q: %s", sql, sqlite3_errmsg(connection))
		return false
	}

	return true
}

@(private)
insert :: proc(sql: string, args: ..any) -> i64 {
	if !exec(sql, ..args) {
		return 0
	}

	return sqlite3_last_insert_rowid(conn)
}

@(private)
blob_head :: proc(
	connection: ^Sqlite,
	table, column: cstring,
	row: i64,
	max_bytes: int,
	allocator := context.allocator,
) -> (
	[]u8,
	bool,
) {
	handle: ^Blob_Handle
	if sqlite3_blob_open(connection, "main", table, column, row, 0, &handle) != SQLITE_OK {
		sqlite3_blob_close(handle)
		return nil, false
	}
	defer sqlite3_blob_close(handle)

	size := min(max_bytes, int(sqlite3_blob_bytes(handle)))
	head := make([]u8, size, allocator)
	if sqlite3_blob_read(handle, raw_data(head), c.int(size), 0) != SQLITE_OK {
		return nil, false
	}

	return head, true
}

@(private)
changes :: proc() -> int {
	return int(sqlite3_changes(conn))
}

@(private)
one_int :: proc(sql: string, args: ..any) -> (i64, bool) {
	stmt := prepare(sql, ..args)
	defer sqlite3_finalize(stmt)

	if sqlite3_step(stmt) != SQLITE_ROW {
		return 0, false
	}

	return col_int(stmt, 0), true
}

@(private)
col_text :: proc(stmt: ^Stmt, column: int, allocator := context.allocator) -> string {
	text := sqlite3_column_text(stmt, c.int(column))
	byte_count := sqlite3_column_bytes(stmt, c.int(column))

	if text == nil {
		return ""
	}

	return strings.clone(string(text[:byte_count]), allocator)
}

@(private)
col_blob :: proc(stmt: ^Stmt, column: int, allocator := context.allocator) -> []u8 {
	bytes := col_bytes(stmt, column)
	if bytes == nil {
		return nil
	}

	copied := make([]u8, len(bytes), allocator)
	copy(copied, bytes)
	return copied
}

@(private)
col_bytes :: proc(stmt: ^Stmt, column: int) -> []u8 {
	data := ([^]u8)(sqlite3_column_blob(stmt, c.int(column)))
	byte_count := sqlite3_column_bytes(stmt, c.int(column))

	if data == nil {
		return nil
	}

	return data[:byte_count]
}

@(private)
col_int :: proc(stmt: ^Stmt, column: int) -> i64 {
	return sqlite3_column_int64(stmt, c.int(column))
}

@(private)
col_f64 :: proc(stmt: ^Stmt, column: int) -> f64 {
	return sqlite3_column_double(stmt, c.int(column))
}

@(private)
col_null :: proc(stmt: ^Stmt, column: int) -> bool {
	return sqlite3_column_type(stmt, c.int(column)) == SQLITE_NULL
}
