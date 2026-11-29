use ../lib.nu *

start
let page = project Fuzz
let a = frame $page A
let b = frame $page B
cli arrange $page grid $"($a),($b)" -per-row 100000000000000
cli arrange $page grid $"($a),($b)" -per-row 9223372036854775807
open-project Fuzz
steps status
