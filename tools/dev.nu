#!/usr/bin/env nu
# `mise dev`: opens the dev app, closing one already open, and rebuilds and reopens it
# whenever the app quits with ⌘R (exit code 75, RESTART_EXIT in desktop/main.blood).
use lib.nu *

const restart_exit = 75

cd $repo
let pidfile = "build/dev.pid"
let bin = $env.DEV_BIN? | default ./build/designobo-dev
stop-previous $pidfile

if not ("tmp/dev.db" | path exists) { ^$bin --db tmp/dev.db seed | ignore }

$nu.pid | save --force $pidfile

mut code = 0
loop {
    $code = exit-code $bin --db tmp/dev.db --dev-runner --sandbox app
    if $code != $restart_exit { break }

    print "designobo: rebuilding"
    let built = if $env.DEV_OPTIMIZED? == "1" {
        ^blood build desktop.dev.main --release -o $bin | complete
    } else {
        ^mise run build:dev | complete
    }
    if $built.exit_code != 0 { break }
}

let saved_pid = open --raw $pidfile | str trim
if $saved_pid == ($nu.pid | into string) { rm -f $pidfile }

exit $code
