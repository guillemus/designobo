use ../lib.nu *

# What an agent writes is what typing it makes: one text, edited like any other note.
start
let page = project Notes
let note = cli note $page '# Plan\n\nFirst line\n- one\n- two\n### 2a Later\n= Yes\n> aside' | id note
let html = cli html $note
if ($html | split row "<p " | length) != 2 { fail "an agent's note isn't one text" }
expect $html '<p id="' "no text"
expect $html 'data-lists style="margin: 0; font: 400 56px/1.5 Inter; color: #7b7d82; white-space: pre-wrap; overflow-wrap: anywhere">' "it isn't styled as a note written by hand"
expect $html 'font-size: 134px">Plan</span><br><br>First' "a heading, or the blank line after it"
expect $html '<br>•  one<br>•  two<br>' "a list"
expect (sql "SELECT name FROM frames WHERE id = ?" ($note | into int)) "Plan" "its name"

open-project Notes
steps deselect $"camon:($note)-0,0.5" idle $"select:($note)-0" idle key:enter key:cmd+down key:enter "type:- mine" key:enter type:more key:escape idle $"shot:(out)/edited.png" | ignore
let edited = cli html $note
expect $edited '•  mine<br>•  more</p>' "a list typed after an agent's lines"
expect $edited '134px">Plan</span>' "editing changed the agent's lines"

# Rewritten, a note keeps its size, whoever wrote it.
steps deselect cam:0,3000,1 key:t click:600,300 type:Mine key:escape idle | ignore
let mine = sql "SELECT id FROM frames WHERE name = 'Mine'" | into string
cli edit-note $mine '# New\nwords' | ignore
expect (cli html $mine) "400 20px/1.5" "edit-note changed the size of a note"
expect (cli html $mine) "width: 560px" "edit-note changed the width of a note"

# What can't be typed stands between the texts, in order.
let mixed = cli note $page 'Before\n| A | B |\n| 1 | 2 |\nAfter\n---\nLast' | id note
let parts = cli tree $mixed
expect $parts '"Table"' "the table"
if (cli html $mixed | split row "data-lists" | length) != 4 { fail "the texts around a table and a rule" }

# More than one text holds goes on in another.
let long = 1..220 | each {|n| $"# Heading ($n)" } | str join "\n" | cli note $page - | id note
if (cli html $long | split row "data-lists" | length) < 3 { fail "a long note is still one text" }
