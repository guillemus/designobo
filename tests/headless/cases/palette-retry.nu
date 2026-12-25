use ../lib.nu *

start
let page = project Garden
cli note $page "Ledger\ntapir" | ignore
open-project Garden
steps key:cmd+k idle | ignore

# Only the note text query needs html. Restore it without closing the palette.
^sqlite3 (db) "ALTER TABLE frames RENAME COLUMN html TO unavailable"
steps type:tap wait:200 | ignore
^sqlite3 (db) "ALTER TABLE frames RENAME COLUMN unavailable TO html"
let found = steps wait:1200 type:ir wait:200 snapshot
expect $found '"Ledger"' "the same palette retries the note search"
let options = steps key:cmd+a type:ledger wait:200 snapshot | lines | where { $in | str contains 'option "Ledger"' }
if ($options | length) != 1 { fail "retry should list the note exactly once" }
steps key:esc | ignore
