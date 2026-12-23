use ../lib.nu *

# Pasted text is a note, notes agents make can be written in, and an agent's write between two saves
# of one edit isn't lost without saying so.
start
let page = project Notes
open-project Notes
def html [] { sql "SELECT html FROM frames WHERE kind = 'note' ORDER BY id DESC LIMIT 1" }

steps "clip:Bring <milk> & bread" wait:200 key:cmd+v wait:300 idle | ignore
expect (html) "Bring &lt;milk&gt; &amp; bread</p>" "pasted text didn't make a note"
steps key:cmd+z idle | ignore
if (sql "SELECT count(*) FROM frames WHERE kind = 'note'") != 0 { fail "undo didn't take the pasted note away" }

let note = "# Plan\n\nFirst **bold** words\n\n- one item that is long enough to wrap to a second line in a note of this width, so its words hang under each other\n- two" | cli note $page - | id note
steps wait:300 fit idle | ignore
steps click:720,500 wait:600 dbl:720,500 idle | ignore
expect (steps status) "editing text of" "a double-click didn't edit an agent's note"
steps key:cmd+down key:enter type:three $"shot:(out)/agent-note.png" key:escape idle | ignore
expect (cli html $note) "•  two<br>•  three</p>" "a list in an agent's note didn't go on"

steps key:t click:300,700 type:Mine wait-real:1200 idle | ignore
let mine = sql "SELECT id FROM frames WHERE name = 'Mine'" | into string
cli text $mine $"($mine)-1" Agent | ignore
steps type:s wait-real:1200 key:escape idle | ignore
expect (html) "Mines</p>" "the text typed after an agent's write was lost"
expect (steps status) "Kept yours" "nothing said the agent's change was overwritten"
