# Pressing a project's card on the dashboard reads its frames ahead. Letting go elsewhere opens
# nothing, letting go on it shows them, also when one changed while the card was held.
use ../lib.nu *

start
let page = project Library
let target = frame $page Zebra
project Elsewhere | ignore
steps home wait:300 idle "press:@project:Library" wait:200 move:5,5 wait:100 release wait:300 idle | ignore
expect (steps status) "at dashboard" "letting go outside the card opened it"

steps "press:@project:Library" wait:200 | ignore
"<div style='width:400px;height:300px;background:#fa00fa'></div>" | cli write $target | ignore
steps release wait:500 idle | ignore
expect (steps status) 'at project "Library"' "letting go on the card didn't open it"
let shot = $"(out)/open.png"
steps $"shot:($shot)" | ignore
if (magenta $shot) < 1000 { fail "the page shows what the frame was when the card was pressed" }
