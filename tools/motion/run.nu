#!/usr/bin/env nu
use ../lib.nu [repo exit-code collections]

const restart_exit = 75

def build [] {
    let flags = [
        ...(collections)
        -out:build/motion
        -o:none
        -debug
        -vet-unused
        $env.LINK
    ]
    (exit-code odin build tools/motion ...$flags) == 0
}

def --wrapped main [...args: string] {
    cd $repo
    let args = $args | where { $in != "" }
    if not (build) { exit 1 }
    if ($args | is-not-empty) { exec ./build/motion ...$args }

    loop {
        let code = exit-code ./build/motion
        if $code != $restart_exit { exit $code }

        print "motion: rebuilding"
        while not (build) {
            print "motion: fix the build, then press Enter"
            input | ignore
        }
    }
}
