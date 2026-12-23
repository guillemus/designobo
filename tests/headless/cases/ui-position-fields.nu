use ../lib.nu *

# Frames and notes are moved by dragging, so the panel has X and Y only for the layers in a
# frame: fields for one placed by hand, and numbers to read for one that layout places.
start
let page = project Notes
let card = frame $page Card 400 300
cli write $card '<div style="width: 50px; height: 50px; background: #00ff00"></div><div style="position: absolute; left: 100px; top: 20px; width: 60px; height: 40px; background: #ff0000"></div>' | ignore
let note = cli note $page Hello | id note
open-project Notes
for id in [$"($card)-0" $"($note)-0" $"($note)-1"] {
    let shown = steps deselect $"select:($id)" idle snapshot
    expect $shown 'field "Width"' $"no panel for ($id)"
    for field in [X Y] { expect-not $shown $'field "($field)"' $"($id) shows ($field)" }
}

let shown = steps deselect $"select:($card)-1" idle snapshot
for field in [X Y] { expect-not $shown $'field "($field)"' $"a layer placed by layout takes a typed ($field)" }
steps "expect:Position" hover:1290,202 wait:900 "expect:Placed by the layout" $"shot:(out)/placed.png" | ignore

steps deselect $"select:($card)-2" idle "click:@X" key:cmd+a type:130 key:enter idle "click:@Y" key:cmd+a type:45 key:enter idle | ignore
expect (cli html $card) "left: 130px; top: 45px" "X and Y of a layer placed by hand"
