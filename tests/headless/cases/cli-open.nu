use ../lib.nu *

# designobo open moves the app already open to a project, page or frame, and starts no other.
start
let page = project Shown
let project_id = sql "SELECT id FROM projects WHERE name = ?" Shown
let second = cli pages new ($project_id | into string) Second -describe x | id page
let card = frame $second Card
let other = project Other
open-project Other

expect (cli open Shown) "showed" "open started another app"
steps idle | ignore
expect (steps status) 'at project "Shown"' "open didn't go to the project"
cli open ($project_id | into string) $second | ignore
steps idle | ignore
expect (steps status) 'page "Second"' "open didn't go to the page"

open-project Other
cli open -frame $card | ignore
steps idle | ignore
expect (steps status) $"selection: ($card)-0" "open -frame didn't select the frame"

open-project Other
cli open $"designobo:($project_id):($page):($card)" | ignore
steps idle | ignore
expect (steps status) $"selection: ($card)-0" "open didn't go to a reference's frame"

expect (cli open -frame 99999) "no frame 99999" "a missing frame was accepted"
expect (cli open 7777) "no project 7777" "a missing project was accepted"

# While a text is being written it waits.
steps key:cmd+0 deselect key:t click:560,700 "type:busy" | ignore
expect (cli open Other) "showed" "a busy app didn't take the request"
expect (steps status) 'at project "Shown"' "open interrupted the writing"
steps key:escape idle wait:300 idle | ignore
expect (steps status) 'at project "Other"' "open was forgotten after the writing"
