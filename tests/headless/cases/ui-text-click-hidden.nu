use ../lib.nu *

start
let page = project Fz
let id = frame $page Frame
cli write $id '<div data-name="Card" style="padding:24px;background:#eef;width:352px"><p data-name="Title" style="margin:0;font:20px Inter">Hello</p></div>'
cli text $id $"($id)-2" ("Lorem ipsum " | repeat 400)
open-project Fz
steps camon:1,0.5 idle frame:Frame idle dbl:@node:Title^ dbl:@node:Title^ dbl:@node:Title^ wait:300 type:zq wait:300 $"shot:(out)/editing.png"
expect (steps status) "editing text of" "double-clicking the text didn't start editing it"
steps click:@node:Title wait:300 idle
expect-not (steps status) "editing text of" "a click on text the frame hides didn't end editing"
expect (cli html $id) zq "the typed text wasn't saved when editing ended"
