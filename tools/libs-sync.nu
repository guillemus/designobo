#!/usr/bin/env nu
# Copies the local dui checkout's built library (DUI_DIR, or ~/projects/dui) into libs/dui.
use lib.nu repo
use dui-lib.nu [tag stamp-library]

def version [dir: string] {
    let rev = ^git -C $dir rev-parse --short HEAD | str trim
    let dirty = if (^git -C $dir status --porcelain | is-not-empty) { "-dirty" } else { "" }
    $"($rev)($dirty)"
}

def main [] {
    let dui = $env.DUI_DIR? | default ($env.HOME | path join projects/dui)
    do { cd $dui; ^mise run dist }
    let version = version $dui
    let source = $dui | path join build/dist/dui
    let target = $repo | path join libs/dui
    let library = $source | path join libdui_darwin_arm64.a
    if not ($library | path exists) { error make {msg: $"($library) isn't there"} }

    mkdir $target
    for file in ["libdui_darwin_arm64.a" "LICENSE"] {
        let from = $source | path join $file
        if ($from | path exists) { ^cp -cf $from ($target | path join $file) }
    }
    $"($version)\n" | save -f ($target | path join VERSION)
    # Without a stamp the next build downloads the release over this library.
    stamp-library
    print $"synced dui ($version) into libs/dui"

    let changed = ^git -C $dui diff --quiet $tag -- deps | complete
    if $changed.exit_code != 0 {
        print $"dui's deps/ changed since ($tag): tag a dui release and update tools/dui-lib.nu, or fresh clones link the old library"
    }
}
