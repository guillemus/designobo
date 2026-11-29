use ../lib.nu *

$env.HEADLESS_STEP_TIMEOUT = 5
start
let page = project Fuzz
let a = frame $page A
cli new-frame $page Inf -x inf -y 0
cli new-frame $page Nan -x nan -y 0
cli move $a -x -inf -y 0
cli move $a -x nan -y 0
open-project Fuzz
steps fit
let camera = steps status | grep '^camera'
expect-not $camera Inf $"the camera is infinite after fit: ($camera)"
expect-not $camera NaN $"the camera is NaN after fit: ($camera)"
