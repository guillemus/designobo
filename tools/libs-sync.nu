#!/usr/bin/env nu
# Builds the local dui checkout (DUI_DIR, or ~/projects/dui) and copies it into libs/dui.
use lib.nu repo

def main [] {
    let home_checkout = $env.HOME | path join projects/dui
    let src = $env.DUI_DIR? | default $home_checkout
    cd $src
    ^mise run dist

    let rev = ^git rev-parse --short HEAD | str trim
    let dirty = if (^git status --porcelain | is-not-empty) {
        "-dirty"
    } else {
        ""
    }
    let version = $"($rev)($dirty)"

    let target = $repo | path join libs dui
    ^rsync -a --delete $"($src)/build/dist/dui/" $"($target)/"
    $"($version)\n" | save -f ($target | path join VERSION)

    print $"synced dui ($version) into libs/dui"
}
