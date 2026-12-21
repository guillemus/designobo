# Arrow routes are kept between frames. After each change they must match routes worked out afresh,
# which a trip to another zoom forces.
use ../lib.nu *

const view = "cam:0.5,0.5,0.6"

def check [what: string, before: string] {
    let kept = $"(out)/($what)-kept.png"
    let fresh = $"(out)/($what)-fresh.png"
    steps $view wait:300 idle $"shot:($kept)"
    steps cam:0.5,0.5,0.3 idle $view wait:300 idle $"shot:($fresh)"

    if (differing-px $before $kept "") == "0" { fail $"($what) changed nothing on the canvas" }
    let stale = differing-px $kept $fresh ""
    if $stale != "0" { fail $"($what) left stale arrows: ($stale) px" }
    $kept
}

start
let page = project Arrows
let a = frame $page A 300 200
let b = frame $page B 300 200
let c = frame $page C 300 200
cli move $a -x 0 -y 0
cli move $b -x 700 -y 0
cli move $c -x 700 -y 500
let first = cli arrow $a $b -label First -color red | id arrow
cli arrow $a $c -label Second | ignore
open-project Arrows
steps focus-mode:off $view wait:300 idle $"shot:(out)/start.png"
mut last = $"(out)/start.png"

cli move $b -x 700 -y 200
$last = check outside-move $last

cli edit-arrow $first -label Renamed
$last = check edit-label $last

cli arrow $b $c -label Third | ignore
$last = check add-arrow $last

cli delete-arrow $first
$last = check delete-arrow $last

steps $"select:($a)-0" key:shift+down key:shift+down key:shift+down idle
$last = check nudge $last

steps key:cmd+z idle
$last = check undo $last

# While the mouse is held nothing is saved yet, but the arrows already follow.
let held = $"(out)/held.png"
let dropped = $"(out)/dropped.png"
steps press:930,630 wait:100 glide:860,660 wait:100 glide:800,690 wait:300 $"shot:($held)" release wait:300 idle $"shot:($dropped)"
let lagging = differing-px $held $dropped "[1050x1300+600+200]"
if $lagging != "0" { fail $"arrows lagged behind a held drag: ($lagging) px" }
$last = check drag $last

steps $"select:($c)-0" key:delete idle
$last = check delete-frame $last
