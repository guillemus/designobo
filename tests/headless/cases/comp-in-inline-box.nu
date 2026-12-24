use ../lib.nu *

# A component in an inline box of a line of text draws as itself.
start
let page = project Fz
let dot = frame $page Dot 40 40
cli write $dot '<div style="width:40px;height:40px;background:#ff00ff"></div>' | ignore
let host = frame $page Host
cli write $host '<p style="font:20px Inter">a <span style="display:inline-block"><Dot/></span> b</p>' | ignore
let file = $"(out)/host.png"
cli screenshot $host -o $file | ignore
if (magenta $file) < 1000 { fail $"the component isn't drawn \((magenta $file) of its pixels)" }
