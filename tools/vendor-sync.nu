#!/usr/bin/env nu
# Builds local checkouts of our dependencies and copies them into vendor/.
# To add one, add an entry to `deps`: where its checkout lives (an env var overrides it),
# how to build it, and which of its folders becomes vendor/<name>.
use lib.nu repo

const deps = {
    dui: { env: DUI_DIR, dir: "projects/dui", build: [mise run dist], out: "build/dist/dui" }
}

def sync [name: string] {
    let dep = $deps | get $name
    let src = $env | get -o $dep.env | default ($env.HOME | path join $dep.dir)
    cd $src
    run-external ...$dep.build
    let rev = ^git rev-parse --short HEAD | str trim
    let dirty = ^git status --porcelain | str trim | is-not-empty
    let version = if $dirty { $"($rev)-dirty" } else { $rev }

    let target = $repo | path join vendor $name
    ^rsync -a --delete $"($src | path join $dep.out)/" $"($target)/"
    $"($version)\n" | save -f ($target | path join VERSION)
    print $"synced ($name) ($version) into vendor/($name)"
}

# Sync the named dependencies, or all of them.
def main [...names: string] {
    let known = $deps | columns
    let names = if ($names | is-empty) {
        $known
    } else {
        $names
    }

    let unknown = $names | where $it not-in $known
    if ($unknown | is-not-empty) {
        error make { msg: $"unknown: ($unknown | str join ', '). Known: ($known | str join ', ')" }
    }

    for name in $names {
        sync $name
    }
}
