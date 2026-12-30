use ../lib.nu *

# While editing text on the canvas, quiet turns after the pointer stops must keep the I-beam
# cursor instead of snapping back to Default, and moving onto a panel must reset it.
start
let page = project Fz
let id = frame $page Frame
cli write $id '<div data-name="Card" style="padding:24px;background:#eef;width:352px"><p data-name="Title" style="margin:0;font:32px Inter">Welcome</p></div>'
open-project Fz
steps frame:Frame idle dbl:@node:Title dbl:@node:Title idle | ignore
expect (steps status) "editing text of" "double-clicking the text didn't start editing it"
expect (steps status) "cursor Text" "cursor wasn't Text after settling over edited text"

steps move:@node:Title wait-real:80 | ignore
expect (steps status) "cursor Text" "a quiet turn reset the Text cursor over edited text"

# Moving straight onto the top bar (outside the canvas) resets the cursor to Default.
steps move:720,16 idle | ignore
expect (steps status) "cursor Default" "moving from edited text onto the top bar left the Text cursor stuck"

# Back over edited text restores Text and keeps it across quiet turns.
steps move:@node:Title wait-real:80 | ignore
expect (steps status) "cursor Text" "moving back over edited text didn't keep the Text cursor"

steps key:escape idle | ignore
expect (steps status) "cursor Default" "ending text edit didn't reset the cursor to Default"
