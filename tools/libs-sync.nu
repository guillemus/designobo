#!/usr/bin/env nu
# Copies the local checkouts into libs/: dui (DUI_DIR, or ~/projects/dui), built first, and dsql
# (DSQL_DIR, or ~/projects/dsql).
use lib.nu repo
use dui-lib.nu [tag stamp-library]

def version [] {
    let rev = ^git rev-parse --short HEAD | str trim
    let dirty = if (^git status --porcelain | is-not-empty) { "-dirty" } else { "" }
    $"($rev)($dirty)"
}

def sync [name: string, src: string, dist: string] {
    cd $src
    let version = version
    let target = $repo | path join libs $name
    ^rsync -a --delete $"($src)/($dist)/" $"($target)/"
    $"($version)\n" | save -f ($target | path join VERSION)
    print $"synced ($name) ($version) into libs/($name)"
}

def main [] {
    let dui = $env.DUI_DIR? | default ($env.HOME | path join projects/dui)
    do { cd $dui; ^mise run dist }
    sync dui $dui build/dist/dui
    # rsync deleted the stamp, and without one the next build downloads the release over this library.
    stamp-library
    let changed = ^git -C $dui diff --quiet $tag -- deps | complete
    if $changed.exit_code != 0 {
        print $"dui's deps/ changed since ($tag): tag a dui release and update tools/dui-lib.nu, or fresh clones link the old library"
    }

    let dsql = $env.DSQL_DIR? | default ($env.HOME | path join projects/dsql)
    sync dsql $dsql dsql
}
