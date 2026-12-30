#!/usr/bin/env nu
# Copies the prebuilt dui static library into the Blood packages that link it, so no package reads
# outside itself. Up to date, it runs no commands at all.
use lib.nu repo

# Copies src to dst unless dst is already a copy of it.
def sync-binary [src: string, dst: string] {
    if ($dst | path exists) {
        let s = (ls $src).0
        let d = (ls $dst).0
        if $s.size == $d.size and $s.modified <= $d.modified { return }
    }
    mkdir ($dst | path dirname)
    ^cp -cpf $src $dst
}

def ensure-dui-lib [] {
    let source = $repo | path join libs/dui/libdui_darwin_arm64.a
    if not ($source | path exists) {
        ^$nu.current-exe --no-config-file ($repo | path join tools/dui-lib.nu)
        if not ($source | path exists) { error make {msg: $"($source) is still missing after tools/dui-lib.nu"} }
    }
    sync-binary $source ($repo | path join text/native/lib/libdui_darwin_arm64.a)
    sync-binary $source ($repo | path join media/native/lib/libdui_darwin_arm64.a)
}

export def ensure-blood-native [] {
    ensure-dui-lib
}

def main [] { ensure-blood-native }
