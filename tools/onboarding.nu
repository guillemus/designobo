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

ensure-built
$nu.pid | save --force $pidfile
# Setup writes shell config; these would send it to the real one.
hide-env -i ZDOTDIR XDG_CONFIG_HOME XDG_DATA_HOME
let code = with-env {HOME: $home} { exit-code ./build/designobo-test --db $db app }

let saved_pid = open --raw $pidfile | str trim
if $saved_pid == ($nu.pid | into string) { rm -f $pidfile }

exit $code
