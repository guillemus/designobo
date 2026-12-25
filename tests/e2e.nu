#!/usr/bin/env nu
# End to end: a hidden app on a fresh database seeded from the fixtures, driven through real input
# (DESIGNOBO_DO steps), then reopened to check what it saved. Shots land in build/test/e2e. The
# parts run at once, each on its own database and control port (E2E_PORT and the three after).
use ../tools/lib.nu [repo rm-db checkout-lock take-locks]
use lib.nu [is fails test-env]

const script = path self
const out = "build/test/e2e"
const day_s = 86400

def app [] { $env.DESIGNOBO_BIN? | default ./build/designobo-fast }
def port [] { $env.E2E_PORT? | default 47440 | into int }

def --env expect [file: string, needle: string, what: string] {
    if (open --raw $file | str contains $needle) {
        print $"ok   ($what)"
    } else {
        print $"FAIL ($what): no \"($needle)\" in ($file)"
        $env.FAILS = (fails) + 1
    }
}

# Runs a command, adds what it says to a log and gives its exit code, which the caller has to look at.
def --wrapped code-of [log: string, ...cmd: string]: any -> int {
    let result = $in | default "" | ^($cmd.0) ...($cmd | skip 1) o+e>| complete
    $result.stdout | save --append $log
    $result.exit_code
}

def --env passed [code: int, log: string, what: string] {
    if $code != 0 { is false $"($what | str substring 0..<200) exited with ($code), see ($log)" }
}

# Runs a command into a log, and fails the part when the command does.
def --env --wrapped to-log [log: string, ...cmd: string] {
    let code = $in | code-of $log ...$cmd
    passed $code $log ($cmd | str join " ")
}

# For a command that has to fail: fails the part when it doesn't, or when it fails without saying why.
def --env --wrapped fails-saying [why: string, what: string, log: string, ...cmd: string] {
    let said_before = try { open --raw $log | str length } catch { 0 }
    let code = $in | code-of $log ...$cmd
    let said = open --raw $log | str substring $said_before..
    # Past 127 it crashed.
    is ($code in 1..127 and ($said | str contains $why)) $what
}

# Only runs that take a picture need the GPU, and they wait for each other to be done with it.
def --env drive [log: string, steps: string] {
    let gpu = if ($steps | str contains "shot:") { "metal" } else { "null" }
    let code = with-env {DESIGNOBO_DO: $steps, DESIGNOBO_GPU: $gpu} { code-of $log (app) app }
    passed $code $log $"the app, with ($steps),"
}

def --env --wrapped session-tool [log: string, ...args: string] { to-log $log tools/session.nu ...$args }

def --env --wrapped cli [log: string, ...args: string] { $in | to-log $log (app) ...$args }

# Fills a database with the test designs.
def --env seed [db: string] {
    let code = with-env {DESIGNOBO_DB: $db} { code-of $"($out)/seed.log" (app) seed }
    passed $code $"($out)/seed.log" $"seeding ($db)"
}

def section [log: string, name: string] {
    let rest = open --raw $log | lines | skip until { $in == $"-- ($name)" } | skip 1
    $rest | take until { str starts-with "--" } | str join "\n"
}

# Scripted launches skip onboarding. Enter the same flow through the palette, installing
# the skill and command only in the test home.
def --env onboarding [] {
    let home = $"($out)/welcome-home" | path expand
    mkdir $home $"($home)/.claude"
    $env.HOME = $home
    $env.PATH = $env.PATH | prepend $"($home)/.local/bin"
    let setup = "idle;key:cmd+k;type:Welcome and setup;wait:150;key:enter;wait:200;key:esc;wait:800"
    let welcome = 'at project "Welcome", page "Record sleeves" (1 pages)'

    $env.DESIGNOBO_DB = "tmp/e2e-welcome-skip.db"
    let log = $"($out)/welcome-skip.log"
    drive $log $"($setup);click:@Skip for now;idle;status"
    expect $log $welcome "skipping setup also opens the tour"

    $env.DESIGNOBO_DB = "tmp/e2e-welcome.db"
    let log = $"($out)/welcome.log"
    drive $log $"($setup);click:@Install;idle;status;snapshot;shot:($out)/welcome.png"
    expect $log $welcome "install opens Welcome directly"
    is ($"($home)/.agents/skills/designobo/SKILL.md" | path exists) "setup installed the skill"
    is ($"($home)/.claude/skills/designobo/SKILL.md" | path exists) "setup links the skill to an agent it detects"
    is (not ($"($home)/.kiro" | path exists)) "and not to one it doesn't"
    for n in 1..5 {
        expect $log $'frame "Stereo 0($n) ·' $"tour frame ($n) is visible"
    }

    let log = $"($out)/welcome-reopen.log"
    drive $log $"idle;status;frame:Stereo 02 · Rename the record;key:shift+2;wait:400;idle;
        hold:cmd;click:@node:Album title;hold;key:enter;status;type:Waves;key:esc;idle;
        ($setup);key:esc;idle;status;home;idle;status"
    expect $log "focus true" "the tour reopens with its full viewport"
    expect $log ': "Phase"' "the album title is editable with Enter"
    expect $log "at dashboard, 1 projects" "repeating setup keeps a single project"
    let titles = ^sqlite3 $env.DESIGNOBO_DB "SELECT count(*) FROM frames WHERE instr(html, '>Waves</p>')"
    is ($titles == "1") "repeating setup preserves the edited title"

    $env.DESIGNOBO_DB = "tmp/e2e-welcome-existing.db"
    let log = $"($out)/welcome-existing.log"
    touch $env.DESIGNOBO_DB
    cli $log new-project Existing
    expect $log 'project ' "created a project before first setup"
    drive $log $"($setup);key:esc;idle;status"
    expect $log "at dashboard, 1 projects" "first setup leaves an existing library alone"
}

# Landing (103) sits at world -720,-478 in "Fidelity loop"; its headline is 103-21.
def --env editor [] {
    let log = $"($out)/run.log"
    let headline = "@node:Grow a garden"
    drive $log $"idle;shot:($out)/dashboard.png;status;
	open:Fidelity loop;focus-mode:off;fit;idle;shot:($out)/editor.png;
	click:@frame:Landing;wait:200;status;
	dbl:($headline);dbl:($headline);dbl:($headline);wait:200;key:cmd+a;type:Hello from the desktop;key:esc;wait:200;status;
	deselect;wait:200;
	drag:@frame:Landing>@frame:Landing^;wait:200;status;
	key:cmd+z;wait:200;status;
	key:shift+cmd+z;wait:200;
	key:esc;
	key:f;wait:200;status;key:f;
	pan:0,-200,500;cmdwheel:900,450|-120;wait:300;
	shot:($out)/edited.png;
	click:@button:New page;wait:200;status;
	home;wait:200;click:@New project;wait:200;status"
    let moved = open --raw $log
        | parse -r '103-0 at (?<at>-?\d+,-?\d+) size'
        | get at
        | where { $in != "-720,-478" }
        | get 0?
        | default ""
    expect $log 'at dashboard, 10 projects' "dashboard lists the seeded projects"
    expect $log 'selection: 103-0' "clicking a frame selects it"
    is ($moved != "") "dragging moves it"
    expect $log 'redo 1' "undo takes the move back"
    expect $log 'selection: 103-21' "double clicks descend to the headline"
    expect $log 'page "Page 2" (2 pages), 0 frames' "a new page opens empty"
    expect $log 'focus true' "F switches to Focus"
    expect $log 'at project "Untitled project", page "Page 1" (1 pages), 0 frames' "New project starts an empty project"

    # Reopened: the app comes back to the last project, and the edits are in the file.
    let log = $"($out)/reopen.log"
    drive $log $"idle;status;home;status;open:Fidelity loop;page:Main;idle;select:103-0;status;layers;
	open:Astryx;frame:Button;idle;status;shot:($out)/state.png"
    expect $log 'at project "Untitled project"' "the app reopens the last project"
    expect $log 'at dashboard, 11 projects' "the new project was saved"
    is ($moved != "" and (open --raw $log | str contains $"103-0 at ($moved)")) "the move was saved"
    expect $log '"Hello from the desktop" (text)' "the text edit was saved"

    # A shot that can't be saved, as its path is a folder.
    for kind in [png tif] {
        let log = $"($out)/blocked-($kind).log"
        let picture = $"($out)/blocked.($kind)"
        mkdir $picture
        # With env, as a failure counted inside with-env is lost.
        let shoot = [env $"DESIGNOBO_DO=idle;shot:($picture)" DESIGNOBO_GPU=metal (app) app]
        fails-saying $"FAIL shot:($picture): can't save it" $"a ($kind) that can't be saved fails the app" $log ...$shoot
        is (not (open --raw $log | str contains $"shot ($picture)")) "and isn't said to be saved"
    }

    # An agent's turn through the CLI: add a frame and draw it; the app then shows it.
    let log = $"($out)/cli.log"
    cli $log ls 3
    cli $log html 103 -node 103-21
    cli $log new-frame 6 "Agent card" -w 320 -h 120 -styles 'padding: 24px; background: #eef2ff'
    let fid = open --raw $log | parse -r '(?m)^frame (?<id>\d+) "Agent card"' | get id.0
    "<p style=\"font-size:24px;font-weight:600;color:#312e81\">Made by an agent</p>\n" | cli $log write $fid
    cli $log screenshot $fid -o $"($out)/agent.png"
    expect $log 'frame 103 "Landing"' "the CLI lists frames"
    expect $log '>Hello from the desktop</p>' "the edited text is stored as typed"
    expect $log 'wrote ' "the CLI writes HTML into a new frame"
    # On a line of its own: "can't save PATH" names it too.
    let picture = $"($out)/agent.png"
    let drawn = open --raw $log | lines | any { $in in [$picture ($picture | path expand)] }
    is ($drawn and ($picture | path exists)) "the CLI draws the frame"
    let log = $"($out)/agent.log"
    drive $log "open:Fidelity loop;page:Main;idle;status;frame:Agent card;key:shift+2;idle;layers"
    expect $log '5 frames' "the app shows the agent's frame"
    expect $log '"Made by an agent" (text)' "with what the agent wrote"

    let image = $"($repo)/($out)/Reference.jpg"
    cp tests/fixtures/images/49f3dfde67c85afddf600b9f09713f7953d6d3738592c111bf4840ba8728f3e1 $image
    let log = $"($out)/image.log"
    drive $log $"open:Untitled project;fit;idle;drop-file:($image)@window;idle;layers;shot:($out)/image.png"
    cli $log add-image 6 $image -w 400 -name "Agent reference"
    cli $log ls 3
    expect $log '"Reference" at ' "a dropped image lands on the canvas as its own frame"
    expect $log '"Agent reference" 400x267' "the CLI adds an image beside the designs"
    expect $log '/> image' "ls marks image frames"
}

# A session aimed by name, as an agent drives one (tools/session.nu): a step aiming at nothing fails
# the command.
def --env session [] {
    $env.DESIGNOBO_CONTROL = ((port) + 1 | into string)
    $env.SESSION_ROOT = $"($out)/session"
    $env.SESSION_DB = "tmp/e2e-session.db"
    let log = $"($out)/session-run.log"
    session-tool $log start e2e
    session-tool $log do snapshot "hover:@Fidelity loop" "click:@Star Fidelity" "click:@project:Fidelity loop#1" idle "click:@tab:Layers" "click:@layer:Landing" status
    session-tool $log cli ls 3
    fails-saying "nothing like this" "aiming at nothing fails" $log tools/session.nu do "click:@nothing like this"
    session-tool $log do home idle "hover:@project:Lumen design" "click:@button:Star Lumen design" "hover:@project:Astryx" "click:@button:Star Astryx" idle status
    session-tool $log do "press:@project:Astryx" "glide:500,300" "glide:150,288" "release" wait:300 home idle status
    session-tool $log do key:cmd+k "type:library astryx" wait:100 key:enter idle status
    session-tool $log do "link:designobo:2:5:79" idle status
    "-- back\n" | save --append $log
    session-tool $log do home idle "bclick:4|@window" idle status
    "-- forward\n" | save --append $log
    session-tool $log do "key:cmd+]" idle status
    session-tool $log do "rclick:@project:Northwind" idle "click:@menuitem:Delete project" idle "click:@button:Delete project" idle status
    session-tool $log stop

    expect $log 'project "Fidelity loop"' "a snapshot names what's on screen"
    expect $log 'selection: 103-0' "clicks aim at layers by name"
    expect $log 'favorites: Fidelity loop, Lumen design, Astryx' "starring a project adds it to Favorites"
    expect $log 'favorites: Astryx, Fidelity loop, Lumen design' "a favorite dragged onto another takes its place"
    expect $log 'page "Astryx (Meta)"' "⌘K jumps to a page by a word of its project and one of its name"
    expect $log 'selection: 79-0' "a link jumps to a frame"
    let back = section $log back
    is (($back | str contains 'zoom 2.000') and ($back | str contains 'selection: 79-0')) "back returns to the frame, camera and selection left"
    expect $log 'toast "Project deleted"' "a dialog's buttons take clicks"
    is (section $log forward | str contains 'at dashboard') "⌘] goes forward again"
}

def --env live [] {
    $env.DESIGNOBO_CONTROL = ((port) + 2 | into string)
    $env.SESSION_ROOT = $"($out)/live"
    $env.SESSION_DB = "tmp/e2e-live.db"
    let log = $"($out)/live.log"
    session-tool $log start live
    session-tool $log do "open:Notes v2 — components" page:Components fit idle select:157-0 key:right status
    session-tool $log cli text 160 160-3 "Live from an agent"
    session-tool $log do wait:150 "frame:Task card" layers status

    let codes = [A B C] | par-each {|agent|
        1..8 | each {|i|
            with-env {DESIGNOBO_DB: $env.SESSION_DB} {
                code-of $"($out)/live-($agent).log" (app) write 160 $"<i>($agent)($i)</i>"
            }
        }
    } | flatten
    is ($codes == (1..24 | each { 0 })) "every agent's write succeeds"
    let html = with-env {DESIGNOBO_DB: $env.SESSION_DB} { ^(app) html 160 }
    let writes = ($html | split row '<i id=' | length) - 1
    $"parallel writes: ($writes)\n" | save --append $log

    session-tool $log do key:cmd+z wait:100 status
    session-tool $log stop

    expect $log '"Live from an agent" (text)' "the open app draws an agent's write right away"
    expect $log 'undo 1, redo 0' "and keeps the undo of frames the agent left alone"
    expect $log 'parallel writes: 24' "agents writing one frame at once lose nothing"
    expect $log 'undo 0, redo 1' "undo still works after the agent's writes"
}

def --env pages [] {
    $env.DESIGNOBO_CONTROL = ((port) + 3 | into string)
    $env.SESSION_ROOT = $"($out)/pages"
    $env.SESSION_DB = "tmp/e2e-pages.db"
    let log = $"($out)/pages.log"
    session-tool $log start pages
    session-tool $log do "open:Notes v2 — components" page:Screens fit idle status
    session-tool $log cli pages new 8 Flows -at 1 -describe "Flows."
    session-tool $log cli pages rename 12 Parts
    session-tool $log do wait:100 status
    session-tool $"($out)/pages-renamed.log" do snapshot
    session-tool $log cli pages move 12 3
    session-tool $"($out)/pages-moved.log" do wait:100 snapshot
    session-tool $log cli move 161 -page 12
    session-tool $log cli move 156 -page 13 -x 0 -y 1200
    session-tool $log do wait:100 status layers
    session-tool $log do click:@frame:Board wait:100 press:@frame:Board glide:1000,400
    session-tool $log cli pages delete 13 -force
    session-tool $log do glide:900,350 wait:100 release
    session-tool $log do wait:100 status
    fails-saying 'no frame 162' "and a drag under way doesn't bring its frame back" $log tools/session.nu cli html 162
    session-tool $"($out)/pages-quick.log" do click:@page:Flows click:@page:Parts wait:100 snapshot
    session-tool $"($out)/pages-dbl.log" do dbl:@page:Flows wait:100 snapshot
    session-tool $"($out)/pages-away.log" do click:@page:Parts wait:100 snapshot
    session-tool $log stop

    # The page rows a snapshot lists, top to bottom; a row being renamed is a field there.
    let rows = {|file|
        let found = open --raw $"($out)/($file).log"
            | parse -r '(?<kind>page|field) "(?<name>[^"]+)" (?<x>\d+),(?<y>\d+)(?<typing> \(typing\))?'
        let column = $found | where kind == "page" | get x.0? | default ""
        $found
            | where x == $column
            | sort-by { $in.y | into int }
            | each { if $in.kind == "field" { $"($in.name)($in.typing? | default '')" } else { $in.name } }
    }

    expect $log 'page "Screens" (3 pages)' "the open app lists a page the CLI adds"
    is ((do $rows pages-renamed) == [Flows Parts Screens]) "and its name, renamed"
    is ((do $rows pages-moved) == [Flows Screens Parts]) "and its place, moved"
    expect $log 'page "Screens" (3 pages), 2 frames' "a frame moved away leaves the page and one moved in joins it"
    expect $log '156-0 "Nav item" at 0,1200' "where the CLI put it"
    expect $log 'page "Parts" (2 pages), 7 frames' "deleting the page on screen opens another"
    let opened = open --raw $"($out)/pages-quick.log" | str contains 'page "Parts", tool'
    is ($opened and (do $rows pages-quick) == [Flows Parts]) "a quick click on the next page opens it without renaming it"
    is ((do $rows pages-dbl) == ["Flows (typing)" Parts]) "a double click on a page renames it"
    let away = do $rows pages-away
    is ($away.0? == "Flows") "clicking another page ends the rename"
    is ($away.1? == "Parts") "and doesn't start one there"
}

def --env license [] {
    let base = "tmp/e2e-license.db"
    seed $base

    let now = date now | into int | $in // 1_000_000_000
    let days_ago = {|days| $now - $days * $day_s }
    let saved = {|checked|
        $"INSERT OR REPLACE INTO prefs VALUES \('license_key', 'DESIGNOBO-FAKE'), \('license_activation', 'fake'),
			\('license_name', 'Jane Doe'), \('license_email', 'jane@example.com'), \('license_machine', 'Test Mac'),
			\('license_checked', '($checked)');"
    }
    let attempt = {|name, polar, sql, steps|
        let db = $"tmp/e2e-license-($name).db"
        rm-db $db
        cp $base $db
        if $sql != "" { ^sqlite3 -bail $db $sql }

        let log = $"($out)/license-($name).log"
        let vars = {DESIGNOBO_DB: $db, DESIGNOBO_FAKE_POLAR: $polar}
        let all_steps = $"wait:200;idle;($steps);status;shot:($out)/license-($name).png"
        let app_code = with-env ($vars | insert DESIGNOBO_DO $all_steps | insert DESIGNOBO_GPU metal) { code-of $log (app) app }

        "-- saved\n" | save --append $log
        let cli_code = with-env $vars { code-of $log (app) license }
        {name: $name, log: $log, app: $app_code, cli: $cli_code}
    }
    let pref = {|db, key|
        ^sqlite3 $db $"SELECT value FROM prefs WHERE key = '($key)'" | into int
    }
    let open = "click:@Commercial trial;idle"
    let activate = "click:@License key;type:DESIGNOBO-FAKE;click:@Activate;wait:300;idle"

    let attempts = [
        [name, polar, sql, steps];
        [personal, ok, "", $"see:!@banner:Using Designobo at work?;($open);see:@Free for personal use;see:@30 days left"]
        [trial-over, ok, $"INSERT INTO prefs VALUES \('first_seen', '(do $days_ago 31)')", "see:@Trial expired;see:@banner:Using Designobo at work?;click:@Not now;idle;see:!@banner:Using Designobo at work?"]
        [activate, ok, "", $"($open);($activate);see:@status:Active · licensed to Jane Doe;click:@Done;idle;see:!@Commercial trial"]
        [wrong-key, wrong-key, "", $"($open);($activate);see:@That key isn't valid"]
        [full, full, "", $"($open);($activate);see:@This key is already on 3 Macs"]
        [busy, busy, "", $"($open);($activate);see:@Polar is busy"]
        [no-network, offline, "", $"($open);($activate);see:@Couldn't reach Polar"]
        [still-active, ok, (do $saved (do $days_ago 2)), "see:!@Commercial trial;key:cmd+,;idle;see:@status:Active · licensed to Jane Doe"]
        [ended, ended, (do $saved (do $days_ago 2)), "see:@License expired;key:cmd+,;idle;see:@Renew to keep using it for work"]
        [offline-15, offline, (do $saved (do $days_ago 15)), "see:@License not checked;key:cmd+,;idle;see:@status:Not checked for 14 days"]
        [offline-3, offline, (do $saved (do $days_ago 3)), "see:!@Commercial trial"]
        [remove, ok, (do $saved $now), "key:cmd+,;idle;click:@Remove from this Mac;wait:300;idle;see:@Free for personal use;key:esc;idle;see:@Commercial trial"]
    ] | par-each --keep-order {|it| do $attempt $it.name $it.polar $it.sql $it.steps }
    for ran in $attempts {
        passed $ran.app $ran.log $"the app of license-($ran.name)"
        passed $ran.cli $ran.log $"designobo license, after license-($ran.name),"
    }

    let log = $"($out)/license-personal.log"
    expect $log 'license Personal' "a new install is personal use"
    expect $log 'Commercial trial: 30 days left' "with a 30-day commercial trial"
    expect $log $"shot ($out)/license-personal.png" "the pill opens License, with no banner during the trial"

    let log = $"($out)/license-trial-over.log"
    expect $log $"shot ($out)/license-trial-over.png" "after the trial the work banner shows, and Not now hides it"
    is ((do $pref tmp/e2e-license-trial-over.db license_snoozed) >= $now) "Not now is remembered"

    let log = $"($out)/license-activate.log"
    expect $log 'license Active' "a key activates"
    expect $log 'Licensed to Jane Doe' "and is saved with who it's for"
    expect $log $"shot ($out)/license-activate.png" "the pill goes away once licensed"

    let log = $"($out)/license-wrong-key.log"
    expect $log 'license Personal' "a wrong key stays personal use"
    expect $log $"shot ($out)/license-wrong-key.png" "and says so"

    let log = $"($out)/license-full.log"
    expect $log $"shot ($out)/license-full.png" "a key on 3 Macs says so"

    let log = $"($out)/license-busy.log"
    expect $log $"shot ($out)/license-busy.png" "a rate-limited activation asks to try again"

    let log = $"($out)/license-no-network.log"
    expect $log $"shot ($out)/license-no-network.png" "activating offline says so"

    let log = $"($out)/license-still-active.log"
    expect $log 'license Active' "a license checked 2 days ago is checked again at launch"
    is ((do $pref tmp/e2e-license-still-active.db license_checked) >= $now) "and the check is saved"

    let log = $"($out)/license-ended.log"
    expect $log 'license Ended' "a subscription that ended is noticed at launch"
    expect $log 'Ended: the subscription' "and saved"

    let log = $"($out)/license-offline-15.log"
    expect $log 'license Offline' "a license not checked for 15 days counts as personal use"

    let log = $"($out)/license-offline-3.log"
    expect $log 'license Active' "offline for 3 days stays licensed"

    let log = $"($out)/license-remove.log"
    expect $log 'license Personal' "Remove from this Mac takes the license off"
    expect $log 'Personal use. Commercial trial' "and forgets it"
}

def --env "main part" [name: string] {
    cd $repo
    match $name {
        onboarding => { onboarding }
        editor => { editor }
        session => { session }
        live => { live }
        pages => { pages }
        license => { license }
        _ => { error make {msg: $"no part ($name)"} }
    }

    exit (fails)
}

def main [...parts: string] {
    take-locks [(checkout-lock e2e)] $script $parts
    cd $repo
    rm -rf $out
    glob tmp/e2e{.db,-}* | each {|file| rm -rf $file } | ignore
    mkdir $out tmp

    $env.DESIGNOBO_DB = "tmp/e2e.db"
    $env.DESIGNOBO_SIZE = "1440x900"
    $env.DESIGNOBO_FONTS = "offline"
    # The sessions take no video or shot, so their apps leave the GPU to the runs that do.
    $env.SESSION_VIDEO = "0"
    $env.DESIGNOBO_GPU = "null"
    $env.DESIGNOBO_CLOCK = "virtual"
    $env.DESIGNOBO_HZ = "60"
    load-env (test-env 210)
    seed $env.DESIGNOBO_DB
    if (fails) > 0 { exit 1 }

    let parts = if ($parts | is-empty) {
        [onboarding editor session live pages license]
    } else {
        $parts
    }
    let results = $parts | par-each --keep-order {|part|
        let began = date now
        let result = ^$nu.current-exe --no-config-file $script part $part o+e>| complete
        $result | insert took ((date now) - $began)
    }
    for result in $results {
        print --no-newline $result.stdout
    }

    print ($parts | zip $results | each {|it| $"($it.0) ($it.1.took)" } | str join ", ")
    print $"shots in ($out)"
    # Counted, not added up: a part that a signal ended has a negative one.
    exit ($results | where exit_code != 0 | length)
}
