#!/usr/bin/env nu
use lib.nu repo

def main [dui?: path] {
    let dui = $dui | default $env.DUI_DIR? | default ($env.HOME | path join projects dui)
    cd $dui
    ^mise run dist
    let rev = ^git rev-parse --short HEAD | str trim
    let dirty = ^git status --porcelain | str trim | is-not-empty
    let version = if $dirty { $"($rev)-dirty" } else { $rev }

    let target = $repo | path join vendor dui
    ^rsync -a --delete ($dui | path join build dist dui/) $"($target)/"
    $"($version)\n" | save -f ($target | path join VERSION)
    print $"synced dui ($version) into vendor/dui"
}
