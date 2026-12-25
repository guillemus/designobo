# A white frame filled by a scaled instance of a dark screen has no light outline at any zoom: the
# frame's white fill must not show at the edges.
use ../lib.nu *

start
let page = project Edges
let dark = cli new-frame $page Dark -w 1440 -h 900 -x -30000 -y 0 -styles 'background: #1e1f22' | id frame
let id = cli new-frame $page Scaled -w 1080 -h 675 -x 0 -y 0 -styles 'background: #fff; overflow: hidden; position: relative' | id frame
cli write $id '<Dark style="position: absolute; left: 0px; top: 0px; transform: scale(0.75); transform-origin: 0 0"/>'
open-project Edges
let index = layer-index $id
if $index == null or $dark == "" {
    abort "the scaled frame isn't on the page"
}

def light-edge [file: string] {
    let scale = (width $file) // 1440
    let left = 320 * $scale
    let top = 200 * $scale
    # Blocks of dark pixels are the screen; single ones could be anything.
    let dark = block-of-px $file [30 31 34] [30 31 34] 7 $"(1120 * $scale)x(600 * $scale)+($left)+($top)"
    if $dark == null { return none }

    let w = $dark.w + 6
    let h = $dark.h + 6
    let edge = $"($w)x($h)+($left + $dark.x - 3)+($top + $dark.y - 3)"
    $w * $h - (count-px $file [0 0 0] [54 54 54] --crop $edge)
}

steps focus-mode:off move:500,880
for zoom in [0.11 0.17 0.2 0.25 0.34 0.5] {
    let shot = $"(out)/($zoom).png"
    steps $"camon:($index),($zoom)" wait:100 idle $"shot:($shot)"
    let count = light-edge $shot
    if $count != 0 {
        fail $"at zoom ($zoom) the frame's edge has ($count) light pixels"
    }
}
