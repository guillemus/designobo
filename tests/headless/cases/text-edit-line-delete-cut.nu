use ../lib.nu *

# Command-Backspace takes the caret's line, also past where an ellipsis cuts the text.
start
let page = project Fz
let id = frame $page Frame
cli write $id '<p data-name="Title" style="margin:40px;width:200px;font:20px Inter;white-space:nowrap;overflow:hidden;text-overflow:ellipsis">One line<br>and another</p>'
open-project Fz
steps frame:Frame idle dbl:@node:Title dbl:@node:Title wait:300 | ignore
expect (steps status) "editing text of" "double-clicking the text didn't start editing it"
steps key:cmd+down key:cmd+backspace key:escape idle | ignore
expect (cli html $id) "One line" "deleting the second line deleted the first too"
