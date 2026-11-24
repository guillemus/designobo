use ../lib.nu *

start
let page = project Fuzz
let id = frame $page Short
open-project Fuzz
cli rename $id $"($id)-0" ("A" | repeat 1000000)
let took = steps wait:500 idle:5 | took
if $took >= 4500 { fail $"the app never settled after the rename \(($took) ms)" }
