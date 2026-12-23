use ../lib.nu *

# A selected note shows the controls of its text, not those of the frame that holds it.
start
let page = project Notes
let card = frame $page Card 200 100
open-project Notes
steps deselect key:cmd+0 key:t click:560,700 "type:Hello" key:escape idle | ignore
let note = sql "SELECT id FROM frames WHERE kind = 'note'"
let html = "SELECT html FROM frames WHERE kind = 'note'"
steps $"select:($note)-0" idle "expect:Typography" "click:@Font size" key:cmd+a type:32 key:enter idle | ignore
expect (sql $html) "32px" "the size of a selected note didn't change its text"
let shown = steps snapshot
for gone in ["Auto layout" "Corner radius" "Add fill" "Add stroke"] {
    expect-not $shown $gone $"a note shows ($gone)"
}

# Its colour, with a click outside that closes the picker and nothing else.
steps "click:@Pick text color color" wait:200 $"shot:(out)/note.png" | ignore
expect (steps snapshot) "Pick a color from the canvas" "the text's picker didn't open on a selected note"
steps dbl:1000,820 idle | ignore
expect-not (steps snapshot) "Pick a color from the canvas" "a click outside left the picker open"
expect (steps status) $"selection: ($note)-0" "closing the picker deselected the note"
if (sql "SELECT count(*) FROM frames WHERE kind = 'note'") != 1 { fail "closing the picker wrote a note" }
steps click:1000,820 idle | ignore
expect-not (steps status) $"selection: ($note)" "the next click didn't deselect"
