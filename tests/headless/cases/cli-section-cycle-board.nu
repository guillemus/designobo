use ../lib.nu *

start
let page = project Fuzz
let a = frame $page A
let b = frame $page B
let c = frame $page C
let s1 = cli new-section $page S1 $a | id section
let s2 = cli new-section $page S2 $b | id section
cli move $s1 -in $s2
cli move $s2 -in $s1
cli move $c -x 0 -y 0
with-env {HEADLESS_CLI_TIMEOUT: 5} { cli board $page -o $"(out)/board.png" }
open-project Fuzz
