use ../lib.nu *

# An agent writes to the frame the app has open: the app draws it right away and keeps its undo;
# many agents writing one frame at once lose nothing.
start --seeded
let bin = app

steps $"open:Notes v2 — components;page:Components;fit;idle;select:157-0;key:right;status" | ignore
cli text 160 160-3 "Live from an agent" | ignore
let live = steps $"wait:150;frame:Task card;layers;status"
expect $live '"Live from an agent" (text)' "the open app draws an agent's write right away"
expect $live 'undo 1, redo 0' "and keeps the undo of frames the agent left alone"

let codes = [A B C] | par-each {|agent|
    1..8 | each {|i|
        ^$bin ...(base-flags) --db (db) write 160 $"<i>($agent)($i)</i>" o+e>| complete | get exit_code
    }
} | flatten
if ($codes != (1..24 | each { 0 })) {
    fail $"every agent's write succeeds: ($codes | str join ', ')"
}
let html = cli html 160
let writes = ($html | split row '<i id=' | length) - 1
if $writes != 24 {
    fail $"agents writing one frame at once lost writes: ($writes)"
}

let undone = steps key:cmd+z wait:100 status
expect $undone 'undo 0, redo 1' "undo still works after the agent's writes"
