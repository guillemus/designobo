use ../lib.nu *

# Deleting a frame deletes its image for good, undo brings it back, and a copied frame pastes with
# its image after an agent deleted the original.
start
let page = project Pictures
let red = $"(out)/red.png"
^magick -size 40x20 xc:red $red

def images [] { sql "SELECT count(*) FROM images" }
let base = images

def red-drawn [what: string] {
    steps fit idle:10 $"shot:(out)/x.png" | ignore
    if (count-px $"(out)/x.png" [243 0 0] [255 12 12]) < 1000 { fail $what }
}

let a = frame $page A 200 100
cli write $a $'<img src="($red)" width="200" height="100" style="display:block">' | ignore
let html = cli html $a
if (images) != ($base + 1) { fail "writing a frame didn't store its image" }

open-project Pictures
steps $"select:($a)-0" key:delete wait:100 idle
if (images) != $base { fail "deleting a frame in the app left its image" }

let fresh = frame $page Fresh 200 100
let said = $html | cli write $fresh "-"
expect $said "no image image:" "an agent wrote an image that's gone"
cli delete $fresh | ignore

steps key:cmd+z wait:200 idle
if (images) != ($base + 1) { fail "undo didn't bring the image back" }
red-drawn "undo brought the frame back without its image"

steps key:cmd+shift+z wait:100 idle
if (images) != $base { fail "redo of the delete left the image" }
steps key:cmd+z wait:200 idle

steps $"select:($a)-0" key:cmd+c wait:100 idle
cli delete $a | ignore
if (images) != $base { fail "an agent deleting a frame left its image" }
steps wait:700 idle
steps key:cmd+v wait:300 idle
if (images) != ($base + 1) { fail "the pasted frame lost its image" }
red-drawn "the pasted frame doesn't draw its image"
