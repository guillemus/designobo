#!/usr/bin/env nu
# `mise dev`: opens the dev app, closing one already open, and rebuilds and reopens it
# whenever the app quits with ⌘R (exit code 75, RESTART_EXIT in src/main.odin).
use lib.nu *

const restart_exit = 75

cd $repo
let pidfile = "build/dev.pid"
let bin = $env.DEV_BIN? | default ./build/designobo-dev
let task = $env.DEV_BUILD? | default build:dev
stop-previous $pidfile

$env.DESIGNOBO_DB = "tmp/dev.db"
$env.DESIGNOBO_DEV_RUNNER = "1"
if not ("tmp/dev.db" | path exists) { ^$bin seed | ignore }

$nu.pid | save --force $pidfile

mut code = 0
loop {
    $code = exit-code $bin app
    if $code != $restart_exit { break }

    print "designobo: rebuilding"
    if (exit-code mise run $task) != 0 { break }
}

let saved_pid = open --raw $pidfile | str trim
if $saved_pid == ($nu.pid | into string) { rm -f $pidfile }

exit $code
