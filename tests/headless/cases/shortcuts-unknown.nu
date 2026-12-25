use ../lib.nu *

fixture shortcuts-unknown {
    project Garden | ignore
    open (db) | query db "INSERT INTO prefs (key, value) VALUES ('shortcuts', 'Future_Command=cmd+j\n')"
}
start shortcuts-unknown
open-project Garden
steps key:cmd+/ wait:200 "click:@Record the shortcut of Search projects, pages and notes" wait:200 key:cmd+j wait:1800 | ignore
let saved = sql "SELECT value FROM prefs WHERE key = 'shortcuts'"
expect $saved "Search=cmd+j" "the recorded shortcut saves"
expect $saved "Future_Command=cmd+j" "commands from a newer build survive"
