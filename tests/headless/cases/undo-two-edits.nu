use ../lib.nu *

# The second undo of two edits to one frame used to find the frame changed by the first undo.
start
let page = project Fuzz
let id = frame $page Zed 600 400
open-project Fuzz
steps frame:Zed idle click:@Opacity key:cmd+a "type:30" key:enter idle
steps click:@Name key:cmd+a "type:Renamed" key:enter idle

steps key:cmd+z wait:100 idle
steps key:cmd+z wait:100 idle
expect (steps status) "undo 0, redo 2" "undoing two edits of a frame clashed"
expect-not (cli html $id) "opacity" "undo didn't take back the opacity"
expect (cli ls Fuzz) '"Zed"' "undo didn't take back the rename"

steps key:cmd+shift+z wait:100 idle
steps key:cmd+shift+z wait:100 idle
expect (steps status) "undo 2, redo 0" "redoing two edits of a frame clashed"
expect (cli html $id) "opacity" "redo didn't bring the opacity back"
expect (cli ls Fuzz) '"Renamed"' "redo didn't bring the rename back"
