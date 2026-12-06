package db

import "app:applog"
import "app:config"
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

reclaim :: proc() -> (err: Error) {
	free_pages := one_int(`PRAGMA freelist_count`) or_return
	total_pages := one_int(`PRAGMA page_count`) or_return
	under_a_quarter_free := free_pages * 4 < total_pages
	if free_pages == 0 || under_a_quarter_free do return

	stmt := prepare(`PRAGMA incremental_vacuum(1000)`) or_return
	defer sqlite3_finalize(stmt)

	for row(stmt, &err) {}
	return
}

close :: proc() {
	views_close()
	if conn != nil do sqlite3_close(conn)

	conn = nil
}

// Changes when another connection commits to the database.
data_version :: proc() -> i64 {
	version, _ := one_int(`PRAGMA data_version`)
	return version
}

begin :: proc(loc := #caller_location) -> Error {
	return exec(`BEGIN IMMEDIATE`, loc = loc)
}

commit :: proc(loc := #caller_location) -> Error {
	return exec(`COMMIT`, loc = loc)
}

rollback :: proc(loc := #caller_location) -> Error {
	return exec(`ROLLBACK`, loc = loc)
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

	return one_int(query, loc = loc)
}

// What a db call can fail with. A plain enum with None as zero, so or_return and `err != nil`
// work; a union holding it must be #shared_nil, or a passed-up None reads as an error.
Error :: enum {
	None,
	No_Rows, // a get found no row; lists return empty instead
	Unique, // a primary key or UNIQUE value already taken
	Foreign_Key, // a parent that's gone, or a parent deleted before its children
	Constraint, // NOT NULL, CHECK and the rest
	Busy, // another connection held the lock past the busy timeout
	Machine, // read-only, disk full, I/O, a damaged file: out of the code's hands
	Bug, // bad SQL or arguments: any run of the query finds it
}

@(private, thread_local)
error_buffer: [2048]u8

@(private, thread_local)
error_length: int

// This thread's last error in detail: what failed, the SQL, and the db proc that ran it.
error_message :: proc() -> string {
	return string(error_buffer[:error_length])
}

// Keeps the details of err for error_message, logs them unless it's No_Rows, and returns err.
@(private)
fail :: proc(err: Error, message, sql: string, loc: runtime.Source_Code_Location) -> Error {
	words := strings.fields(sql, context.temp_allocator)
	query := strings.join(words, " ", context.temp_allocator)
	text := fmt.bprintf(
		error_buffer[:],
		"db: %s\n\t%s\n\tat %v %s",
		message,
		query,
		loc,
		loc.procedure,
	)
	error_length = len(text)

	if err != .No_Rows do log.error(text)
	return err
}

@(private)
fail_on :: proc(connection: ^Sqlite, sql: string, loc: runtime.Source_Code_Location) -> Error {
	return fail(
		error_of(sqlite3_extended_errcode(connection)),
		string(sqlite3_errmsg(connection)),
		sql,
		loc,
	)
}

@(private)
error_of :: proc(code: c.int) -> Error {
	switch code {
	case SQLITE_CONSTRAINT_UNIQUE, SQLITE_CONSTRAINT_PRIMARYKEY:
		return .Unique
	case SQLITE_CONSTRAINT_FOREIGNKEY:
		return .Foreign_Key
	}

	switch code & 0xff {
	case SQLITE_OK:
		return .None
	case SQLITE_CONSTRAINT:
		return .Constraint
	case SQLITE_BUSY, SQLITE_LOCKED:
		return .Busy
	case SQLITE_READONLY,
	     SQLITE_IOERR,
	     SQLITE_CORRUPT,
	     SQLITE_FULL,
	     SQLITE_CANTOPEN,
	     SQLITE_NOTADB:
		return .Machine
	}

	return .Bug
}

@(private)
prepare :: proc(sql: string, args: ..any, loc := #caller_location) -> (^Stmt, Error) {
	return prepare_on(conn, sql, ..args, loc = loc)
}

// Prepares sql and binds args. Without args it binds nothing, for a statement bound later.
@(private)
prepare_on :: proc(
	connection: ^Sqlite,
	sql: string,
	args: ..any,
	loc := #caller_location,
) -> (
	^Stmt,
	Error,
) {
	stmt: ^Stmt
	if sqlite3_prepare_v2(connection, raw_data(sql), c.int(len(sql)), &stmt, nil) != SQLITE_OK {
		return nil, fail_on(connection, sql, loc)
	}

	if len(args) == 0 do return stmt, nil

	if err := bind(stmt, ..args, loc = loc); err != nil {
		sqlite3_finalize(stmt)
		return nil, err
	}

	return stmt, nil
}

@(private)
bind :: proc(stmt: ^Stmt, args: ..any, loc := #caller_location) -> Error {
	sql := string(sqlite3_sql(stmt))
	if want := int(sqlite3_bind_parameter_count(stmt)); want != len(args) {
		return fail(.Bug, fmt.tprintf("%d arguments for %d parameters", len(args), want), sql, loc)
	}

	for arg, i in args {
		param_index := c.int(i + 1)
		result: c.int
		switch value in arg {
		case string:
			// An empty string's data is nil, which SQLite takes for NULL.
			text := raw_data(string(" "))
			if len(value) > 0 do text = raw_data(value)

			result = sqlite3_bind_text(
				stmt,
				param_index,
				text,
				c.int(len(value)),
				SQLITE_TRANSIENT,
			)
		case Blob:
			data := raw_data(string(" "))
			if len(value) > 0 do data = raw_data(value)

			result = sqlite3_bind_blob(
				stmt,
				param_index,
				data,
				c.int(len(value)),
				SQLITE_TRANSIENT,
			)
		case int:
			result = sqlite3_bind_int64(stmt, param_index, i64(value))
		case i64:
			result = sqlite3_bind_int64(stmt, param_index, value)
		case f64:
			result = sqlite3_bind_double(stmt, param_index, value)
		case f32:
			result = sqlite3_bind_double(stmt, param_index, f64(value))
		case bool:
			flag: i64 = 0
			if value do flag = 1

			result = sqlite3_bind_int64(stmt, param_index, flag)
		case nil:
			result = sqlite3_bind_null(stmt, param_index)
		case:
			return fail(.Bug, fmt.tprintf("can't bind argument %d, a %v", i + 1, arg.id), sql, loc)
		}

		if result != SQLITE_OK do return fail_on(sqlite3_db_handle(stmt), sql, loc)
	}

	return nil
}

// Steps stmt to its next row: false once done, or on an error, which goes in err.
@(private)
row :: proc(stmt: ^Stmt, err: ^Error, loc := #caller_location) -> bool {
	switch sqlite3_step(stmt) {
	case SQLITE_ROW:
		return true
	case SQLITE_DONE:
		return false
	}

	err^ = fail_on(sqlite3_db_handle(stmt), string(sqlite3_sql(stmt)), loc)
	return false
}

// Steps stmt to its first row: No_Rows when it has none.
@(private)
first_row :: proc(stmt: ^Stmt, loc := #caller_location) -> Error {
	err: Error
	if row(stmt, &err, loc) do return nil
	if err != nil do return err

	return fail(.No_Rows, "no row", string(sqlite3_sql(stmt)), loc)
}

// Runs one statement (or, without args, a script of them).
@(private)
exec :: proc(sql: string, args: ..any, loc := #caller_location) -> Error {
	return exec_on(conn, sql, ..args, loc = loc)
}

exec_script :: proc(script: string, loc := #caller_location) -> Error {
	return exec(script, loc = loc)
}

@(private)
exec_on :: proc(connection: ^Sqlite, sql: string, args: ..any, loc := #caller_location) -> Error {
	is_script := len(args) == 0 && strings.count(sql, ";") > 1
	if is_script {
		script := strings.clone_to_cstring(sql, context.temp_allocator)
		if sqlite3_exec(connection, script, nil, nil, nil) != SQLITE_OK {
			return fail_on(connection, sql, loc)
		}

		return nil
	}

	stmt := prepare_on(connection, sql, ..args, loc = loc) or_return
	defer sqlite3_finalize(stmt)

	err: Error
	row(stmt, &err, loc)
	return err
}

@(private)
insert :: proc(sql: string, args: ..any, loc := #caller_location) -> (id: i64, err: Error) {
	exec(sql, ..args, loc = loc) or_return
	return sqlite3_last_insert_rowid(conn), nil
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
one_int :: proc(sql: string, args: ..any, loc := #caller_location) -> (value: i64, err: Error) {
	stmt := prepare(sql, ..args, loc = loc) or_return
	defer sqlite3_finalize(stmt)

	first_row(stmt, loc) or_return
	return col_int(stmt, 0), nil
}

@(private)
one_text :: proc(
	sql: string,
	args: ..any,
	allocator := context.allocator,
	loc := #caller_location,
) -> (
	text: string,
	err: Error,
) {
	stmt := prepare(sql, ..args, loc = loc) or_return
	defer sqlite3_finalize(stmt)

	first_row(stmt, loc) or_return
	return col_text(stmt, 0, allocator), nil
}

@(private)
col_text :: proc(stmt: ^Stmt, column: int, allocator := context.allocator) -> string {
	text := sqlite3_column_text(stmt, c.int(column))
	byte_count := sqlite3_column_bytes(stmt, c.int(column))

	if text == nil do return ""

	return strings.clone(string(text[:byte_count]), allocator)
}

@(private)
col_blob :: proc(stmt: ^Stmt, column: int, allocator := context.allocator) -> []u8 {
	bytes := col_bytes(stmt, column)
	if bytes == nil do return nil

	copied := make([]u8, len(bytes), allocator)
	copy(copied, bytes)
	return copied
}

@(private)
col_bytes :: proc(stmt: ^Stmt, column: int) -> []u8 {
	data := ([^]u8)(sqlite3_column_blob(stmt, c.int(column)))
	byte_count := sqlite3_column_bytes(stmt, c.int(column))

	if data == nil do return nil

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
