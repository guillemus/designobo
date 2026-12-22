use ../lib.nu *

# Screens another process adds are drawn: on a page that was empty, which is then fitted, and in one
# write with a change of the paint order.
start
let page = project Adds
def reds [] {
    steps wait:300 idle:10 $"shot:(out)/x.png" | ignore
    count-px $"(out)/x.png" [243 0 0] [255 12 12]
}

open-project Adds
let first = frame $page First 400 200
cli styles $first $"($first)-0" "background:#f00" | ignore
let alone = reds
if $alone < 100000 { fail $"the first screen of an empty page wasn't fitted \(($alone) red pixels)" }

let other = frame $page Other 400 200
steps "camfit:0.5,0.5,0.5" | ignore
let before = reds
^sqlite3 (db) $"
    BEGIN IMMEDIATE;
    UPDATE counters SET value = value + 1 WHERE name = 'rev';
    INSERT INTO frames \(id, page, name, x, y, position, html, next_id, updated_at, rev, kind)
    SELECT 90001, page, 'Fresh', 0, 300, 90001, replace\(html, 'id=\"($first)-', 'id=\"90001-'), next_id, 0, rev, kind
    FROM frames WHERE id = ($first);
    UPDATE frames SET position = 99999 WHERE id = ($first);
    COMMIT;"
let after = reds
if $after < $before * 1.8 { fail $"a screen added with a reorder isn't drawn \(($before) red pixels, then ($after))" }
