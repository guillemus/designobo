use ../lib.nu *

# fit on a design whose HTML can't be read says so, and doesn't crash on its missing document.
start
let page = project Fuzz
let id = frame $page Card 200 100
let row = $id | into int
cli write $id '<div style="width: 200px; height: 100px"></div>' | ignore
let original = sql "SELECT html FROM frames WHERE id = ?" $row
open (db) | query db "UPDATE frames SET html = html || '<div></div>' WHERE id = ?" -p [$row] | ignore
expect (cli fit $id) $"frame ($id) can't be read as a design" "fit on an unreadable design didn't say why it couldn't fit it"
open (db) | query db "UPDATE frames SET html = ? WHERE id = ?" -p [$original $row] | ignore
