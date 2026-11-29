use ../lib.nu *

start
let page = project Fz
frame $page Frame
open-project Fz
steps "click:@New page" idle
let before = steps status | grep '^camera'
steps key:shift+1 wait:300 key:shift+1 wait:300 key:shift+1 wait:300 idle
let after = steps status | grep '^camera'
expect (steps status) "2 pages" "the new page wasn't added"
if $before != $after { fail $"fit on an empty page moved the camera: ($before) -> ($after)" }
