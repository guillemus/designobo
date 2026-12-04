#!/usr/bin/env nu
use lib.nu *

cd $repo
let home = $"($repo)/build/onboarding"
let pidfile = "build/onboarding.pid"
stop-previous $pidfile

let db = $"($repo)/tmp/onboarding.db"
rm -rf $home
rm-db $db
mkdir $home tmp

$nu.pid | save --force $pidfile
let code = with-env {HOME: $home, DESIGNOBO_DB: $db} { exit-code ./build/designobo app }

let saved_pid = open --raw $pidfile | str trim
if $saved_pid == ($nu.pid | into string) { rm -f $pidfile }

exit $code
