use ../lib.nu *

# Notes written by hand: made by a click, saved while typing, undone as one step, gone when left empty.
start
let page = project Notes
open-project Notes
def notes [] { sql "SELECT count(*) FROM frames WHERE kind = 'note'" }
def html [] { sql "SELECT html FROM frames WHERE kind = 'note' ORDER BY id DESC LIMIT 1" }

steps key:t click:700,300 idle | ignore
expect (steps status) "editing text of" "T and a click didn't start a note"
steps key:escape idle | ignore
if (notes) != 0 { fail "a note left empty stayed" }
expect (steps status) "undo 0" "a note left empty left an undo step"

steps dbl:700,300 "type:Shopping list" wait-real:1200 idle | ignore
expect (steps status) "editing text of" "double-clicking the bare canvas didn't start a note"
expect (html) "Shopping list" "the note wasn't saved while typing"
expect (sql "SELECT name FROM frames WHERE kind = 'note'") "Shopping list" "the note isn't named after its text"

steps key:enter "type:- Milk" key:enter type:Bread key:enter key:enter type:After | ignore
steps wait-real:1200 idle | ignore
expect (html) "Shopping list<br>•  Milk<br>•  Bread<br>After" "the list didn't go on or end"
steps key:enter "type:1. One" key:enter type:Two key:enter type:Three | ignore
steps key:up key:up key:cmd+right key:enter type:New key:escape idle | ignore
expect (html) "1. One<br>2. New<br>3. Two<br>4. Three" "the numbers don't go on"
expect (steps status) "undo 1, redo 0" "writing a note isn't one undo step"
steps $"shot:(out)/note.png" key:cmd+z idle | ignore
if (notes) != 0 { fail "undo didn't take the note away" }
steps key:cmd+shift+z idle | ignore
expect (html) "4. Three" "redo didn't bring the note back"
