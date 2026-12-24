use ../lib.nu *

# A database at a version nothing writes is refused with a message, not run into.
start
let odd = $"(out)/odd.db"
^sqlite3 (db) $"VACUUM INTO '($odd)'"
^sqlite3 $odd "PRAGMA user_version = -1"
let said = with-env {HL_DB: $odd} { cli ls }
expect-not $said "out of range" $"ls ran into the version: ($said)"
