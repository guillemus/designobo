# A translucent card fades as one layer at every zoom, live and as a picture: its child shows faded
# blue, never the purple of the child blended over the card's red.
use ../lib.nu *

start
let page = project Fade
let id = cli new-frame $page Card -w 400 -h 200 -styles 'background: #fff' | id frame
cli write $id '<div style="margin: 20px; padding: 20px; background: #ef4444; opacity: 0.5"><div style="height: 120px; background: #2563eb"></div></div>'
open-project Fade
let index = layer-index $id
if $index == null {
    abort "the card isn't on the page"
}

def near [file: string, r: int, g: int, b: int] {
    let rgb = [$r $g $b]
    count-px $file ($rgb | each { $in - 9 }) ($rgb | each { $in + 9 })
}

steps focus-mode:off
for zoom in [0.1 0.25 1] {
    let shot = $"(out)/($zoom).png"
    steps $"camon:($index),($zoom)" wait:100 idle $"shot:($shot)"
    let faded = near $shot 146 177 245
    let purple = near $shot 142 130 198
    if $faded == 0 or $purple != 0 {
        fail $"at zoom ($zoom): ($faded) faded blue px, ($purple) purple px"
    }
}
