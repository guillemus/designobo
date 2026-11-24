use ../lib.nu *

start
let page = project Fuzz
let a = frame $page A
let b = frame $page B
let arrow = cli arrow $a $b | id arrow
if (cli-ok edit-arrow $arrow -to 9001) { fail "edit-arrow -to 9001 (no such frame) was accepted" }
if (cli-ok edit-arrow $arrow -to $a) { fail "edit-arrow -to its own from frame was accepted" }
if (cli-ok edit-arrow $arrow -from 0 -to -1) { fail "edit-arrow -from 0 -to -1 was accepted" }
open-project Fuzz
