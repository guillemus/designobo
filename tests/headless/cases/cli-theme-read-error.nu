use ../lib.nu *

start
cli theme new Acme | ignore
cli theme set Acme primary "#123456" -dark "#abcdef" | ignore
# Make the SELECT fail while leaving INSERT OR REPLACE available.
^sqlite3 (db) "
    ALTER TABLE theme_vars RENAME TO saved_vars;
    CREATE VIEW theme_vars AS SELECT theme, name, light, abs(-9223372036854775808) AS dark FROM saved_vars;
    CREATE TRIGGER save_var INSTEAD OF INSERT ON theme_vars BEGIN
        INSERT OR REPLACE INTO saved_vars(theme, name, light, dark) VALUES (NEW.theme, NEW.name, NEW.light, NEW.dark);
    END;"
if (cli-ok theme set Acme primary "#654321") { fail "theme set ignored a read error" }
if (cli-ok theme duplicate Acme Copy) { fail "theme duplicate ignored a read error" }
if (sql "SELECT count(*) FROM themes WHERE name = 'Copy'") != 0 { fail "duplicate created an empty theme" }
^sqlite3 (db) "DROP VIEW theme_vars; ALTER TABLE saved_vars RENAME TO theme_vars;"
let saved = cli theme show Acme
expect $saved "--primary: #123456" "the failed command leaves light untouched"
expect $saved "--primary: #abcdef" "the failed command leaves dark untouched"
