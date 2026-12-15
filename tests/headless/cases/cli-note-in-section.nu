use ../lib.nu *

start
let page = project Notes
let a = frame $page A
let section = cli new-section $page S $a | id section
let note = cli note $page "hello" -in $section | id note
if (sql "select coalesce(parent, 0) from frames where id = ?" ($note | into int)) != ($section | into int) {
    fail "note -in SECTION didn't put the note in the section"
}
