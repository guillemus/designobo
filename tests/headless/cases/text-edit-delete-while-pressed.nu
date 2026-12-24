use ../lib.nu *

# Text deleted with the mouse button still down: the press was past what is left of the text.
start
let page = project Fz
let id = frame $page Frame
cli write $id '<p data-name="Title" style="margin:40px;font:40px Inter">Hello world</p>'
open-project Fz
steps frame:Frame idle dbl:@node:Title dbl:@node:Title wait:600 | ignore
expect (steps status) "editing text of" "double-clicking the text didn't start editing it"

steps press:950,350 wait:100 key:backspace wait:100 key:cmd+c wait:100 | ignore
if not (alive) { abort "copying after deleting with the button held killed the app" }
steps key:backspace wait:100 | ignore
if not (alive) { abort "deleting twice with the button held killed the app" }

steps release: | ignore
steps type:Bye key:escape idle | ignore
expect (cli html $id) "Hello worBye" "the text isn't what was typed"

# In the middle of the text, what follows the caret isn't selected by the pointer over it.
steps dbl:@node:Title wait:600 press:@node:Title wait:100 key:backspace wait:200 key:backspace wait:200 release: | ignore
steps type:X key:escape idle | ignore
expect (cli html $id) "Hello XrBye" "deleting twice in the middle didn't delete two letters"
