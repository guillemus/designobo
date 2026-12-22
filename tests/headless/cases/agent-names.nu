use ../lib.nu *

# A screen that places a component by its name alone is drawn again when another process adds,
# renames or deletes the frame that settles what the name means.
start
let page = project Names
let host = frame $page Host 400 200
let red = frame $page Other 200 100
let blue = frame $page Spare 200 100
cli styles $red $"($red)-0" "background:#f00" | ignore
cli styles $blue $"($blue)-0" "background:#00f" | ignore

# Through SQL, as the CLI would write the component's id beside its name.
const rev = "rev = (SELECT value FROM counters WHERE name = 'rev')"
def store [change: string] {
    ^sqlite3 (db) $"
        BEGIN IMMEDIATE;
        UPDATE counters SET value = value + 1 WHERE name = 'rev';
        ($change);
        COMMIT;"
}
def name [frame: string, name: string] { store $"UPDATE frames SET name = '($name)', ($rev) WHERE id = ($frame)" }
# What the host shows, the components being far from it.
def placed [] {
    steps wait:300 idle:10 $"shot:(out)/x.png" | ignore
    let file = $"(out)/x.png"
    if (count-px $file [243 0 0] [255 12 12]) > 10000 { return "red" }
    if (count-px $file [0 0 243] [12 12 255]) > 10000 { return "blue" }
    "nothing"
}

store $"UPDATE frames SET x = 9000, y = 9000 WHERE id IN \(($red), ($blue))"
open-project Names
steps $"camon:($host)-0,1" | ignore
store $"UPDATE frames SET html = replace\(html, '</div>', '<Chip></Chip></div>'), ($rev) WHERE id = ($host)"
expect (placed) nothing "the screen placed a component nobody made"

store $"
    INSERT INTO frames \(id, page, name, x, y, position, html, next_id, updated_at, rev, kind)
    SELECT 90001, page, 'Chip', x, y, 90001, replace\(html, 'id=\"($red)-', 'id=\"90001-'), next_id, 0, rev, kind
    FROM frames WHERE id = ($red)"
expect (placed) red "adding a frame didn't draw the screen that places its name"

# Two of a name can't be told apart, so the drawing stays until one goes.
name $blue Chip
expect (placed) red "a second frame of the name took the drawing away"
store "DELETE FROM frames WHERE id = 90001"
expect (placed) blue "deleting one of two frames of a name didn't draw the screen that places it"

name $blue Spare
name $red Chip
expect (placed) red "renaming a frame didn't draw the screen that places its new name"
