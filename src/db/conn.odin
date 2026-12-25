package db

import "app:applog"
import "app:config"
import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import "libs:dsql"

// The database: one SQLite file holding every project, page, frame and image, so a copy of the
// file is a copy of everything. A frame is its design, its HTML with its layer ids
// (src/design/stored.odin).

// This thread's connection, with its compiled statements.
@(private, thread_local)
conn: ^dsql.DB

@(private)
db_file: string

@(private)
BUSY_TIMEOUT_MS :: 2000

// What a db call can fail with. None is zero, so or_return works. Wrong arguments aren't here:
// dsql panics on them.
Error :: dsql.Error

// Why open failed: dsql's error, or a database this build can't read.
Open_Error :: union #shared_nil {
	Error,
	Schema_Error,
}

Schema_Error :: enum {
	None,
	Too_New, // made by a newer designobo
	Bad_Version, // one designobo never writes: the file is damaged
}

// $DESIGNOBO_DB; else tmp/dev.db for a binary run from a checkout's build/; else main.db in
// Application Support. ":memory:" keeps nothing.
path :: proc() -> string {
	if config.env.db != "" {
		return config.env.db
	}

	if checkout, ok := applog.checkout_dir(); ok {
		return fmt.tprintf("%s/tmp/dev.db", checkout)
	}

	home := config.env.home
	return fmt.tprintf("%s/Library/Application Support/Designobo/main.db", home)
}

open :: proc(busy_ms := 0) -> Open_Error {
	return open_at(path(), busy_ms)
}

@(private)
open_at :: proc(file_path: string, busy_ms := 0) -> Open_Error {
	if file_path != ":memory:" {
		if dir, _ := os.split_path(file_path); dir != "" {
			// A folder that can't be made fails the open below, with SQLite's reason.
			_ = os.make_directory_all(dir)
		}
	}

	opened, open_err := dsql.open(
		file_path,
		busy_ms = busy_ms,
		allocator = runtime.heap_allocator(),
	)
	if open_err != nil do return open_err

	conn = opened
	db_file = strings.clone(file_path, runtime.heap_allocator())

	if err := connection_setup(file_path, busy_ms); err != nil {
		close()
		return err
	}

	return nil
}

@(private = "file")
connection_setup :: proc(file_path: string, busy_ms: int) -> Open_Error {
	incremental() or_return
	dsql.exec(conn, `PRAGMA journal_mode = WAL`) or_return
	dsql.exec(conn, `PRAGMA synchronous = NORMAL`) or_return
	dsql.exec(conn, `PRAGMA checkpoint_fullfsync = ON`) or_return
	if #config(DUI_TEST, false) && config.env.sync_off {
		dsql.exec(conn, `PRAGMA synchronous = OFF`) or_return
	}
	dsql.exec(conn, `PRAGMA temp_store = FILE`) or_return
	dsql.exec(conn, `PRAGMA journal_size_limit = 134217728`) or_return
	dsql.exec(conn, `PRAGMA foreign_keys = ON`) or_return

	migrate(file_path, busy_ms) or_return
	videos_track() or_return
	return images_track()
}

@(private = "file")
AUTO_VACUUM_INCREMENTAL :: 2

@(private)
incremental :: proc() -> Error {
	mode: i64
	dsql.get(conn, &mode, `PRAGMA auto_vacuum`) or_return
	if mode == AUTO_VACUUM_INCREMENTAL do return nil

	dsql.exec(conn, `PRAGMA auto_vacuum = INCREMENTAL`) or_return

	empty := schema_empty() or_return
	if empty do return nil

	return dsql.exec(conn, `VACUUM`)
}

can_share :: proc() -> bool {
	return dsql.thread_safe() && db_file != "" && db_file != ":memory:"
}

// Opens this thread's read-only connection, for a thread other than the one that called open.
open_reader :: proc() -> Error {
	opened := dsql.open(
		db_file,
		read_only = true,
		busy_ms = BUSY_TIMEOUT_MS,
		allocator = runtime.heap_allocator(),
	) or_return

	conn = opened
	return nil
}

reader_ready :: proc() -> Error {
	if conn != nil do return nil

	return open_reader()
}

read_begin :: proc() -> Error {
	return dsql.exec(conn, `BEGIN`)
}

read_end :: proc() -> Error {
	return dsql.exec(conn, `COMMIT`)
}

free_pages :: proc() -> (int, Error) {
	pages: int
	err := dsql.get(conn, &pages, `PRAGMA freelist_count`)
	return pages, err
}

// reclaim gives a little of the file's free space back to the disk, or fails at once while another
// connection writes.
reclaim :: proc() -> Error {
	dsql.busy_timeout_set(conn, 0)
	defer dsql.busy_timeout_set(conn, BUSY_TIMEOUT_MS)

	return dsql.exec(conn, `PRAGMA incremental_vacuum(64)`)
}

// Closes this thread's connection.
close :: proc() -> Error {
	conn_err := dsql.close(conn)
	conn = nil
	images_untrack()

	return conn_err
}

// Builds until December 2026 kept every drawn screen in <database>.views, often hundreds of MB.
old_views_remove :: proc() {
	if db_file == "" || db_file == ":memory:" do return

	for suffix in ([?]string{".views", ".views-wal", ".views-shm"}) {
		file := fmt.tprintf("%s%s", db_file, suffix)
		if os.exists(file) do os.remove(file)
	}
}

// Changes when another connection commits to the database.
data_version :: proc() -> (i64, Error) {
	version: i64
	err := dsql.get(conn, &version, `PRAGMA data_version`)
	return version, err
}

begin :: proc(loc := #caller_location) -> Error {
	return dsql.exec(conn, `BEGIN IMMEDIATE`, loc = loc)
}

commit :: proc(loc := #caller_location) -> Error {
	images_collect() or_return
	return dsql.exec(conn, `COMMIT`, loc = loc)
}

rollback :: proc(loc := #caller_location) -> Error {
	return dsql.exec(conn, `ROLLBACK`, loc = loc)
}

// begin_unless_open begins a transaction for a proc that needs one and may be called in one. The
// proc ends it only if it opened it.
@(private)
begin_unless_open :: proc() -> (opened: bool, err: Error) {
	if dsql.transaction_active(conn) do return false, nil

	begin() or_return
	return true, nil
}

exec_script :: proc(script: string, loc := #caller_location) -> Error {
	return dsql.exec_script(conn, script, loc)
}

// SQLite's message for this thread's last failure, such as "UNIQUE constraint failed:
// pages.name". dsql also logs the machine's failures with their SQL and caller.
error_message :: proc() -> string {
	if conn == nil do return ""

	return dsql.error_message(conn)
}

now_unix :: proc() -> i64 {
	return time.time_to_unix(time.now())
}

@(private)
next_rev :: proc(loc := #caller_location) -> (i64, Error) {
	query :: `
		UPDATE counters
		SET value = value + 1
		WHERE name = 'rev'
		RETURNING value`

	rev: i64
	err := dsql.get(conn, &rev, query, loc = loc)
	return rev, err
}
