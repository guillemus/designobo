use ../lib.nu *

start
let page = project Fuzz
let id = frame $page Emoji 400 100
cli write $id '<p style="font:40px Inter;margin:0">😀 👍 ❤️</p>'
open-project Fuzz
steps cam:0.5,0.5,1 idle $"shot:(out)/x.png"
let count = magenta $"(out)/x.png"
if $count != 0 { fail $"emoji drew ($count) magenta pixels" }
