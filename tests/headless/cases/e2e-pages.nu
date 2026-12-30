use ../lib.nu *

# Pages: the CLI adds, renames, moves and deletes pages while the app shows them; a drag under way
# doesn't bring a deleted page's frame back; a quick click opens a page and a double click renames it.
start --seeded

steps $"open:Notes v2 — components;page:Screens;fit;idle;status" | ignore
cli pages new 8 Flows -at 1 -describe "Flows." | ignore
cli pages rename 12 Parts | ignore
let status1 = steps wait:100 status
expect $status1 'page "Screens" (3 pages)' "the open app lists a page the CLI adds"
let renamed = steps snapshot

cli pages move 12 3 | ignore
let moved = steps wait:100 snapshot
cli move 161 -page 12 | ignore
cli move 156 -page 13 -x 0 -y 1200 | ignore
let placed = steps wait:100 status layers
expect $placed 'page "Screens" (3 pages), 2 frames' "a frame moved away leaves the page and one moved in joins it"
expect $placed '156-0 "Nav item" at 0,1200' "where the CLI put it"

steps click:@frame:Board wait:100 press:@frame:Board glide:1000,400 | ignore
cli pages delete 13 -force | ignore
steps glide:900,350 wait:100 release | ignore
let after = steps wait:100 status
expect $after 'page "Parts" (2 pages), 7 frames' "deleting the page on screen opens another"

let missing = cli html 162
expect $missing 'no frame 162' "and a drag under way doesn't bring its frame back"
if (cli-ok html 162) {
    fail "html 162 should fail"
}

let quick = steps click:@page:Flows click:@page:Parts wait:100 snapshot
let dbl = steps dbl:@page:Flows wait:100 snapshot
let away = steps click:@page:Parts wait:100 snapshot

# The page rows a snapshot lists, top to bottom; a row being renamed is a field there.
let rows = {|text|
    let found = $text
        | parse -r '(?<kind>page|field) "(?<name>[^"]+)" (?<x>\d+),(?<y>\d+)(?<typing> \(typing\))?'
    let column = $found | where kind == "page" | get x.0? | default ""
    $found
        | where x == $column
        | sort-by { $in.y | into int }
        | each { if $in.kind == "field" { $"($in.name)($in.typing? | default '')" } else { $in.name } }
}

if ((do $rows $renamed) != [Flows Parts Screens]) {
    fail "and its name, renamed"
}
if ((do $rows $moved) != [Flows Screens Parts]) {
    fail "and its place, moved"
}
if not (($quick | str contains 'page "Parts", tool') and ((do $rows $quick) == [Flows Parts])) {
    fail "a quick click on the next page opens it without renaming it"
}
if ((do $rows $dbl) != ["Flows (typing)" Parts]) {
    fail "a double click on a page renames it"
}
let away_rows = do $rows $away
if ($away_rows.0? != "Flows") {
    fail "clicking another page ends the rename"
}
if ($away_rows.1? != "Parts") {
    fail "and doesn't start one there"
}
