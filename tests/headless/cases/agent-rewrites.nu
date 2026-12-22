use ../lib.nu *

# Screens rewritten from outside are parsed off the main thread, their old drawing up meanwhile: the
# last of a burst wins, one that can't be read keeps the old drawing, and nothing changes under the
# user's typing until it ends.
start
let page = project Agent
let mine = frame $page Mine 400 200
let theirs = frame $page Theirs 400 200
def paint [color: string] { cli styles $theirs $"($theirs)-0" $"background:($color)" | ignore }
def drawn [] {
    steps idle:10 $"shot:(out)/x.png" | ignore
    let file = $"(out)/x.png"
    if (count-px $file [243 0 0] [255 12 12]) > 10000 { return "red" }
    if (count-px $file [0 0 243] [12 12 255]) > 10000 { return "blue" }
    "neither"
}

cli write $mine '<p style="margin:0;font:20px Inter">Original</p>' | ignore
paint "#f00"
open-project Agent
expect (drawn) red "the screen wasn't drawn"

for color in ["#00f" "#f00" "#00f" "#f00" "#00f"] { paint $color }
steps wait:300 | ignore
expect (drawn) blue "the last of a burst of rewrites isn't the one drawn"

steps frame:Mine idle $"dbl:@node:Original" $"dbl:@node:Original" wait:200 key:cmd+a type:Typed | ignore
paint "#f00"
steps fit wait:300 | ignore
expect (drawn) blue "a screen changed while the user was typing"
steps key:escape wait:300 | ignore
steps fit wait:300 | ignore
expect (cli html $mine) Typed "a rewrite of another screen lost the user's typing"
expect (drawn) red "a rewrite held back while typing never came"

let good = sql $"SELECT html FROM frames WHERE id = ($theirs)"
def store [html: string] {
    let quoted = $html | str replace --all "'" "''"
    ^sqlite3 (db) $"
        UPDATE counters SET value = value + 1 WHERE name = 'rev';
        UPDATE frames SET html = '($quoted)', rev = \(SELECT value FROM counters WHERE name = 'rev')
        WHERE id = ($theirs)"
}
store "<div"
steps wait:300 | ignore
expect (drawn) red "a screen that can't be read lost its old drawing"
store ($good | str replace --all --regex '#f00|#ff0000|rgb\(255, 0, 0\)' '#0000ff')
steps wait:300 | ignore
expect (drawn) blue "a screen mended after a broken rewrite isn't drawn"
