#!/usr/bin/env nu
# Tests of the test scripts themselves, with stubs in place of the app and of what is slow: that what
# goes wrong fails them. Each runs in a checkout of its own with the real scripts, in a temporary folder that goes away however they end.
use ../tools/lib.nu [port-locks repo run-together with-gpu-slot-for]
use lib.nu *

const script = path self

# Copies scripts into a new checkout. Its path has no links, as the scripts find it so.
def checkout [...files: string] {
    let root = mktemp --directory --tmpdir-path $env.HARNESS_DIR checkout.XXXXXX | path expand
    for file in $files {
        mkdir ($"($root)/($file)" | path dirname)
        cp $"($repo)/($file)" $"($root)/($file)"
    }
    $root
}

def stub [file: string, text: string] {
    mkdir ($file | path dirname)
    $"#!/bin/sh\n($text)\n" | save --force $file
    ^chmod +x $file
}

def --wrapped run-in [root: string, vars: record, ...cmd: string] {
    cd $root
    # Failures so far are this script's.
    hide-env -i FAILS
    with-env $vars { ^($cmd.0) ...($cmd | skip 1) o+e>| complete }
}

# What the live part runs, with a session.nu that always works, on an app that does as told.
def --env e2e [] {
    let root = checkout tests/e2e.nu tests/lib.nu tools/lib.nu
    stub $"($root)/tools/session.nu" "exit 0"
    let app = $"($root)/app"

    let part = {|name: string| run-in $root {DESIGNOBO_BIN: $app} $nu.current-exe --no-config-file tests/e2e.nu $name }

    stub $app 'case "$1" in seed) echo no seed; exit 1;; esac'
    let ran = do $part live
    is ($ran.exit_code != 0) "e2e fails when the app can't seed"
    has $ran.stdout "seeding tmp/e2e.db exited with 1" "and says so"

    # The app says all that the license part looks for, then exits with an error.
    let license = r#'case "$1" in
  seed) sqlite3 "$DESIGNOBO_DB" "CREATE TABLE prefs (key TEXT PRIMARY KEY, value)";;
  license) echo "license Personal Active Ended Offline"; exit 0;;
  app) echo "FAIL shot:x.png: can't save it"; exit 1;;
esac'#
    stub $app $license
    let ran = do $part license
    is ($ran.exit_code != 0) "e2e fails when a shot does"
    has $ran.stdout "the app of license-personal exited with 1" "for each app that exits with an error"
    has $ran.stdout "the app of license-remove exited with 1" "also the last of those that run at once"

    stub $app 'case "$1" in write) exit 3;; esac'
    let ran = do $part live
    has $ran.stdout "FAIL every agent's write succeeds" "e2e fails when one of the writes at once does"

    stub $"($root)/tools/session.nu" 'case "$*" in "do click:@nothing like this") echo nothing like this; exit 0;; esac; exit 4'
    let ran = do $part session
    has $ran.stdout "tools/session.nu start e2e exited with 4" "e2e fails when a session's command does"
    has $ran.stdout "FAIL aiming at nothing fails" "and when one that should fail doesn't"

    stub $"($root)/tools/session.nu" 'echo nothing like this; exit 139'
    let ran = do $part session
    has $ran.stdout "FAIL aiming at nothing fails" "or crashes instead"

    stub $app r#'case "$1" in
  new-frame) echo 'frame 7 "Agent card"';;
  screenshot) echo "designobo: can't save build/test/e2e/agent.png";;
esac'#
    let ran = do $part editor
    has $ran.stdout "FAIL the CLI draws the frame" "a picture the CLI can't save isn't one it drew"

}

# A second run of a suite stops before it touches what the first one uses.
def --env locks [] {
    let root = checkout tests/e2e.nu tests/board.nu tests/lib.nu tools/lib.nu tests/css/run.nu tests/headless/run.nu tests/headless/lib.nu
    use headless/lib.nu root-id
    let headless = $"headless-(root-id $'($root)/build/test/headless')"
    for suite in [
        [name, script, kept];
        [e2e, tests/e2e.nu, build/test/e2e/run.log]
        [board, tests/board.nu, build/test/board/ids.nuon]
        [css, tests/css/run.nu, build/css/out/kept.png]
        [$headless, tests/headless/run.nu, build/test/headless/results/kept]
    ] {
        let lock = $"($root)/tmp/locks/($suite.name)"
        let kept = $"($root)/($suite.kept)"
        mkdir ($lock | path dirname) ($kept | path dirname)
        touch $kept
        let ran = run-in $root {} lockf -k $lock $nu.current-exe --no-config-file $suite.script
        check $ran.exit_code 75 $"($suite.script) stops when another run has the lock"
        has $ran.stdout "already locked" "and says so"
        is ($kept | path exists) "without deleting anything"
    }

    # Once it has the lock, what it runs doesn't inherit it.
    "use tools/lib.nu [checkout-lock take-locks]
const script = path self
def main [...args: string] {
    take-locks [(checkout-lock mine) (checkout-lock other)] $script $args
    print $\"locked, ($args | str join ,), ($env.SUITE_LOCK? | default none)\"
    exit 7
}" | save $"($root)/mine.nu"
    let ran = run-in $root {} $nu.current-exe --no-config-file mine.nu a "b c"
    check $ran.stdout "locked, a,b c, none\n" "a script starts over under its lock, with its arguments"
    check $ran.exit_code 7 "and gives its exit code"
    let ran = run-in $root {} lockf -k tmp/locks/other $nu.current-exe --no-config-file mine.nu
    check $ran.exit_code 75 "it needs all of its locks"

    # Another folder of results, but the ports of a run that is on, in any checkout.
    let ports = 61000
    let vars = {HEADLESS_ROOT: $"($root)/build/test/other", HEADLESS_PORT: ($ports + 150)}
    let ran = run-in $root $vars lockf -k (port-locks $ports 1).0 $nu.current-exe --no-config-file tests/headless/run.nu
    check $ran.exit_code 75 "headless runs with a port in common don't run at once"
    has $ran.stdout "already locked" "and the second says so"
    check (port-locks 47600 123) (port-locks 47799 1) "ports of one block share its lock"
    check (port-locks 47750 100 | length) 2 "a range over two blocks takes both"
    is ((port-locks 47600 200).0 not-in (port-locks 47800 200)) "ranges without a port in common don't meet"

    # The ports on which apps are told of writes count too.
    use headless/lib.nu [case-ports run-locks]
    let count = glob $"($repo)/tests/headless/cases/*.nu" | length
    let default = run-locks 47600 $count
    let meets = {|port: int| run-locks $port $count | any { $in in $default } }
    let last = case-ports 47600 ($count - 1)
    is ((port-locks $last.control 1).0 in $default) "a headless run locks its last case's port"
    is ((port-locks ($last.notify + 15) 1).0 in $default) "and all on which that case's app is told of writes"
    is (do $meets 45000) "a run can't be driven on the ports where another's apps are told of writes"
    is (do $meets 47800) "or share those"
    is (not (do $meets 44800)) "2800 below the default ports it has its own"

    is ((root-id /a/headless) != (root-id /b/headless)) "folders of the same name don't share databases"
    check (root-id /a/headless) (root-id /a/headless/) "and each always has the same ones"
}

# The library of a checkout that moves on to another tag, or that libs:sync built.
def --env library [] {
    # In a hook, git says which repository it works on, and -C doesn't change that.
    hide-env -i ...($env | columns | where { str starts-with GIT_ })
    let root = checkout tools/dui-lib.nu tools/libs-sync.nu tools/lib.nu
    let lib = $"($root)/libs/dui/libdui_darwin_arm64.a"
    mkdir ($lib | path dirname)
    let hash = "pinned" | hash sha256
    open --raw $"($root)/tools/dui-lib.nu"
        | str replace --regex 'const sha256 = "[0-9a-f]+"' $'const sha256 = "($hash)"'
        | save --force $"($root)/tools/dui-lib.nu"
    # curl -fsSL --retry 3 -o FILE URL
    stub $"($root)/bin/curl" $"echo asked >> ($root)/asked; printf '%s' \"$SAYS\" > \"$5\""
    # The commits below are nobody's: no signing, hooks or templates of the user's.
    let vars = {
        PATH: ($env.PATH | prepend $"($root)/bin")
        SAYS: "pinned"
        GIT_CONFIG_GLOBAL: /dev/null
        GIT_CONFIG_NOSYSTEM: "1"
    }
    let install = {|says: string| run-in $root ($vars | update SAYS $says) $nu.current-exe --no-config-file tools/dui-lib.nu }
    let asked = {|| try { open --raw $"($root)/asked" | lines | length } catch { 0 } }

    "old" | save $lib
    do $install pinned
    check (open --raw $lib) "pinned" "a library without a stamp is replaced"
    do $install pinned
    check (do $asked) 1 "the pinned one isn't downloaded again"

    "v0.1.0\n" | save --force $"($lib).tag"
    "old" | save --force $lib
    let ran = do $install tampered
    is ($ran.exit_code != 0) "a download with another hash fails"
    check (open --raw $lib) "old" "and leaves what was there"
    do $install pinned
    check (open --raw $lib) "pinned" "an older tag's library is replaced"

    rm $lib
    do $install pinned
    check (open --raw $lib) "pinned" "a missing library is downloaded, stamp or not"

    # libs:sync, from checkouts whose builds are already there.
    for name in [dui dsql] {
        let from = $"($root)/from/($name)"
        mkdir $"($from)/build/dist/dui" $"($from)/dsql"
        "local" | save $"($from)/build/dist/dui/libdui_darwin_arm64.a"
        with-env $vars {
            ^git -C $from init --quiet
            ^git -C $from -c user.name=t -c user.email=t commit --quiet --allow-empty -m t
        }
    }
    stub $"($root)/bin/mise" "exit 0"
    let sync_vars = $vars | merge {DUI_DIR: $"($root)/from/dui", DSQL_DIR: $"($root)/from/dsql"}
    let before = do $asked
    let ran = run-in $root $sync_vars $nu.current-exe --no-config-file tools/libs-sync.nu
    check $ran.exit_code 0 "libs:sync works"
    do $install pinned
    check (open --raw $lib) "local" "and the library it built is kept"
    check (do $asked) $before "without a download"
}

# tools/session.nu, with an app that fails the steps it's told to.
def --env session [] {
    let root = checkout tools/session.nu tools/lib.nu
    stub $"($root)/app" r#'case "$1" in
  ctl) shift; for step in "$@"; do
    printf '%s\n' "$step" >> told
    case "$step" in $BAD) echo "FAIL $step"; exit 1;; esac
  done;;
  html) printf 'color: red; quit\nmore\n';;
esac'#
    mkdir $"($root)/build/sessions/s"
    "build/sessions/s" | save $"($root)/build/sessions/current"
    "x.db" | save $"($root)/build/sessions/s/db"
    let session = {|bad: string, ...args: string|
        run-in $root {DESIGNOBO_BIN: $"($root)/app", BAD: $bad} $nu.current-exe --no-config-file tools/session.nu ...$args
    }

    let ran = do $session none cli html "a;b"
    check $ran.exit_code 0 "a session runs the CLI"
    check (open --raw $"($root)/told") "note:$ designobo html a；b\nlog:  color: red； quit\nlog:  more\n" "a ; in what it logs doesn't start a step"
    check (do $session "note:*" cli html "1").exit_code 1 "it fails when the app can't take the note"
    check (do $session "log:*" cli html "1").exit_code 1 "or a line of the log"
    check (do $session "shot:*" shot).exit_code 1 "or a shot"
}

def --env limits [] {
    let began = date now
    let ran = with-gpu-slot-for 1sec sh -c "echo drawing; sleep 60"
    check $ran.exit_code 124 "what hangs in a GPU slot is ended"
    has $ran.stderr "sh -c was ended after 1sec" "and says so"
    is ($ran.stdout | str contains "drawing") "with what it said"
    check (with-gpu-slot-for 1min sh -c "exit 3").exit_code 3 "the rest keep their exit code"

    let root = checkout tools/lib.nu
    stub $"($root)/bin/mise" 'echo "$@" >> asked; [ ! -f broken ] || { echo no compiler; exit 1; }'
    let vars = {PATH: ($env.PATH | prepend $"($root)/bin")}
    let build = {|| run-in $root $vars $nu.current-exe --no-config-file -c "use tools/lib.nu ensure-built; ensure-built" }
    mkdir $"($root)/build"
    touch $"($root)/build/designobo-fast"
    do $build
    check (open --raw $"($root)/asked") "run build:fast\n" "ensure-built leaves it to build:fast to know what's fresh"
    touch $"($root)/broken"
    let ran = do $build
    is ($ran.exit_code != 0) "and fails when it doesn't build"
    has $ran.stdout "no compiler" "saying why"
}

def --env "main part" [name: string] {
    match $name {
        e2e => { e2e }
        locks => { locks }
        library => { library }
        limits => { limits }
        session => { session }
        _ => { error make {msg: $"no part ($name)"} }
    }
    exit (fails)
}

def main [] {
    hide-env -i SUITE_LOCK DESIGNOBO_BIN HEADLESS_ROOT
    $env.HARNESS_DIR = mktemp --directory --tmpdir designobo-harness.XXXXXX
    # Whatever a part does, run-together comes back.
    let failed = run-together ([e2e locks library limits session] | each {|part|
        {name: $"harness ($part)", run: {|| ^$nu.current-exe --no-config-file $script part $part | complete }}
    })
    rm -rf $env.HARNESS_DIR
    if $failed > 0 { exit 1 }
}
