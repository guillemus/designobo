use ../lib.nu *

# A note's sides wrap its text and its other handles scale it, for people's notes and agents' alike.
start
let page = project Notes
open-project Notes
def html [note: string] { cli html $note }
def box [id: string] {
    let line = steps $"select:($id)-0" idle status | lines | where { $in | str contains " size " } | get 0
    let parts = $line | str trim | split row " "
    let at = $parts.2 | split row ","
    let size = $parts.4 | split row "x"
    {x: ($at.0 | into int), w: ($size.0 | into int), h: ($size.1 | into int)}
}
steps cam:0,0,1 idle key:t click:500,200 "type:# Big" key:enter "type:one two three four five six seven eight" key:escape key:escape idle | ignore
let note = sql "SELECT id FROM frames WHERE kind = 'note'" | into string
let rect = box $note
let left = 500
let top = 185
let right = $left + $rect.w
let bottom = $top + $rect.h
let middle = $top + $rect.h // 2

steps $"select:($note)-0" idle $"drag:($right),($middle)>($right - 360),($middle)" idle $"shot:(out)/side.png" | ignore
expect (html $note) "width: 200px" "the right side didn't set the width"
expect (html $note) "height: fit-content" "the right side fixed the height"
expect (html $note) "400 20px/1.5" "the right side changed the size of the text"
let tall = (box $note).h
if $tall <= $rect.h { fail "the text didn't wrap" }

steps $"drag:($left),($top + 40)>($left - 100),($top + 40)" idle | ignore
expect (html $note) "width: 300px" "the left side didn't set the width"

steps key:cmd+z idle | ignore
expect (html $note) "width: 200px" "a resize isn't one undo step"
steps $"drag:($left + 100),($top + $tall)>($left + 100),($top + $tall * 2)" idle $"shot:(out)/scaled.png" | ignore
expect (html $note) "400 40px/1.5" "the bottom didn't scale the text"
expect (html $note) "font-size: 96px" "the heading didn't scale with its text"
expect (html $note) "width: 400px" "the width didn't scale with the text"
steps key:cmd+z idle | ignore
expect (html $note) "400 20px/1.5" "undo of the scaling"

# Dragged up by its top left corner, the bottom right stays put.
steps $"drag:($left),($top)>($left - 200),($top - $tall)" idle | ignore
expect (html $note) "400 40px/1.5" "a corner didn't scale the text"
let moved = sql "SELECT x FROM frames WHERE id = ?" ($note | into int)
if $moved != $rect.x - 200 { fail $"the corner across moved: ($moved)" }

# Escape puts it back.
let before = html $note
steps $"press:($left - 200),($top - $tall)" $"move:($left - 260),($top - $tall - 40)" wait:100 key:escape release idle | ignore
if (html $note) != $before { fail "escape didn't cancel the resize" }

# The panel: a width, a size that takes the headings along, and no height.
expect-not (steps $"select:($note)-0" idle snapshot) 'field "Height"' "a note has a height to set"
steps $"select:($note)-0" idle "click:@Font size" key:cmd+a type:30 key:enter idle | ignore
expect (html $note) "400 30px/1.5" "the Size field"
expect (html $note) "font-size: 72px" "the Size field left the heading as it was"
steps "click:@Width" key:cmd+a type:640 key:enter idle | ignore
expect (html $note) "width: 640px" "the Width field"
expect (html $note) "height: fit-content" "the Width field fixed the height"

# A height left from before goes with the next edit.
cli styles $note $"($note)-0" "height: 20px" | ignore
steps wait:300 key:enter key:cmd+down "type: nine" key:escape idle | ignore
expect (html $note) "height: fit-content" "an edit kept a fixed height"

# Neither does one its text got of its own, which kept the words from wrapping.
cli styles $note $"($note)-1" "width: 900px" "height: 500px" | ignore
steps wait:300 deselect $"camon:($note)-0,1" idle $"select:($note)-0" idle "click:@Width" key:cmd+a type:300 key:enter idle | ignore
expect (html $note) "width: 300px" "the width of a note whose text had its own"
expect-not (html $note) "900px" "the text kept its own width"
expect-not (html $note) "500px" "the text kept its own height"

# With the text selected, Width is still the note's.
steps $"select:($note)-1" idle "click:@Width" key:cmd+a type:340 key:enter idle | ignore
expect (html $note) "fit-content; width: 340px" "Width of a note's text didn't set the note's"

# The note tool, dragged, gives the note its width.
steps deselect cam:0,2000,1 key:t "drag:500,300>800,340" "type:Narrow" key:escape idle | ignore
expect (sql "SELECT html FROM frames WHERE name = 'Narrow'") "width: 300px" "dragging with the note tool didn't set the width"

# An agent's note with a table scales whole.
let table = cli note $page "Body\n| A | B |\n| 1 | 2 |" -w 800 | id note
steps wait:300 idle $"camon:($table)-0,0.5" $"select:($table)-0" idle "click:@Width" key:cmd+a type:600 key:enter idle | ignore
expect (html $table) "width: 600px" "the width of a note with a table"

# One line seen from afar still has its sides.
steps deselect cam:0,2,1 key:t click:500,300 "type:one two three four" key:escape idle | ignore
let line = sql "SELECT id FROM frames WHERE name = 'one two three four'" | into string
steps $"camon:($line)-0,0.6" idle | ignore
steps $"select:($line)-0" idle $"drag:(746 + 168),476>(746 + 168 - 252),476" idle $"shot:(out)/line.png" | ignore
expect (html $line) "width: 140px" "the side of a one-line note seen from afar"
expect (html $line) "400 20px/1.5" "the side of a one-line note scaled it"
