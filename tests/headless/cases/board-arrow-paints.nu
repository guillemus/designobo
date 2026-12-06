# Arrows paint on the live canvas, not only in CLI screenshots, and show up when an agent adds one.
use ../lib.nu *

def red [file: string] { count-px $file 'r>0.75 && g<0.45 && b<0.45' }

start
let page = project Arrows
let a = frame $page A 300 200
let b = frame $page B 300 200
open-project Arrows
steps focus-mode:off idle $"shot:(out)/before.png"
let before = red $"(out)/before.png"

cli arrow $a $b -color red | ignore
steps fit wait:100 idle $"shot:(out)/after.png"
let after = red $"(out)/after.png"
if $after - $before < 50 {
    fail $"the arrow drew ($after - $before) red px on the live canvas \(($before) before, ($after) after)"
}
