#!/usr/bin/env nu
# Builds the local dui checkout (DUI_DIR, or ~/projects/dui) and copies it into libs/dui.
use lib.nu repo

def main [] {
    let src = $env.DUI_DIR? | default ($env.HOME | path join projects/dui)
    cd $src
    ^mise run dist
    let rev = ^git rev-parse --short HEAD | str trim
    let dirty = if (^git status --porcelain | is-not-empty) { "-dirty" } else { "" }

    let target = $repo | path join libs dui
    ^rsync -a --delete $"($src)/build/dist/dui/" $"($target)/"
    $"($rev)($dirty)\n" | save -f ($target | path join VERSION)
    print $"synced dui ($rev)($dirty) into libs/dui"
}
