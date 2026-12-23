use ../lib.nu *

# Links in notes: made with [[, by pasting an address and with ⇧⌘U, opened by a click, gone back
# from, listed on their target and broken when it's deleted.
start
let page = project Notes
let plan = frame $page Plan 300 200
cli write $plan '<div style="background: #fff"><p>Plan</p></div>' | ignore
open-project Notes
def notes [] { sql "SELECT count(*) FROM frames WHERE kind = 'note'" }
def html [] { sql "SELECT html FROM frames WHERE kind = 'note' ORDER BY id LIMIT 1" }
def links [] { sql "SELECT group_concat(target) FROM frame_links" | default "" | into string }

steps cam:-400,-600,1 idle key:t click:500,650 "type:See [[" wait:200 | ignore
steps $"shot:(out)/picker.png" type:Plan wait:200 key:enter idle "type: now" wait-real:1200 idle | ignore
expect (html) $":($page):($plan)\" style=\"color: #4078e8; text-decoration: underline\">Plan</a> now</p>" "[[ didn't link the frame, or the link went on"
expect (links) $"($plan)" "the link isn't in frame_links"

# Escape leaves the brackets as they are.
steps key:enter "type:a[[" wait:200 key:escape idle "type:b" idle | ignore
expect (steps status) "a[[b" "escape in the picker didn't go back to writing"

steps key:enter "type:site" key:shift+alt+left "clip:https://example.dev/a?b=1&c=2" wait:200 key:cmd+v key:cmd+right type:. key:escape idle | ignore
expect (html) '<a href="https://example.dev/a?b=1&amp;c=2" style="color: #4078e8; text-decoration: underline">site</a>.' "pasting an address over text didn't link it"

# A new note, made from the picker: one undo step with the rest of the edit.
steps key:enter key:cmd+down key:enter "type:[[" wait:200 "type:Fresh idea" wait:200 key:enter idle key:escape idle | ignore
expect (html) '>Fresh idea</a>' "the new note isn't linked"
if (notes) != 2 { fail "[[ didn't make a new note" }
steps $"shot:(out)/links.png" key:cmd+z idle | ignore
if (notes) != 1 { fail "undo left the note made from the picker" }
steps key:cmd+shift+z idle | ignore
if (notes) != 2 { fail "redo didn't bring back the note made from the picker" }

# A click opens the link, and ⌘[ goes back to where it was clicked.
steps deselect idle click:560,650 idle | ignore
expect (steps status) $"selection: ($plan)-0" "a click on a link didn't open it"
steps $"shot:(out)/linked-from.png" "expect:Linked from" "key:cmd+[" idle | ignore
expect-not (steps status) $"selection: ($plan)-0" "going back stayed on the link's target"

# A drag that starts on the link moves the note.
let y = sql "SELECT y FROM frames WHERE kind = 'note' ORDER BY id LIMIT 1"
steps deselect "drag:560,650>560,700" idle | ignore
expect-not (steps status) $"selection: ($plan)-0" "dragging a link opened it"
if (sql "SELECT y FROM frames WHERE kind = 'note' ORDER BY id LIMIT 1") < $y + 40 { fail "dragging by a link didn't move the note" }
steps key:cmd+z idle | ignore

# While the text is edited a click only moves the caret, and ⌘ opens.
steps dbl:800,650 click:560,650 idle | ignore
expect (steps status) "editing text of" "a click on a link of the edited text opened it"
steps hold:cmd click:560,650 hold: idle | ignore
expect (steps status) $"selection: ($plan)-0" "⌘-click didn't open the link of the edited text"

# Deleted, its links are struck through and say so; undone, they work again.
steps key:backspace idle "key:cmd+[" idle | ignore
steps deselect $"shot:(out)/broken.png" | ignore
let struck = count-px $"(out)/broken.png" [215 60 65] [240 85 90]
if $struck == 0 { fail "a broken link isn't struck through" }
expect (steps click:560,650 wait:100 status) "This link is broken" "a link to a deleted frame didn't say so"
steps key:cmd+z idle deselect click:560,650 idle | ignore
expect (steps status) $"selection: ($plan)-0" "undoing the delete didn't mend the link"

# On a page just opened, before the note was ever selected, the same.
cli delete $plan | ignore
steps home idle | ignore
open-project Notes
steps deselect idle $"shot:(out)/opened.png" | ignore
if (count-px $"(out)/opened.png" [215 60 65] [240 85 90]) == 0 { fail "a broken link isn't struck through when its page opens" }
