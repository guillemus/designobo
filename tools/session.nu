#!/usr/bin/env nu
use lib.nu *

const usage = "A recorded session of the app, driven by an agent or by hand, to see what happened afterwards:

  tools/session.nu start [name]   the app, hidden, on a fresh copy of the test designs, recording
  tools/session.nu do STEP...     drive it (drive/script.blood's steps: snapshot, click:@Focus, ...)
  tools/session.nu cli ARGS...    designobo (the CLI) on the session's database, noted in the log and video
  tools/session.nu shot           save what the app shows now and print the png's path
  tools/session.nu stop           finish: prints the video, its contact sheet and the logs

Everything lands in build/sessions/NAME: video.mp4, video-sheet.png, video.log (each step and
what it said, at its time in the video) and app.log; its database is tmp/session-NAME.db
(SESSION_DB to change it). Idle time between commands is cut from the video, and it records
faster than it plays. SESSION_VIDEO=0 drives it without recording."

def app [] { $env.DESIGNOBO_BIN? | default ./build/designobo-test }

def sessions-root [] { $env.SESSION_ROOT? | default build/sessions }

def current [] { $"(sessions-root)/current" }

def ctl-flags [] {
    let db = open --raw $"((dir))/db" | str trim
    let size = $env.SESSION_SIZE? | default 1440x900
    let control = $env.SESSION_CONTROL? | default 1
    [--db $db --size $size --control $control]
}

def dir [] {
    if not (current | path exists) {
        print -e "no session: tools/session.nu start"
        exit 1
    }

    open --raw (current) | str trim
}

def without-done [] {
    lines
        | where { $in != "" and not ($in | str starts-with "done in") }
        | str join "\n"
}

def say [text: string] {
    if $text != "" { print $text }
}

# Stops with a command's exit code when it failed, saying what it said.
def need [ran: record] {
    if $ran.exit_code == 0 { return }

    print --no-newline --stderr $ran.stdout $ran.stderr
    exit $ran.exit_code
}

# Text for a step that logs it: a script ends its steps at ; and at new lines, with no way to escape them.
def one-step [text: string] { $text | str replace --all ";" "；" | str replace --all "\n" " " }

def main [] {
    print -e $usage
    exit 2
}

def "main start" [name?: string] {
    cd $repo
    if (current | path exists) {
        try { stop --quiet }
    }
    if $env.DESIGNOBO_BIN? == null { ensure-built }

    let name = $name | default (stamp)
    let session_dir = $"(sessions-root)/($name)"
    let db = $env.SESSION_DB? | default $"tmp/session-($name).db"
    rm -rf $session_dir
    rm-db $db
    mkdir $session_dir ($db | path dirname)
    $db | save --force $"($session_dir)/db"
    need (^(app) --db $db seed | complete)

    let size = $env.SESSION_SIZE? | default 1440x900
    let control = $env.SESSION_CONTROL? | default 1
    let pid = detach $"($session_dir)/app.log" (app) --db $db --size $size --control $control app
    $pid | save --force $"($session_dir)/pid"
    $session_dir | save --force (current)

    let video = $env.SESSION_VIDEO? | default "1"
    if $video == "0" {
        need (^(app) --db $db --control $control ctl idle | complete)
    } else {
        let ran = ^(app) --db $db --control $control ctl idle $"record:($session_dir)/video.mp4" | complete
        need $ran
        say ($ran.stdout | without-done)
    }
}

def --wrapped "main do" [...steps: string] {
    cd $repo
    let result = ^(app) ...(ctl-flags) ctl ...$steps | complete
    print --no-newline $result.stdout
    print --no-newline --stderr $result.stderr
    exit $result.exit_code
}

def --wrapped "main cli" [...args: string] {
    cd $repo
    let session_dir = dir
    need (^(app) ...(ctl-flags) ctl (one-step $"note:$ designobo ($args | str join ' ')") | complete)

    let db = open --raw $"($session_dir)/db" | str trim
    let result = ^(app) --db $db ...$args o+e>| complete
    print --no-newline $result.stdout

    let shown_lines = $result.stdout | lines | first 20 | where { $in != "" }
    for line in $shown_lines {
        need (^(app) ...(ctl-flags) ctl (one-step $"log:  ($line)") | complete)
    }
    exit $result.exit_code
}

def "main shot" [] {
    cd $repo
    let session_dir = dir
    let shots = ls $session_dir | where { ($in.name | path basename) starts-with "shot-" }
    let next = ($shots | length) + 1
    let png = $"($session_dir)/shot-($next).png"

    need (^(app) ...(ctl-flags) ctl idle $"shot:($png)" | complete)
    print $png
}

def "main stop" [] {
    cd $repo
    stop
}

def stop [--quiet] {
    let session_dir = dir
    let stopped = ^(app) ...(ctl-flags) ctl caption: record-stop quit | complete
    let said = $stopped.stdout | without-done
    if not $quiet { say $said }

    let pid = open --raw $"($session_dir)/pid" | str trim | into int
    for _ in 1..500 {
        if not (alive $pid) { break }

        sleep 10ms
    }
    rm -f (current) $"($session_dir)/pid"
    if $quiet { return }

    if ($"($session_dir)/video.mp4" | path exists) {
        let log = $"($session_dir)/video.log"
        let errors = open --raw $log | lines | where { str contains "FAIL " } | length
        print $"video  ($session_dir)/video.mp4"
        print $"sheet  ($session_dir)/video-sheet.png"
        print $"log    ($log) \(($errors) errors)"
    }
    print $"app    ($session_dir)/app.log"
    if $stopped.exit_code != 0 { exit $stopped.exit_code }
}
