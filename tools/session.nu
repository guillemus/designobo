#!/usr/bin/env nu
use lib.nu *

const usage = "A recorded session of the app, driven by an agent or by hand, to see what happened afterwards:

  tools/session.nu start [name]   the app, hidden, on a fresh copy of the test designs, recording
  tools/session.nu do STEP...     drive it (src/script.odin's steps: snapshot, click:@Focus, ...)
  tools/session.nu cli ARGS...    designobo (the CLI) on the session's database, noted in the log and video
  tools/session.nu shot           save what the app shows now and print the png's path
  tools/session.nu stop           finish: prints the video, its contact sheet and the logs

Everything lands in build/sessions/NAME: video.mp4, video-sheet.png, video.log (each step and
what it said, at its time in the video) and app.log; its database is tmp/session-NAME.db
(SESSION_DB to change it). Idle time between commands is cut from the video, and it records
faster than it plays. SESSION_VIDEO=0 drives it without recording."

def app [] { $env.DESIGNOBO_BIN? | default ./build/designobo-fast }

def current [] { $"($env.SESSION_ROOT? | default build/sessions)/current" }

def dir [] {
    if not (current | path exists) {
        print -e "no session: tools/session.nu start"
        exit 1
    }
    open --raw (current) | str trim
}

def without-done [] { lines | where { $in != "" and not ($in | str starts-with "done in") } | str join "\n" }

def say [text: string] { if $text != "" { print $text } }

def main [] {
    print -e $usage
    exit 2
}

def "main start" [name?: string] {
    cd $repo
    if (current | path exists) { try { stop --quiet } }
    if $env.DESIGNOBO_BIN? == null { ensure-built }
    let name = $name | default (stamp)
    let d = $"($env.SESSION_ROOT? | default build/sessions)/($name)"
    let db = $env.SESSION_DB? | default $"tmp/session-($name).db"
    rm -rf $d
    rm-db $db
    mkdir $d ($db | path dirname)
    $db | save --force $"($d)/db"
    with-env {DESIGNOBO_DB: $db} { ^(app) seed | ignore }
    let vars = {
        DESIGNOBO_DB: $db
        DESIGNOBO_SIZE: ($env.DESIGNOBO_SIZE? | default 1440x900)
        DESIGNOBO_CONTROL: ($env.DESIGNOBO_CONTROL? | default 1)
    }
    with-env $vars { detach $"($d)/app.log" (app) } | save --force $"($d)/pid"
    $d | save --force (current)
    if ($env.SESSION_VIDEO? | default "1") == "0" {
        ^(app) ctl idle | ignore
    } else {
        say (^(app) ctl idle $"record:($d)/video.mp4" | without-done)
    }
}

def --wrapped "main do" [...steps: string] {
    cd $repo
    let r = ^(app) ctl ...$steps | complete
    print --no-newline $r.stdout
    print --no-newline --stderr $r.stderr
    exit $r.exit_code
}

def --wrapped "main cli" [...args: string] {
    cd $repo
    let d = dir
    ^(app) ctl $"note:$ designobo ($args | str join ' ')" | ignore
    let r = with-env {DESIGNOBO_DB: (open --raw $"($d)/db" | str trim)} { ^(app) ...$args o+e>| complete }
    print --no-newline $r.stdout
    for line in ($r.stdout | lines | first 20 | where { $in != "" }) { ^(app) ctl $"log:  ($line)" | ignore }
    exit $r.exit_code
}

def "main shot" [] {
    cd $repo
    let d = dir
    let n = ls $d | where { ($in.name | path basename) starts-with "shot-" } | length
    let p = $"($d)/shot-($n + 1).png"
    ^(app) ctl idle $"shot:($p)" | ignore
    print $p
}

def "main stop" [] {
    cd $repo
    stop
}

def stop [--quiet] {
    let d = dir
    let said = ^(app) ctl caption: record-stop quit | complete | get stdout | without-done
    if not $quiet { say $said }
    let pid = open --raw $"($d)/pid" | str trim | into int
    for _ in 1..500 {
        if not (alive $pid) { break }
        sleep 10ms
    }
    rm -f (current) $"($d)/pid"
    if $quiet { return }
    if ($"($d)/video.mp4" | path exists) {
        let errors = open --raw $"($d)/video.log" | lines | where { str contains "FAIL " } | length
        print $"video  ($d)/video.mp4"
        print $"sheet  ($d)/video-sheet.png"
        print $"log    ($d)/video.log \(($errors) errors)"
    }
    print $"app    ($d)/app.log"
}
