#!/usr/bin/env nu
# Builds the native libraries from deps/ and copies them into the Blood packages that link them,
# so no package reads outside itself. Up to date, it runs no commands at all.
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

export def ensure-blood-native [] {
    ^$nu.current-exe --no-config-file ($repo | path join deps/build.nu)
    sync-binary ($repo | path join build/deps/libtext_deps.a) ($repo | path join text/native/lib/libtext_deps.a)
    sync-binary ($repo | path join build/deps/libresvg_ffi.a) ($repo | path join media/native/lib/libresvg_ffi.a)
    for stale in [
        ($repo | path join text/native/lib/libdui_darwin_arm64.a)
        ($repo | path join media/native/lib/libdui_darwin_arm64.a)
    ] {
        if ($stale | path exists) { rm -f $stale }
    }
}

def main [] { ensure-blood-native }
