use ../lib.nu *

# A table shown as a block is refused with what to change, not a crash.
start
let page = project Fz
let written = frame $page Written
let said = cli write $written '<table style="display:block"><tr><td>x</td></tr></table>'
expect $said "table rows and cells go in a table" "a table shown as a block isn't refused clearly"
