use ../lib.nu *

# The editor: dashboard, open a project, edit text, drag, undo and redo, focus, new page and new
# project; then reopen to check what was saved. Also the CLI's write and screenshot, a shot that
# can't be saved, and dropped and added images.
const reference = path self ../../fixtures/images/49f3dfde67c85afddf600b9f09713f7953d6d3738592c111bf4840ba8728f3e1
$env.HL_GPU = "null"
start --seeded

let headline = "@node:Grow a garden"
let said = steps $"idle;status;open:Fidelity loop;focus-mode:off;fit;idle;click:@frame:Landing;wait:200;status;dbl:($headline);dbl:($headline);dbl:($headline);wait:200;key:cmd+a;type:Hello from the desktop;key:esc;wait:200;status;deselect;wait:200;drag:@frame:Landing>@frame:Landing^;wait:200;status;key:cmd+z;wait:200;status;key:shift+cmd+z;wait:200;key:esc;key:f;wait:200;status;key:f;pan:0,-200,500;cmdwheel:900,450|-120;wait:300;click:@button:New page;wait:200;status;home;wait:200;click:@New project;wait:200;status"

expect $said 'at dashboard, 10 projects' "dashboard lists the seeded projects"
expect $said 'selection: 103-0' "clicking a frame selects it"
let moved = $said
    | parse -r '103-0 at (?<at>-?\d+,-?\d+) size'
    | get at
    | where { $in != "-720,-478" }
    | get 0?
    | default ""
if $moved == "" { fail "dragging moves it" }
expect $said 'redo 1' "undo takes the move back"
expect $said 'selection: 103-21' "double clicks descend to the headline"
expect $said 'page "Page 2" (2 pages), 0 frames' "a new page opens empty"
expect $said 'focus true' "F switches to Focus"
expect $said 'at project "Untitled project", page "Page 1" (1 pages), 0 frames' "New project starts an empty project"

# Reopened: the app comes back to the last project (without --control, which always opens the dashboard),
# and the edits are in the file.
steps quit | ignore
for _ in 1..200 {
    if not (alive) { break }
    sleep 5ms
}
let reopen_last = ^(app) ...(base-flags) --db (db) --do "idle;status" --null-gpu --size 1440x900 --offline-fonts --hz 60 --virtual-clock app o+e>| complete
expect $reopen_last.stdout 'at project "Untitled project"' "the app reopens the last project"

restart
let reopen = steps $"idle;status;open:Fidelity loop;page:Main;idle;select:103-0;status;layers;open:Astryx;frame:Button;idle;status"
expect $reopen 'at dashboard, 11 projects' "the new project was saved"
if not ($moved != "" and ($reopen | str contains $"103-0 at ($moved)")) {
    fail "the move was saved"
}
expect $reopen '"Hello from the desktop" (text)' "the text edit was saved"

# A shot that can't be saved, as its path is a folder.
def shoot-blocked [db: string, picture: string] {
    let bin = app
    ^$bin ...(base-flags) --db $db --do $"idle;shot:($picture)" --size 1440x900 --offline-fonts --hz 60 --virtual-clock app o+e>| complete
}

for kind in [png tif] {
    let picture = $"((out))/blocked.($kind)"
    mkdir $picture
    let db = $"((out))/blocked-($kind).db"
    ^cp -c $"($env.HL_ROOT)/seeded.db" $db
    let result = shoot-blocked $db $picture
    if not ($result.exit_code in 1..127 and ($result.stdout | str contains $"FAIL shot:($picture): can't save it")) {
        fail $"a ($kind) that can't be saved fails the app"
    }
    if ($result.stdout | str contains $"shot ($picture)") {
        fail "and isn't said to be saved"
    }
}

# An agent's turn through the CLI: add a frame and draw it; the app then shows it.
let listed = cli ls 3
expect $listed 'frame 103 "Landing"' "the CLI lists frames"
let html = cli html 103 -node 103-21
expect $html '>Hello from the desktop</p>' "the edited text is stored as typed"
let made = cli new-frame 6 "Agent card" -w 320 -h 120 -styles 'padding: 24px; background: #eef2ff'
let fid = $made | id frame
let wrote = "<p style=\"font-size:24px;font-weight:600;color:#312e81\">Made by an agent</p>\n" | cli write $fid
expect $wrote 'wrote ' "the CLI writes HTML into a new frame"
let picture = $"((out))/agent.png"
let shot = cli screenshot $fid -o $picture
let drawn = $shot | lines | any { $in in [$picture ($picture | path expand)] }
if not ($drawn and ($picture | path exists)) {
    fail "the CLI draws the frame"
}
steps wait:500 idle | ignore
let agent = steps $"open:Fidelity loop;page:Main;idle;status;frame:Agent card;key:shift+2;idle;layers"
expect $agent '5 frames' "the app shows the agent's frame"
expect $agent '"Made by an agent" (text)' "with what the agent wrote"

let image = $"((out))/Reference.jpg"
cp $reference $image
let dropped = steps $"open:Untitled project;fit;idle;drop-file:($image)@window;idle;layers"
expect $dropped '"Reference" at ' "a dropped image lands on the canvas as its own frame"
let added = cli add-image 6 $image -w 400 -name "Agent reference"
let listed = cli ls 3
let image_log = $added + "\n" + $listed
expect $image_log '"Agent reference" 400x267' "the CLI adds an image beside the designs"
expect $image_log '/> image' "ls marks image frames"
