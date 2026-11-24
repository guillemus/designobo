use ../lib.nu *

start
let page = project Fuzz
let host = frame $page Host 400 200
let fresh = frame $page Fresh 200 80
cli write $fresh '<div style="background:#0a0;padding:10px"><p style="margin:0">I am Fresh</p></div>'
cli write $host '<div style="padding:20px;background:#ddd"><Fresh/></div>'
open-project Fuzz
cli delete $fresh
let other = frame $page Other 200 80
cli write $other '<div style="background:#f0f;padding:10px"><p style="margin:0">I am Other</p></div>'
steps idle
let layers = steps layers | between '^\d+-0 "Host"' '^\d+-0 "Other"'
expect-not $layers "I am Other" "an instance of a deleted component draws the unrelated frame that took its id"
expect-not $layers "I am Fresh" "an instance of a deleted component still draws its old layers"
