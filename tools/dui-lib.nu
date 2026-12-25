#!/usr/bin/env nu
# Downloads dui's macOS library, which git doesn't have, from the dui release below. libs-sync.nu
# copies a locally built one instead.
use lib.nu repo

# When dui's deps/ changes, tag a dui release and update both.
export const tag = "v0.2.0"
const sha256 = "f26834289e8c30fe591f800640ee2346161c0f395902f37d59a4bb0dec3297a5"

def main [] {
    let file = "libdui_darwin_arm64.a"
    let url = $"https://github.com/guillemus/dui/releases/download/($tag)/($file)"
    let target = $repo | path join libs/dui $file
    let partial = $"($target).partial"

    print $"downloading ($file) ($tag)"
    ^curl -fsSL --retry 3 -o $partial $url
    let got = open --raw $partial | hash sha256
    if $got != $sha256 {
        rm -f $partial
        error make {msg: $"($url) has SHA-256 ($got), expected ($sha256)"}
    }
    mv -f $partial $target
}
