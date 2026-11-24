use ../lib.nu *

start
let page = project Fz
let id = frame $page Frame
cli write $id '<div data-name="Card" style="padding:24px;background:#eef"><p data-name="Title" style="margin:0;font:20px Inter">Hello world</p></div>'
open-project Fz
let before = cli ls Fz | grep $"frame ($id)"
steps down:880,650 wait:300 glide:900,670 wait:300 glide:960,710 wait:500 key:esc wait:500 up:960,710 idle
let after = cli ls Fz | grep $"frame ($id)"
let at = $before | parse -r '(?<at>at [-0-9.]*,[-0-9.]*)' | get at.0? | default ""
expect $after $at $"Esc during a drag should put the frame back: ($before) -> ($after)"
