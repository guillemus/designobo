use ../lib.nu *

start
let page = project Fuzz
let id = frame $page Short
open-project Fuzz
cli rename $id $"($id)-0" ("A" | repeat 1000000)
steps wait:500
if not (settles) { fail "the app never settled after the rename" }
