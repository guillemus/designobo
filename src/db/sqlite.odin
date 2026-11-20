package db

import "core:c"

// Built from vendor/sqlite by `mise build:sqlite`, which the builds depend on.
foreign import sqlite "../../build/lib/libsqlite3.a"

Sqlite :: struct {}
Stmt :: struct {}
Blob_Handle :: struct {}

SQLITE_OK :: 0
SQLITE_ROW :: 100
SQLITE_DONE :: 101
SQLITE_NULL :: 5
SQLITE_OPEN_READONLY :: 0x1
SQLITE_TRANSIENT := rawptr(~uintptr(0))

@(default_calling_convention = "c")
foreign sqlite {
	sqlite3_open :: proc(filename: cstring, db: ^^Sqlite) -> c.int ---
	sqlite3_open_v2 :: proc(filename: cstring, db: ^^Sqlite, flags: c.int, vfs: cstring) -> c.int ---
	sqlite3_threadsafe :: proc() -> c.int ---
	sqlite3_close :: proc(db: ^Sqlite) -> c.int ---
	sqlite3_errmsg :: proc(db: ^Sqlite) -> cstring ---
	sqlite3_exec :: proc(db: ^Sqlite, sql: cstring, cb: rawptr, arg: rawptr, err: ^cstring) -> c.int ---
	sqlite3_prepare_v2 :: proc(db: ^Sqlite, sql: [^]u8, n: c.int, stmt: ^^Stmt, tail: ^cstring) -> c.int ---
	sqlite3_step :: proc(s: ^Stmt) -> c.int ---
	sqlite3_finalize :: proc(s: ^Stmt) -> c.int ---
	sqlite3_bind_text :: proc(s: ^Stmt, i: c.int, text: [^]u8, n: c.int, destructor: rawptr) -> c.int ---
	sqlite3_bind_blob :: proc(s: ^Stmt, i: c.int, data: rawptr, n: c.int, destructor: rawptr) -> c.int ---
	sqlite3_bind_int64 :: proc(s: ^Stmt, i: c.int, v: i64) -> c.int ---
	sqlite3_bind_double :: proc(s: ^Stmt, i: c.int, v: f64) -> c.int ---
	sqlite3_bind_null :: proc(s: ^Stmt, i: c.int) -> c.int ---
	sqlite3_column_text :: proc(s: ^Stmt, i: c.int) -> [^]u8 ---
	sqlite3_column_blob :: proc(s: ^Stmt, i: c.int) -> rawptr ---
	sqlite3_column_bytes :: proc(s: ^Stmt, i: c.int) -> c.int ---
	sqlite3_column_int64 :: proc(s: ^Stmt, i: c.int) -> i64 ---
	sqlite3_column_double :: proc(s: ^Stmt, i: c.int) -> f64 ---
	sqlite3_column_type :: proc(s: ^Stmt, i: c.int) -> c.int ---
	sqlite3_last_insert_rowid :: proc(db: ^Sqlite) -> i64 ---
	sqlite3_changes :: proc(db: ^Sqlite) -> c.int ---
	sqlite3_reset :: proc(s: ^Stmt) -> c.int ---
	sqlite3_busy_timeout :: proc(db: ^Sqlite, ms: c.int) -> c.int ---
	sqlite3_get_autocommit :: proc(db: ^Sqlite) -> c.int ---
	sqlite3_column_count :: proc(s: ^Stmt) -> c.int ---
	sqlite3_blob_open :: proc(db: ^Sqlite, schema, table, column: cstring, row: i64, flags: c.int, blob: ^^Blob_Handle) -> c.int ---
	sqlite3_blob_bytes :: proc(blob: ^Blob_Handle) -> c.int ---
	sqlite3_blob_read :: proc(blob: ^Blob_Handle, data: rawptr, n: c.int, offset: c.int) -> c.int ---
	sqlite3_blob_close :: proc(blob: ^Blob_Handle) -> c.int ---
}
