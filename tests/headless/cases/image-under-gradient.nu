use ../lib.nu *

# A photo under a gradient stays while other screens change, and no other screen's image takes its
# place.
def picture [name: string, color: string] {
    let file = $"(out)/($name).png"
    ^magick -size 40x30 $"xc:($color)" $file
    $file
}
def shot [name: string] {
    let file = $"(out)/($name).png"
    steps idle:10 $"shot:($file)" | ignore
    {red: (count-px $file [240 0 0] [255 15 15]), blue: (count-px $file [0 0 240] [15 15 255])}
}

start
let page = project Photos
let photo = frame $page Photo 400 300
let other = frame $page Other 400 300
let third = frame $page Third 400 300
let red = picture red "#ff0000"
let blue = picture blue "#0000ff"
cli write $photo $"<div style=\"width:400px;height:300px;background:linear-gradient\(transparent,transparent),url\('($red)') center/cover\"></div>" | ignore
open-project Photos
let before = shot before
if $before.red < 10000 { abort $"the photo wasn't drawn at first \(($before.red) red pixels)" }

for i in 1..5 {
    cli write $other $"<p style=\"margin:0\">Change ($i)</p>" | ignore
    steps wait:600 | ignore
}
let after = shot after
if $after.red < $before.red * 0.9 { fail $"the photo went away after another screen changed \(($before.red) red pixels, then ($after.red))" }

cli write $third $"<div style=\"width:400px;height:300px;background:url\('($blue)') center/cover\"></div>" | ignore
steps wait:600 | ignore
let last = shot last
if $last.red < $before.red * 0.9 { fail $"the photo isn't drawn once a third screen has an image \(($last.red) red pixels)" }
if $last.blue > $before.red * 1.1 { fail $"the photo's screen shows the third screen's image \(($last.blue) blue pixels, one screen is ($before.red))" }
