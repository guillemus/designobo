use ../lib.nu *

# A page's title is never arranged: a list with it is refused, and it stays above the frames.
start
let page = project Fuzz
let a = frame $page A
let b = frame $page B
let title = cli title $page 'Review\n= Answer' | id title

def spot [id: string] {
    open (db) | query db "select x, y from frames where id = ?" -p [$id] | get 0
}

let before = [$a $b $title] | each { spot $in }
let said = cli arrange $page grid $"($a),($b),($title)"
expect $said $"title ($title)" "arrange with a title didn't name the title"
if ([$a $b $title] | each { spot $in }) != $before {
    fail "an arrange that was refused still moved frames"
}

cli arrange $page row $"($b),($a)"
let placed = [$a $b] | each { spot $in }
let top = $placed | get y | math min
let left = $placed | get x | math min
let title_at = spot $title
if $title_at.x != $left {
    fail "the title didn't follow the arranged frames to the left"
}
if not ($title_at.y < $top - 300) {
    fail "the title didn't stay above the arranged frames"
}

expect (cli arrange $page row) "needs the frames" "arrange row without ids didn't say it needs frames"
expect (cli help arrange) "PAGE row|column|grid ID,ID..." "help arrange doesn't say row needs ids"
open-project Fuzz
steps status
