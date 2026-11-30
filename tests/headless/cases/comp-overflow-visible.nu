# A component written overflow: hidden stops clipping where its instance writes overflow: visible.
use ../lib.nu *

start
let page = project Overflow
let comp = cli new-frame $page Clipped -w 120 -h 40 -styles 'overflow: hidden; position: relative; background: #ffffff' | id frame
cli write $comp '<div style="position: absolute; left: 100px; top: 20px; width: 60px; height: 40px; background: #ff0000"></div>'
let screen = frame $page Screen 400 200
cli write $screen '<div style="display: flex; gap: 100px; padding: 20px"><Clipped style="overflow: visible"/><Clipped style="overflow-x: visible; overflow-y: visible"/></div>
<div style="padding: 20px"><Clipped/></div>'
let png = $"(out)/screen.png"
cli screenshot $screen -o $png
let scale = (width $png) // 400

let red = {|w, h, x, y|
    let crop = $"($w * $scale)x($h * $scale)+($x * $scale)+($y * $scale)"
    count-px $png 'r>0.9 && g<0.1 && b<0.1' --crop $crop --per ($scale * $scale)
}
for x in [120 340] {
    let count = do $red 60 40 $x 40
    if $count != 2400 { fail $"an overflow: visible instance shows ($count) of 2400 red px at x ($x)" }
}
let count = do $red 60 40 120 120
if $count != 400 { fail $"a plain instance shows ($count) of 400 red px: it should still clip" }
