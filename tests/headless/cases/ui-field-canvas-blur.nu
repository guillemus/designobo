use ../lib.nu *

# A value typed in the inspector and left by a click on the canvas is kept by the layer it was typed
# for, though the click selects something else or nothing.
start
let page = project Fz
let id = frame $page Frame 400 300
let other = frame $page Other 200 100
cli write $id '<div data-name="Box" style="width:100px;height:100px;background:#fc0"></div>' | ignore
cli write $other '<div style="width:200px;height:100px;background:#0cf"></div>' | ignore
open-project Fz
let select_box = [frame:Frame idle click:@node:Box click:@node:Box idle]

steps ...$select_box click:@Width idle key:cmd+a type:120 idle click:@frame:Other idle | ignore
expect (cli html $id) "120px" "the width typed wasn't kept when a click on another frame left its field"
expect (steps status) $"selection: ($other)-0" "the click that left the field didn't select the other frame"

steps ...$select_box click:@Height idle key:cmd+a type:130 idle click:985,760 idle | ignore
expect (cli html $id) "130px" "the height typed wasn't kept when a click on the empty canvas left its field"
expect (steps status) "selection: \n" "the click on the empty canvas that left the field didn't deselect"

steps ...$select_box click:@Width idle key:cmd+a type:150 key:escape idle click:985,760 idle | ignore
expect-not (cli html $id) "150px" "a width undone with Escape was kept when the canvas was clicked"
steps key:cmd+z idle | ignore
expect (cli html $id) "120px" "undo didn't take back the height kept by a click on the canvas"
expect-not (cli html $id) "130px" "undo didn't take back the height kept by a click on the canvas"
