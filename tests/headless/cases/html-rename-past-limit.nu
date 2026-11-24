use ../lib.nu *

start
let page = project Fuzz
let id = frame $page Big 600 400
$'<div data-name="("n" | repeat 500000)">x</div>' | cli write $id -
cli rename $id $"($id)-0" ("x" | repeat 30000)
if not (cli-ok tree $id) { fail "the frame can't be read after the rename" }
open-project Fuzz
