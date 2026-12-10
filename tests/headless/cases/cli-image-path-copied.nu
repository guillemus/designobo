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
let drawn = [
    {name: red, low: [243 0 0], high: [255 12 12]}
    {name: green, low: [0 243 0], high: [12 255 12]}
    {name: blue, low: [0 0 243], high: [12 12 255]}
    {name: yellow, low: [243 243 0], high: [255 255 12]}
]
for colour in $drawn {
    if (count-px $"(out)/x.png" $colour.low $colour.high) < 1000 {
        fail $"the ($colour.name) image wasn't drawn after its file was deleted"
    }
}
