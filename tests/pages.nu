#!/usr/bin/env nu
use lib.nu *

const repo = path self ..
cd $repo

let out = "build/test/pages"
rm -rf $out
rm-db tmp/test-pages.db
mkdir $out tmp
$env.DESIGNOBO_DB = "tmp/test-pages.db"
$env.DESIGNOBO_FONTS = "offline"
cli seed

def names [project: string] {
    cli pages $project
        | lines
        | parse -r '^page \d+ "(?<name>[^"]*)"'
        | get name
        | str join ,
}

check (cli pages 8) 'page 12 "Components" 7 frames
page 13 "Screens" 2 frames' "pages lists a project's pages with their frames"
has (cli-all pages 999) "no project 999" "pages of a missing project says so"
has (cli 8) "12  Components" "designobo PROJECT lists its pages"
lacks (cli 8) "<TaskCard/>" "but not their frames"
has (cli ls -page 13) 'page 13 "Screens"' "ls -page lists one page"
lacks (cli ls -page 13) 'page 12 "Components"' "and only that one"

let flows = cli pages new 8 Flows -describe "Flows." | field
check (names 8) "Components,Screens,Flows" "a new page goes last"
let drafts = cli pages new 8 Drafts -at 1 -describe "Drafts." | field
check (names 8) "Drafts,Components,Screens,Flows" "-at 1 puts it first"
has (cli-all pages new 8 X -at 0 -describe "X.") '-at "0" is not a place among the pages: 1 is first' "-at counts from 1"
has (cli-all pages new 8 '  ' -describe "X.") "a page needs a name" "a page needs a name"
has (cli-all pages new 8 X) "a page needs -describe" "a page needs a description"
has (cli ls 8) "description: Flows." "pages new saves the description"
cli describe -page $flows
lacks (cli ls 8) "description: Flows." "describe with no text clears it"

cli pages rename $drafts "  Old drafts "
check (names 8) "Old drafts,Components,Screens,Flows" "pages rename renames, trimmed"

has (cli pages move $drafts 3) '"Old drafts"' "pages move prints the new order"
check (names 8) "Components,Screens,Old drafts,Flows" "pages move puts a page Nth"
cli pages move $drafts 99
check (names 8) "Components,Screens,Flows,Old drafts" "past the end means last"
has (cli-all pages move 999 1) "no page 999 (pages PROJECT lists them)" "a missing page says how to list them"

check (cli move 160 -page $flows) $'frame 160 "Task card" on page ($flows) "Flows" at 0,0' "move -page moves a frame to an empty page"
check (cli move 159 -page $flows -y 40) $'frame 159 "Top bar" on page ($flows) "Flows" at 344,40' "next to what's there, unless -x, -y"
check (cli move 159 -x 10) $'frame 159 "Top bar" on page ($flows) "Flows" at 10,40' "on its own page -x moves it and keeps y"
has (cli-all move 159) "move 159 where?" "moving nowhere says how"
has (cli-all move 159 -page 1) "move takes a frame to another page of its project" "another project's page is refused"
check (cli pages 8) $'page 12 "Components" 5 frames
page 13 "Screens" 2 frames
page ($flows) "Flows" 2 frames
page ($drafts) "Old drafts" 0 frames' "the frames counts follow"

"<TaskCard/>\n" | cli write 161
has (cli html 161) '<TaskCard of="160-0"' "a frame on another page still places the moved one"

check (cli pages delete $drafts) $'deleted page ($drafts) "Old drafts", which had no frames' "an empty page deletes at once"
has (cli-all pages delete $flows) $'page ($flows) "Flows" has 2 frames: 160 "Task card", 159 "Top bar". pages delete ($flows) -force' "a page with frames needs -force, and names them"
check (names 8) "Components,Screens,Flows" "and stays until then"
check (cli pages delete $flows -force) $'deleted page ($flows) "Flows" and its 2 frames: 160 "Task card", 159 "Top bar"' "-force deletes it with its frames"
check (names 8) "Components,Screens" "the page is gone"
has (cli-all html 160) "no frame 160" "and its frames"
has (cli-all pages delete 6 -force) "page 6 is the only page of project 3, and a project keeps at least one" "a project's last page stays"

has (cli-all pages bogus) 'no project "bogus" (projects lists them)' "pages takes a project by name, and says when there is none"

exit (fails)
