use ../lib.nu *

# An image given by a file path is copied in, so deleting the file leaves the design's image drawn.
start
let page = project Fuzz

def swatch [name: string, colour: string] {
    let file = $"(out)/($name).png"
    ^magick -size 40x20 $"xc:($colour)" $file
    $file
}

let red = swatch red red
let green = swatch green lime
let blue = swatch blue blue
let yellow = swatch yellow yellow

let a = frame $page A 200 100
cli write $a $'<img src="($red)" width="200" height="100" style="display:block">' | ignore
let b = frame $page B 200 100
cli write $b $'<img src="file://($green)" width="200" height="100" style="display:block">' | ignore
let c = frame $page C 200 100
cli write $c $"<div style='width:200px;height:100px;background-image:url\(($blue));background-size:cover'></div>" | ignore
let d = frame $page D 200 100
cli write $d '<div style="width:200px;height:100px"></div>' | ignore
cli styles $d $"($d)-1" $"background-image: url\(($yellow)\); background-size: cover" | ignore

let bad = frame $page Bad 200 100
let missing = cli write $bad '<img src="/no/such/file.png" width="20" height="10">'
expect $missing "can't read" "a missing image file gave no reason"

for file in [$red $green $blue $yellow] { rm $file }

let stored = open (db) | query db "SELECT html FROM frames WHERE id IN (?, ?, ?, ?)" -p [$a $b $c $d]
for html in $stored.html {
    expect-not $html (out) "a stored design still points at a file"
    expect $html "image:" "the image wasn't copied into the database"
}

open-project Fuzz
steps idle:10 $"shot:(out)/x.png"
for colour in ['r>0.95 && g<0.05 && b<0.05' 'r<0.05 && g>0.95 && b<0.05' 'r<0.05 && g<0.05 && b>0.95' 'r>0.95 && g>0.95 && b<0.05'] {
    if (count-px $"(out)/x.png" $colour) < 1000 {
        fail $"an image wasn't drawn after its file was deleted \(($colour))"
    }
}
