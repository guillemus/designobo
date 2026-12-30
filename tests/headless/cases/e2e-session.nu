use ../lib.nu *

# A session aimed by name, as an agent drives one: a step aiming at nothing fails the command.
start --seeded

def post-raw [steps: string] {
    let url = $"http://127.0.0.1:($env.HL_PORT)/"
    $steps | http post --max-time 20sec --content-type text/plain --headers {X-Designobo-Control: "1"} $url
}

let first = steps snapshot "hover:@Fidelity loop" "click:@Star Fidelity" "click:@project:Fidelity loop#1" idle "click:@tab:Layers" "click:@layer:Landing" status
expect $first 'project "Fidelity loop"' "a snapshot names what's on screen"
expect $first 'selection: 103-0' "clicks aim at layers by name"
cli ls 3 | ignore
let failed = post-raw "click:@nothing like this"
if not ($failed | str starts-with "FAIL ") {
    fail $"aiming at nothing did not fail: ($failed | str substring 0..<200)"
}
expect $failed "nothing like this" "aiming at nothing fails"

let starred = steps home idle "hover:@project:Lumen design" "click:@button:Star Lumen design" "hover:@project:Astryx" "click:@button:Star Astryx" idle status
expect $starred 'favorites: Fidelity loop, Lumen design, Astryx' "starring a project adds it to Favorites"
let reordered = steps "press:@project:Astryx" "glide:500,300" "glide:150,288" "release" wait:300 home idle status
expect $reordered 'favorites: Astryx, Fidelity loop, Lumen design' "a favorite dragged onto another takes its place"
let jumped = steps key:cmd+k "type:library astryx" wait:100 key:enter idle status
expect $jumped 'page "Astryx (Meta)"' "⌘K jumps to a page by a word of its project and one of its name"
let linked = steps "link:designobo:2:5:79" idle status
expect $linked 'selection: 79-0' "a link jumps to a frame"

let back = steps home idle "bclick:4|@window" idle status
if not (($back | str contains 'zoom 2.000') and ($back | str contains 'selection: 79-0')) {
    fail "back returns to the frame, camera and selection left"
}
let forward = steps "key:cmd+]" idle status
expect $forward 'at dashboard' "⌘] goes forward again"
let deleted = steps "rclick:@project:Northwind" idle "click:@menuitem:Delete project" idle "click:@button:Delete project" idle status
expect $deleted 'toast "Project deleted"' "a dialog's buttons take clicks"
