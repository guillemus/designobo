#!/usr/bin/env nu
use ../lib.nu [repo exit-code collections]

def build [] { (exit-code odin build tools/motion ...(collections) -out:build/motion -o:none -debug -vet-unused $env.LINK) == 0 }

def --wrapped main [...args: string] {
    cd $repo
    let args = $args | where { $in != "" }
    if not (build) { exit 1 }
    if ($args | is-not-empty) { exec ./build/motion ...$args }
    loop {
        let code = exit-code ./build/motion
        if $code != 75 { exit $code }
        print "motion: rebuilding"
        while not (build) {
            print "motion: fix the build, then press Enter"
            input | ignore
        }
    }
}
