use ../lib.nu *

# Undoing a delete puts its arrow back without taking the place of an arrow drawn since.
start
let page = project Fuzz
let a = frame $page A 400 300
let b = frame $page B 400 300
let c = frame $page C 400 300
let first = cli arrow $a $b -label FIRST | id arrow
open-project Fuzz
steps click:@tab:Layers click:@layer:A wait:100 key:delete wait:100 idle
let second = cli arrow $b $c -label SECOND | id arrow
if $second == $first { fail "a new arrow took the id of a deleted one" }
steps key:cmd+z release wait:100 idle
let labels = cli arrows $page
expect $labels FIRST "undo didn't put the deleted frame's arrow back"
expect $labels SECOND "undo overwrote an arrow drawn after the delete"
