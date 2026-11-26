#!/usr/bin/env nu
use lib.nu repo

def main [doui?: path] {
    let doui = $doui | default $env.DOUI_DIR? | default ($env.HOME | path join projects doui)
    cd $doui
    ^mise run dist
    let rev = ^git rev-parse --short HEAD | str trim
    let dirty = ^git status --porcelain | str trim | is-not-empty
    let version = if $dirty { $"($rev)-dirty" } else { $rev }

    let target = $repo | path join vendor doui
    ^rsync -a --delete ($doui | path join build dist doui/) $"($target)/"
    $"($version)\n" | save -f ($target | path join VERSION)
    print $"synced doui ($version) into vendor/doui"
}
