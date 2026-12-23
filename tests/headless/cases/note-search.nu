use ../lib.nu *

# ⌘K finds notes by the words in them, and ⇧⌘U links, relinks and unlinks.
start
let page = project Notes
let zebra = cli note $page "Migration\nThe **quokka** crosses at dawn" | id note
let plan = frame $page Plan 300 200
open-project Notes
steps deselect key:cmd+k type:quokka wait:200 "expect:quokka" $"shot:(out)/search.png" key:enter idle | ignore
expect (steps status) $"selection: ($zebra)-0" "the palette didn't find a note by its text"

let hand = "SELECT html FROM frames WHERE kind = 'note' ORDER BY id DESC LIMIT 1"
steps key:t click:420,780 "type:go here" key:shift+alt+left key:cmd+shift+u wait:200 "type:https://x.dev" wait:200 key:enter key:escape idle | ignore
expect (sql $hand) 'go <a href="https://x.dev" style="color: #4078e8; text-decoration: underline">here</a>' "⇧⌘U didn't link the selected text to an address"
steps key:enter key:cmd+right key:left key:cmd+shift+u wait:200 type:Plan wait:200 key:enter key:escape idle | ignore
expect (sql $hand) $":($plan)\" style=\"color: #4078e8; text-decoration: underline\">here</a>" "⇧⌘U in a link didn't change where it goes"
steps key:enter key:cmd+right key:left key:cmd+shift+u wait:200 key:enter key:escape idle | ignore
expect (sql $hand) '>go here</p>' "Remove link left something of the link"
if (sql "SELECT count(*) FROM frame_links") != 0 { fail "a removed link stayed in frame_links" }

# Undo of a link is one step of the typing.
steps key:enter key:cmd+a "clip:https://y.dev" wait:200 key:cmd+v key:cmd+z key:escape idle | ignore
expect (sql $hand) '>go here</p>' "⌘Z didn't undo the link"
