# Jumping to a frame of another project shows it, even when the project opens before its frames
# have loaded. The page's first frame loads last, and without the kept cards they all load late.
use ../lib.nu *

def expect-shown [what: string, target: string] {
    let state = steps wait:500 idle status
    let camera = $state | parse -r 'camera (?<x>[-\d.]+),(?<y>[-\d.]+) zoom (?<zoom>[\d.]+)' | into float x y zoom | get 0
    let frame = $state | parse -r '  \S+ at (?<x>[-\d]+),(?<y>[-\d]+) size (?<w>\d+)x(?<h>\d+)' | into float x y w h | get 0?
    let window = $state | parse -r 'window (?<w>\d+)x(?<h>\d+)' | into float w h | get 0
    expect $state $"selection: ($target)-0" $"($what) didn't select the frame"
    if $frame == null {
        fail $"($what) left the frame unloaded"
        return
    }

    let x = ($frame.x + $frame.w / 2 - $camera.x) * $camera.zoom / $window.w
    let y = ($frame.y + $frame.h / 2 - $camera.y) * $camera.zoom / $window.h
    if $x < 0.3 or $x > 0.7 or $y < 0.3 or $y > 0.7 {
        fail $"($what) left the frame off centre, at ($x),($y) of the window"
    }
}

def forget-cards [] { ^sqlite3 -cmd ".timeout 5000" $"(db).views" "DELETE FROM frame_cards" | ignore }

start
let page = project Library
let project_id = sql "SELECT id FROM projects WHERE name = ?" Library
let target = cli new-frame $page Zebra -x 0 -y 9000 -w 400 -h 300 | id frame
for i in 1..200 {
    cli new-frame $page $"Part ($i)" -x ($i * 600 | into string) -y 0 -w 400 -h 300 | ignore
}
project Elsewhere | ignore

open-project Elsewhere
forget-cards
steps key:cmd+k type:Zebra key:enter
expect-shown "a first visit" $target

for round in 1..3 {
    steps cam:0.9,0,1 wait:1500 idle
    open-project Elsewhere
    forget-cards
    steps key:cmd+k type:Zebra key:enter
    expect-shown $"search, round ($round)," $target
}

steps cam:0.9,0,1 wait:1500 idle
open-project Elsewhere
forget-cards
steps $"link:designobo:($project_id):($page):($target)"
expect-shown "a link" $target
