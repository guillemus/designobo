use ../lib.nu *

# Headings, bold and italic in a note, undo of the typing, and formats that survive another edit.
start
let page = project Notes
open-project Notes
def html [] { sql "SELECT html FROM frames WHERE kind = 'note' ORDER BY id DESC LIMIT 1" }

steps key:t click:700,300 "type:# Title" wait-real:1200 idle | ignore
expect (html) '<span style="font-weight: 650; font-size: 48px">Title</span></p>' "# didn't make a heading"
steps key:escape idle key:enter key:cmd+right "type:s" key:enter type:Body key:escape idle | ignore
expect (html) '<span style="font-weight: 650; font-size: 48px">Titles</span>' "editing a heading lost its format"
expect (html) 'Body</p>' "the line after a heading isn't body text"
expect-not (html) 'Body</span>' "the line after a heading isn't body text"

steps key:enter key:cmd+down type:x key:cmd+b type:bold key:cmd+b type:y key:shift+left key:cmd+i key:escape idle | ignore
expect (html) 'Bodyx<span style="font-weight: 700">bold</span><span style="font-style: italic">y</span></p>' "bold and italic"

let before = html
steps key:enter key:cmd+down "type:z" key:cmd+z idle wait-real:1200 | ignore
expect (steps status) "editing text of" "undoing the typing ended the edit"
if (html) != $before { fail "undo of the typing left something" }
steps key:cmd+shift+z key:cmd+z key:cmd+shift+z key:escape idle | ignore
expect (html) 'yz' "redo of the typing"
steps $"shot:(out)/format.png" | ignore

# Pasted text is a note; a copied reference still pastes frames.
steps key:cmd+z key:cmd+z key:cmd+z key:cmd+z idle | ignore
if (sql "SELECT count(*) FROM frames WHERE kind = 'note'") != 0 { fail "undoing it all left a note" }
