# A blurred text shadow is kept drawn between frames: it must still follow its text through edits,
# undo and zooms, with enough of them that they take several frames to draw.
use ../lib.nu *

start
let page = project Shadows
let id = cli new-frame $page Card -w 800 -h 600 -styles 'background: #fff' | id frame
let shadow = "text-shadow: 0 0 8px #f0f, 0 0 8px #f0f"
let labels = 1..40 | each { $"<p style=\"margin: 0; ($shadow)\">Label ($in)</p>" } | str join
cli write $id $"<div style=\"padding: 20px; font: 700 24px Inter; color: #fff; display: flex; flex-wrap: wrap; gap: 14px\"><p data-name=\"Title\" style=\"margin: 0; width: 700px; font-size: 60px; ($shadow)\">A wide title here</p>($labels)</div>"
open-project Shadows
let index = layer-index $id
if $index == null {
    abort "the card isn't on the page"
}
let title = $"($id)-2"

def shadow-px [name: string, ...moves: string] {
    let shot = $"(out)/($name).png"
    steps ...$moves $"shot:($shot)"
    {
        pink: (count-px $shot [200 0 200] [255 190 255])
        green: (count-px $shot [0 200 0] [190 255 190])
    }
}

let settle = [idle wait:300 idle]
steps focus-mode:off $"camon:($index),1"
let first = shadow-px first ...$settle
if $first.pink < 2000 { fail $"only ($first.pink) px of shadow at first" }

cli text $id $title "Hi"
let short = shadow-px short ...$settle
if $short.pink >= $first.pink * 0.95 { fail $"the shadow of the old text is still there: ($short.pink) of ($first.pink) px" }

steps key:cmd+z idle
cli text $id $title "A wide title here"
let again = shadow-px again ...$settle
if ($again.pink - $first.pink | math abs) > 20 { fail $"the text is back, its shadow isn't: ($again.pink) of ($first.pink) px" }

cli styles $id $title "text-shadow: 0 0 8px #0f0, 0 0 8px #0f0"
let green = shadow-px green ...$settle
if $green.green < 300 { fail $"the shadow kept its old color: ($green.green) green px" }

cli styles $id $title "text-shadow:"
let gone = shadow-px gone ...$settle
if $gone.green > 0 { fail $"a removed shadow is still drawn: ($gone.green) green px" }

for zoom in [0.3 0.77 2.5] {
    let moving = shadow-px $"moving-($zoom)" $"camon:($index),($zoom)" "cmdwheel:900,500|2" "cmdwheel:900,500|2"
    if $moving.pink == 0 { fail $"no shadows while zooming at ($zoom)" }

    let still = shadow-px $"still-($zoom)" ...$settle
    if $still.pink == 0 { fail $"no shadows after zooming at ($zoom)" }
}
