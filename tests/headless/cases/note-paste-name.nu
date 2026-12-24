use ../lib.nu *

# A pasted note keeps the name its text gives it, also once the frame it was pasted in is over.
start
let page = project Notes
open-project Notes
steps "clip:Bring milk" wait:200 key:cmd+v wait:300 idle | ignore
expect (sql "SELECT name FROM frames WHERE kind = 'note' ORDER BY id DESC LIMIT 1") "Bring milk" "the pasted note wasn't saved under its name"
steps click:@tab:Layers wait:300 idle | ignore
let shown = steps snapshot
expect $shown 'layer "Bring milk" 152,122' "the layers list shows the pasted note under another name"
steps key:cmd+d idle | ignore
expect (sql "SELECT name FROM frames WHERE kind = 'note' ORDER BY id DESC LIMIT 1") "Bring milk" "the copy of a pasted note was saved under another name"
