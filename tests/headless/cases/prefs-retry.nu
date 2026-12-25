use ../lib.nu *

# While reads fail, writes still go through. No trial or shortcut write should be attempted.
fixture prefs-retry {
    project Garden | ignore
    ^sqlite3 (db) "
        INSERT OR REPLACE INTO prefs(key, value) VALUES
            ('shortcuts', 'Future_Command=cmd+h' || char(10) || 'Duplicate=cmd+j'), ('first_seen', '12345'), ('license_checked', '0');
        ALTER TABLE prefs RENAME TO saved_prefs;
        CREATE VIEW prefs AS SELECT key,
            CASE WHEN key IN ('shortcuts', 'first_seen', 'license_checked')
                THEN abs(-9223372036854775808) ELSE value END AS value
            FROM saved_prefs;
        CREATE TRIGGER save_pref INSTEAD OF INSERT ON prefs BEGIN
            INSERT OR REPLACE INTO saved_prefs(key, value) VALUES (NEW.key, NEW.value);
        END;"
}
start prefs-retry
if (cli-ok license) { fail "license accepted an unreadable preference" }
open-project Garden
steps key:cmd+/ wait:200 "click:@Record the shortcut of Search projects, pages and notes" wait:200 key:cmd+j wait:1800 | ignore
if (sql "SELECT value FROM saved_prefs WHERE key = 'first_seen'") != "12345" { fail "trial restarted after a read error" }
if (sql "SELECT value FROM saved_prefs WHERE key = 'shortcuts'") != "Future_Command=cmd+h\nDuplicate=cmd+j" { fail "shortcuts were overwritten" }
^sqlite3 (db) "DROP VIEW prefs; ALTER TABLE saved_prefs RENAME TO prefs;"
let conflict = steps "click:@Close" wait:200 key:cmd+/ wait:200 "click:@Record the shortcut of Search projects, pages and notes" wait:200 key:cmd+j wait:1800 snapshot
expect $conflict "“Duplicate” has it" "the recorder checks the recovered owner"
expect (sql "SELECT value FROM prefs WHERE key = 'shortcuts'") "Duplicate=cmd+j" "the owner keeps its key until Replace"
steps "click:@button:Replace" wait:200 | ignore
let saved = sql "SELECT value FROM prefs WHERE key = 'shortcuts'"
expect $saved "Search=cmd+j" "shortcut editing recovers after a read error"
expect $saved "Future_Command=cmd+h" "retry reads the original shortcuts"
