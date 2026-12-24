use ../lib.nu *

# A field of the inspector that loses focus: dui reads its text once more at the end of that frame.
# Only the sanitizer build sees it.
start
let page = project Fz
let id = frame $page Frame
cli write $id '<div data-name="Box" style="width:100px;height:100px;background:#fc0"></div>'
open-project Fz
steps frame:Frame idle click:@node:Box click:@node:Box idle | ignore
steps click:@Width idle key:cmd+a type:120 idle click:@Height idle key:cmd+a type:130 key:enter idle | ignore
expect (cli html $id) "120px" "the width typed wasn't kept when its field lost focus"
