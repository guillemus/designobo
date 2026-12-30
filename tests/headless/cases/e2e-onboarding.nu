use ../lib.nu *

# The setup flow: skipping opens the tour, installing sets up the skill and opens Welcome, and
# repeating setup leaves the tour and an existing library alone.
$env.HL_GPU = "null"
start

let home = $"((out))/welcome-home" | path expand
mkdir $home $"($home)/.claude"
let setup = "idle;key:cmd+k;type:Welcome and setup;wait:150;key:enter;wait:200;key:esc;wait:800"
let welcome = 'at project "Welcome", page "Record sleeves" (1 pages)'

def drive [home: string, db: string, steps: string] {
    let bin = app
    let result = with-env {
        HOME: $home
        PATH: ($env.PATH | prepend $"($home)/.local/bin")
    } {
        ^$bin ...(base-flags) --db $db --do $steps --null-gpu --size 1440x900 --offline-fonts --hz 60 --virtual-clock app o+e>| complete
    }
    if $result.exit_code != 0 {
        fail $"the app, with ($steps | str substring 0..<200), exited with ($result.exit_code): ($result.stdout | str substring 0..<200)"
    }
    $result.stdout
}

let skip = drive $home $"((out))/welcome-skip.db" $"($setup);click:@Skip for now;idle;status"
expect $skip $welcome "skipping setup also opens the tour"

let install = drive $home $"((out))/welcome.db" $"($setup);click:@Install;idle;status;snapshot"
expect $install $welcome "install opens Welcome directly"
if not ($"($home)/.agents/skills/designobo/SKILL.md" | path exists) {
    fail "setup installed the skill"
}
if not ($"($home)/.claude/skills/designobo/SKILL.md" | path exists) {
    fail "setup links the skill to an agent it detects"
}
if ($"($home)/.kiro" | path exists) {
    fail "and not to one it doesn't"
}
for n in 1..5 {
    expect $install $'frame "Stereo 0($n) ·' $"tour frame ($n) is visible"
}

let reopen = drive $home $"((out))/welcome.db" $"idle;status;frame:Stereo 02 · Rename the record;key:shift+2;wait:400;idle;hold:cmd;click:@node:Album title;hold;key:enter;status;type:Waves;key:esc;idle;($setup);key:esc;idle;status;home;idle;status"
expect $reopen "focus true" "the tour reopens with its full viewport"
expect $reopen ': "Phase"' "the album title is editable with Enter"
expect $reopen "at dashboard, 1 projects" "repeating setup keeps a single project"
let titles = ^sqlite3 $"((out))/welcome.db" "SELECT count(*) FROM frames WHERE instr(html, '>Waves</p>')"
if $titles != "1" {
    fail "repeating setup preserves the edited title"
}

let existing = $"((out))/welcome-existing.db"
touch $existing
let bin = app
let created = with-env {
    HOME: $home
    PATH: ($env.PATH | prepend $"($home)/.local/bin")
} {
    ^$bin ...(base-flags) --db $existing --null-gpu new-project Existing o+e>| complete
}
if $created.exit_code != 0 {
    fail $"new-project Existing exited with ($created.exit_code): ($created.stdout | str substring 0..<200)"
}
expect $created.stdout 'project ' "created a project before first setup"
let existing_out = drive $home $existing $"($setup);key:esc;idle;status"
expect $existing_out "at dashboard, 1 projects" "first setup leaves an existing library alone"
