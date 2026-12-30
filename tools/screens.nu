#!/usr/bin/env nu
# Every screen of the app, shot from hidden runs and laid out as flows on a page of its own.
#   tools/screens.nu                      shoot them and make the page again
#       --project NAME --page NAME        where it goes: Main in Designobo
#       --db FILE                         in another database than the installed app's
#   tools/screens.nu shoot OUT [NAME...]  only the pictures, as OUT/NAME.jpg
use lib.nu [repo use-cli cli find-page ensure-built]

# On the page's description. Only a page with it is emptied.
const marker = "tools/screens.nu"

const activate = "click:@License key;type:DESIGNOBO-FAKE;click:@Activate"
const licensed = "INSERT INTO prefs VALUES ('license_key', 'DESIGNOBO-FAKE'), ('license_activation', 'fake'),
    ('license_name', 'Jane Doe'), ('license_email', 'jane@example.com'), ('license_machine', 'Test Mac'),
    ('license_checked', unixepoch() - DAYS * 86400);"
const no_projects = "DELETE FROM arrows; DELETE FROM frames; DELETE FROM pages; DELETE FROM favorites; DELETE FROM projects; DELETE FROM prefs;"
const landing = "open:Fidelity loop;idle;click:@tab:Layers;click:@layer:Landing;idle"
const welcome = "key:cmd+k;wait:100;type:Welcome and setup;wait:150;key:enter;wait:500"
const theme = "open:Fidelity loop;idle;click:@tab:Theme;idle"

# One row per screen or state. It starts where `from` ended, with what was given there too, and
# `label` is what the arrow between them says; without `from`, it starts a section `label` names.
# `see` must be on screen at the end. A flow fits 9 steps: a wider section passes the 20000px a frame can be.
# given: sql changes the database first, home replaces the home folder, folders are made in it, and
# license, update and fonts pick a made-up answer from the network (config/config.blood).
const screens = [
    [name from label do see given];

    [Welcome "" Onboarding $"idle;($welcome)" "" {sql: $no_projects}]
    ["Welcome hovered" Welcome Hover "hover:720,450;wait:600" "" {}]
    ["Welcome pieces" Welcome Click "key:enter;wait:900" "" {}]
    ["Welcome spiral" "Welcome pieces" Wait "wait:2600" "" {}]
    ["Welcome logo" "Welcome spiral" Wait "wait:2400" "" {}]
    ["Set up agents" "Welcome logo" Wait "wait:3500;idle" "Install" {}]
    ["Welcome tour" "Set up agents" Install "click:@Install;wait:1500;idle" "frame:Stereo 01" {}]
    ["Tour 01 · Welcome" "Welcome tour" "Zoom to frame 1" "frame:Stereo 01 · Welcome;key:shift+2;wait:400;idle" "" {}]
    ["Tour 02 · Rename the record" "Welcome tour" "Zoom to frame 2" "frame:Stereo 02 · Rename the record;key:shift+2;wait:400;idle" "" {}]
    ["Tour 03 · Change the color" "Welcome tour" "Zoom to frame 3" "frame:Stereo 03 · Change the color;key:shift+2;wait:400;idle" "" {}]
    ["Tour 04 · Design a B-side" "Welcome tour" "Zoom to frame 4" "frame:Stereo 04 · Design a B-side;key:shift+2;wait:400;idle" "" {}]
    ["Tour 05 · New project" "Welcome tour" "Zoom to frame 5" "frame:Stereo 05 · New project;key:shift+2;wait:400;idle" "" {}]
    ["Setup reopened" "Welcome tour" "Welcome and setup in ⌘K" $"($welcome);key:esc;wait:2500;idle" "button:Done" {}]
    ["Setup changed" "Setup reopened" "Tick an agent" "click:@Claude Code" "button:Update" {}]
    ["Agents detected" "Set up agents" "Has agents" "" "" {folders: [.claude .kiro]}]
    ["Setup failed" "Set up agents" "Can't write" "click:@Install" "Try again" {home: /var/empty}]
    ["Agent failed" "Agents detected" "Skill already there" "click:@Install" "Try again" {folders: [.claude/skills/designobo .kiro]}]

    [Projects "" Projects "idle" "project:Fidelity loop" {}]
    ["No projects" Projects "Nothing yet" "idle" "New project" {sql: $no_projects}]
    ["Sort menu" Projects Sort "click:@Last edited" "menuitem:Name" {}]
    ["Card hovered" Projects Hover "hover:@Fidelity loop" "Star Fidelity loop" {}]
    ["Project menu" "Card hovered" "Right click" "rclick:@Fidelity loop" "menuitem:Delete project" {}]
    ["Rename project" "Project menu" Rename "click:@Rename project" "" {}]
    ["Delete project" "Project menu" Delete "click:@Delete project" "button:Delete project" {}]
    ["Project deleted" "Delete project" Confirm "click:@button:Delete project" "" {}]
    ["Project duplicated" "Project menu" Duplicate "click:@Duplicate project;idle" "" {}]
    [Favorites "Card hovered" Star "click:@Star Fidelity loop;idle" "" {}]
    [Palette Projects "⌘K" "key:cmd+k" "" {}]
    ["Palette results" Palette Type "type:comp" "" {}]
    ["Palette without results" Palette "No match" "type:zzzz" "Nothing matches." {}]

    [Themes "" Themes "idle;click:@Themes;idle" "theme:Neutral" {}]
    ["Preset menu" Themes "Right click" "rclick:@theme:Neutral" "menuitem:Duplicate" {}]
    ["Your themes" "Preset menu" Duplicate "click:@menuitem:Duplicate;idle" "" {}]
    ["Theme card menu" "Your themes" "Right click" "rclick:@theme:Neutral copy" "menuitem:Edit theme" {}]
    ["Edit theme" "Theme card menu" "Edit theme" "click:@menuitem:Edit theme;wait:300;idle" "Change primary" {}]
    ["Edit theme in dark" "Edit theme" Dark "click:@radio:Dark;idle" "" {}]
    ["Edit theme color" "Edit theme" "Click a color" "click:@Change primary" "" {}]
    ["Rename theme" "Theme card menu" Rename "click:@menuitem:Rename" "" {}]
    ["Delete theme" "Theme card menu" Delete "click:@menuitem:Delete…" "button:Delete theme" {}]
    ["Theme deleted" "Delete theme" Confirm "click:@button:Delete theme" "" {}]

    [Editor "" Project "open:Fidelity loop;idle" "tab:Layers" {}]
    ["Empty page" Editor "New page" "click:@button:New page;idle" "Copy prompt" {}]
    ["Prompt copied" "Empty page" Copy "click:@Copy prompt" "" {}]
    [Layers Editor Layers "click:@tab:Layers;idle" "" {}]
    ["No layers" Layers "Empty page" "click:@tab:Pages;click:@button:New page;idle;click:@tab:Layers;idle" "" {}]
    ["Project options" Editor "Click the name" "click:@Project options" "menuitem:Delete project" {}]
    ["Rename in the sidebar" "Project options" Rename "click:@menuitem:Rename project" "" {}]
    ["Page menu" Editor "Right click a page" "rclick:@page:Main" "menuitem:Rename page" {}]
    ["Rename page" "Page menu" Rename "click:@menuitem:Rename page" "" {}]
    ["Last page stays" "Page menu" Delete "click:@menuitem:Delete page" "" {}]
    ["Delete page" Editor "Delete one of many" "open:Astryx;idle;rclick:@page:Gallery;click:@menuitem:Delete page" "button:Delete page" {}]
    ["Project rules" Editor Rules "click:@tab:Rules" "Project rules" {}]
    ["Page rules" "Project rules" "This page" "click:@tab:This page" "" {}]
    ["Export format" Editor Format "click:@button:Format" "menuitem:PNG" {}]
    ["Export scale" Editor Scale "click:@button:Scale" "menuitem:3x" {}]
    [Exported Editor Export "select:103-0;idle;click:@button:Export;wait:1500" "" {}]
    ["Zoom menu" Editor Zoom "click:@button:Zoom" "menuitem:Zoom to fit" {}]
    ["Sidebar hidden" Editor "Hide sidebar" "click:@Hide sidebar;idle" "" {}]
    [Focus Editor F "click:@button:Focus;idle" "" {}]
    [Full Editor Full "click:@button:Full;idle" "" {}]
    ["Hand tool" Editor H "click:@button:Hand" "" {}]
    ["Palette in a project" Editor "⌘K" "key:cmd+k" "" {}]
    ["Frame search" Editor "⌘F" "key:cmd+f" "" {}]

    ["Nothing selected" "" "Design tab" "open:Fidelity loop;idle" "Pick background color" {}]
    ["Background picker" "Nothing selected" "Click the color" "click:@Pick background color" "" {}]
    ["Frame selected" "Nothing selected" "Click a frame" "click:@tab:Layers;click:@layer:Landing;idle" "Corner radius" {}]
    ["Frame menu" "Frame selected" "Right click" "rclick:@frame:Landing" "menuitem:Make preview" {}]
    ["Preview made" "Frame menu" "Make preview" "click:@menuitem:Make preview" "" {}]
    ["Reference copied" "Frame selected" "⌘C" "key:cmd+c" "" {}]
    ["Fill picker" "Frame selected" "Click the fill" "click:@Pick fill color" "" {}]
    ["Stroke added" "Frame selected" "Add stroke" "click:@Add stroke;idle" "Stroke width" {}]
    ["Fill hidden" "Frame selected" "Hide fill" "click:@Hide fill;idle" "" {}]
    ["Several selected" "Nothing selected" "Shift click" "select:103-0,104-0;idle" "" {}]
    ["Frame with a theme" "Nothing selected" "Project with a theme" $"($theme);click:@Choose theme;click:@Neutral;idle;click:@tab:Design;select:103-0;idle" "radio:Dark" {}]
    ["Theme corners" "Frame with a theme" "Click the corners" "click:@Theme corners" "menuitem:radius-md" {}]
    ["Custom color" "Frame with a theme" "Click the fill" "click:@Pick fill color" "radio:Custom" {}]
    ["Theme colors" "Custom color" Theme "click:@radio:Theme" "" {}]
    ["Frame in dark" "Frame with a theme" Dark "click:@radio:Dark;idle" "" {}]
    ["Text selected" "Nothing selected" "Click a text" "select:103-69;wait:300;idle" "Font weight" {}]
    ["Text being edited" "Text selected" Enter "key:shift+2;idle;key:enter" "" {}]
    ["Note selected" "Nothing selected" "Write a note" "camon:103-0,1;key:t;click:700,800;type:A note;key:esc;idle" "Font weight" {}]
    ["Weight menu" "Text selected" "Click the weight" "click:@Font weight" "menuitem:Bold" {}]
    ["Text color picker" "Text selected" "Click the color" "click:@Pick text color color" "" {}]
    ["Component selected" "Nothing selected" "Click an instance" "open:Notes v2 — components;page:Screens;idle;select:161-1;wait:300;idle" "" {}]
    ["Layer of a component" "Component selected" "Click inside it" "select:161-1/159-8;idle" "button:Go to component" {}]
    ["Component detached" "Component selected" Detach "click:@button:Detach;idle" "" {}]

    ["Font picker" "" Fonts "open:Fidelity loop;idle;select:103-69;wait:300;idle;click:@Font;wait:500" "Use font" {}]
    ["Font downloading" "Font picker" "Click a font" "click:@Montserrat" "" {fonts: stuck}]
    ["Font previewed" "Font picker" Downloaded "click:@Montserrat;wait:300" "" {}]
    ["Font not downloaded" "Font picker" "Download failed" "click:@Montserrat;wait:300" "Try again" {fonts: broken}]
    ["Font starred" "Font picker" Star "click:@button:Star" "" {}]
    ["Starred fonts" "Font starred" Starred "click:@button:Starred" "" {}]
    ["No starred fonts" "Font picker" Starred "click:@button:Starred" "No starred fonts yet" {}]
    ["Font category" "Font picker" "Pick a category" "click:@button:Serif" "" {}]
    ["Font search" "Font picker" Type "click:@Search fonts;type:mont" "" {}]
    ["No fonts found" "Font picker" "No match" "click:@Search fonts;type:zzzz" "" {}]
    ["No fonts of yours" "Font picker" Yours "click:@button:Yours" "No fonts of your own yet" {}]
    ["Installed fonts" "Font picker" Installed "click:@button:Installed;wait:500" "" {}]
    ["Font file added" "Font picker" "Drop a .ttf" "drop-file:assets/fonts/FunnelDisplay-Variable.ttf@window;wait:500" "" {}]
    ["Remove font" "Font file added" Remove "hover:@option:Funnel Display;click:@Remove font" "" {}]
    ["Not a font file" "Font picker" "Drop another file" "drop-file:AGENTS.md@window;wait:500" "" {}]

    ["No theme" "" "Theme tab" $"($theme)" "Choose theme" {}]
    ["Theme menu" "No theme" "Click the theme" "click:@Choose theme" "menuitem:New theme" {}]
    ["Theme in use" "Theme menu" "Pick a preset" "click:@Neutral;idle" "Change primary" {}]
    ["Theme in dark" "Theme in use" Dark "click:@radio:Dark;idle" "" {}]
    ["No CSS to paste" "Theme menu" "Paste CSS variables" "click:@menuitem:Paste CSS variables" "" {}]
    ["New theme" "Theme menu" "New theme" "click:@menuitem:New theme;wait:300;idle" "Theme name" {}]
    ["Theme color" "Theme in use" "Click a color" "click:@Change primary" "Hex" {}]
    ["Theme changed" "Theme color" "Pick another" "click:@Hex;key:cmd+a;type:7C3AED;key:enter;idle" "button:Save" {}]
    ["Theme saved" "Theme changed" Save "click:@button:Save;idle" "" {}]
    ["Leave without saving" "Theme changed" "Switch themes" "click:@Choose theme;click:@menuitem:New theme" "button:Cancel" {}]
    ["Theme font" "Theme in use" "Click a font" "wheel:1300,600|-1200;idle;click:@Change font-sans;idle" "Serif" {}]
    ["Theme radius" "Theme in use" "Click the radius" "wheel:1300,600|-1200;idle;click:@Change radius" "button:Close" {}]
    ["Theme shadows" "Theme in use" "Click the shadows" "wheel:1300,600|-1200;idle;click:@Change shadows" "button:Close" {}]
    ["Theme spacing" "Theme in use" "Click the spacing" "wheel:1300,600|-1200;idle;click:@Change spacing" "button:Close" {}]

    [License "" License "idle;click:@Commercial trial" "30 days left" {}]
    [Licensed License Activate $"($activate)" "status:Active · licensed to Jane Doe" {license: ok}]
    ["License removed" Licensed Remove "click:@Remove from this Mac" "Free for personal use" {}]
    ["Wrong key" License "Wrong key" $"($activate)" "That key isn't valid" {license: wrong-key}]
    ["Key on 3 Macs" License "3 Macs already" $"($activate)" "This key is already on 3 Macs" {license: full}]
    ["Polar busy" License Busy $"($activate)" "Polar is busy" {license: busy}]
    ["Polar unreachable" License "No network" $"($activate)" "Couldn't reach Polar" {license: offline}]

    ["Trial expired" "" "Trial over" "idle" "banner:Using Designobo at work?" {sql: "INSERT INTO prefs VALUES ('first_seen', unixepoch() - 31 * 86400);"}]
    ["Trial expired in Settings" "Trial expired" "Click the button" "click:@Trial expired" "" {}]
    ["Trial banner closed" "Trial expired" "Not now" "click:@Not now" "" {}]
    ["License expired" "" "License over" "idle;wait:300" "License expired" {license: ended, sql: $"($licensed)"}]
    ["License expired in Settings" "License expired" "Click the button" "click:@License expired" "Renew to keep using it for work" {}]
    ["License not checked" "" "License offline" "idle;wait:300" "License not checked" {license: offline, sql: $"($licensed)", days: 15}]
    ["License not checked in Settings" "License not checked" "Click the button" "click:@License not checked" "status:Not checked for 14 days" {}]

    [Shortcuts "" Shortcuts "idle;key:cmd+/;idle" "Search shortcuts" {}]
    ["Shortcut search" Shortcuts Type "type:zoom;wait:100" "Zoom to fit" {}]
    ["Shortcuts without results" Shortcuts "No match" "type:zzzz;wait:100" "Nothing matches." {}]
    ["Shortcut hovered" Shortcuts Hover "hover:@label:Search frames;wait:100" "Remove shortcut" {}]
    ["Shortcut recorder" Shortcuts "Click its keys" "click:@Record the shortcut of Search frames;wait:300" "Press the new shortcut" {}]
    ["Shortcut pressed" "Shortcut recorder" "Press keys" "key:shift+cmd+f;wait:700" "" {}]
    ["Shortcut taken" "Shortcut recorder" "Another command has it" "key:cmd+k;wait:100" "button:Replace" {}]
    ["Shortcut not allowed" "Shortcut recorder" "Can't be used" "key:cmd+z;wait:100" "“Undo” always has it" {}]
    ["Shortcut changed" "Shortcut pressed" "Wait, or ↵" "key:enter;wait:300;move:20,20;idle" "Reset all" {}]
    ["Shortcut replaced" "Shortcut taken" Replace "click:@button:Replace;wait:300;move:20,20;idle" "button:Reset to ⌘K" {}]

    ["About" "" "Updates in Settings" "idle:1;key:cmd+,;click:@About" "button:Check for updates" {update: current}]
    ["Update channel" About "Click the channel" "click:@Nightly" "menuitem:Stable" {}]
    ["Ahead of stable" "Update channel" Stable "click:@menuitem:Stable;wait:300" "" {update: behind}]
    ["Checking for updates" About Check "" "Checking for updates…" {update: checking}]
    ["Update check failed" About "No network" "" "button:Try again" {update: offline}]
    ["Update available" About Found "" "button:Download" {update: ready}]
    ["Update downloading" "Update available" Download "click:@button:Download" "" {update: downloading}]
    ["Update ready" "Update available" Downloaded "click:@button:Download;wait:300" "Restart to update" {}]
    ["Update damaged" "Update available" "Bad download" "click:@button:Download;wait:300" "button:Try again" {update: damaged}]

    ["Up to date in the top bar" "" "Updates in the top bar" "idle:1" "Check for updates" {update: current}]
    ["Checking in the top bar" "Up to date in the top bar" Check "" "" {update: checking}]
    ["Check failed in the top bar" "Up to date in the top bar" "No network" "" "" {update: offline}]
    ["Update in the top bar" "Up to date in the top bar" Found "" "Download update" {update: ready}]
    ["Downloading in the top bar" "Update in the top bar" Download "click:@Download update" "" {update: downloading}]
    ["Restart in the top bar" "Update in the top bar" Downloaded "click:@Download update;wait:300" "Restart to update" {}]
]

def bin [] { $env.DESIGNOBO_BIN? | default build/designobo-test }

def chain [name: string] {
    let screen = $screens | where name == $name | first
    if $screen.from == "" { [$screen] } else { chain $screen.from | append $screen }
}

def shoot [out: string, name: string] {
    let path = chain $name
    let given = $path | get given | reduce {|it, all| $all | merge $it }
    let dir = $"($out)/run/($name)"
    let db = $"($dir)/app.db"
    mkdir $dir ...($given.folders? | default [] | each {|folder| $"($dir)/($folder)" })
    cp $"($out)/run/base.db" $db
    if $given.sql? != null { ^sqlite3 $db ($given.sql | str replace DAYS ($given.days? | default 2 | into string)) }

    let png = $"($out)/($name).png"
    let see = $path | last | get see
    let look = if $see == "" { [] } else { [$"see:@($see)"] }
    let steps = $path | get do | append $look | append $"shot:($png)" | where { $in != "" } | str join ";wait:300;"
    mut flags = [
        --db $db
        --do $steps
        --size 1440x900
        --hz 60
        --fake-polar ($given.license? | default offline)
    ]
    let update = $given.update? | default ""
    if $update != "" { $flags ++= [--fake-update $update] }
    let fonts = $given.fonts? | default "inter"
    if $fonts != "" { $flags ++= [--fake-fonts $fonts] }
    let run_flags = $flags | append [--virtual-clock]
    let run = with-env {HOME: ($given.home? | default $dir)} {
        ^timeout 60 (bin) ...$run_flags app o+e>| complete
    }

    if not ($png | path exists) { return $"FAIL ($name): ($run.stdout | lines | last 2 | str join ' ')" }
    ^sips -s format jpeg -s formatOptions 85 $png --out $"($out)/($name).jpg" | ignore
    rm $png
    $"ok   ($name)"
}

def "main shoot" [out: string, ...names: string] {
    let out = $out | path expand
    cd $repo
    if $env.DESIGNOBO_BIN? == null { ensure-built }
    rm -rf $"($out)/run"
    mkdir $"($out)/run"
    ^(bin) --db $"($out)/run/base.db" seed | ignore
    ^sqlite3 $"($out)/run/base.db" 'PRAGMA wal_checkpoint(TRUNCATE)' | ignore

    let names = if ($names | is-empty) { $screens | get name } else { $names }
    let results = $names | par-each --keep-order --threads 4 {|name| shoot $out $name }
    $results | each { print $in } | ignore
    rm -rf $"($out)/run"
    if ($results | any { str starts-with FAIL }) { exit 1 }
}

# A column per step and a row per ending; a screen sits level with its first way on.
def tree [name: string, col: int, row: int] {
    $screens | where from == $name | reduce --fold [{name: $name, col: $col, row: $row}] {|it, placed|
        let next = if ($placed | length) == 1 { $row } else { ($placed | get row | math max) + 1 }
        $placed | append (tree $it.name ($col + 1) $next)
    }
}

# Empties the page and fills it again.
def place [out: string, page: string] {
    let old = cli ls -page $page | parse -r '(?m)^  (frame|section) (?<id>\d+) ' | get id
    if ($old | is-not-empty) { cli delete ($old | str join ,) | ignore }

    let ids = $screens | reduce --fold {} {|screen, ids|
        let made = cli add-image $page $"($out)/($screen.name).jpg" -w 1440 -name $screen.name
        $ids | insert $screen.name ($made | parse -r '^frame (?<id>\d+)' | get 0.id)
    }

    # Sections side by side, starting a new line past 36000.
    mut x = 0
    mut y = 0
    mut line = 0
    for root in ($screens | where from == "") {
        let cells = tree $root.name 0 0
        if $x > 36000 {
            $x = 0
            $y += $line
            $line = 0
        }
        for cell in $cells {
            let at = [($x + $cell.col * 2100) ($y + $cell.row * 1150)] | into string
            cli move ($ids | get $cell.name) -x $at.0 -y $at.1 | ignore
        }
        for cell in ($cells | skip 1) {
            let screen = $screens | where name == $cell.name | first
            cli arrow ($ids | get $screen.from) ($ids | get $screen.name) -label $screen.label -from-side right -to-side left | ignore
        }
        cli new-section $page $root.label ($cells | each {|cell| $ids | get $cell.name } | str join ,) -as keep | ignore
        $x += (($cells | get col | math max) + 1) * 2100
        $line = [$line ((($cells | get row | math max) + 2) * 1150)] | math max
    }
}

def main [--project: string = "Designobo", --page: string = "Main", --db: path] {
    cd $repo
    use-cli $db

    let id = find-page $project $page $"Every screen of the app, shot by ($marker). Each run makes it again."
    if not (cli ls -page $id | lines | any {|line| ($line | str starts-with "  description:") and ($line | str contains $marker) }) {
        error make {msg: $"page ($id) \"($page)\" wasn't made by ($marker), so it stays as it is: use another --page"}
    }

    let out = "build/screens" | path expand
    main shoot $out
    place $out $id
}
