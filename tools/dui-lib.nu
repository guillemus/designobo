#!/usr/bin/env nu
# Downloads dui's macOS library, which git doesn't have, from the dui release below. libs-sync.nu
# copies a locally built one instead.
use lib.nu repo

# When dui's deps/ changes, tag a dui release and update both.
export const tag = "v0.1.0"
const sha256 = "86999d2ac05a7810d9d159a21c37c71eca800dd64af94873e1c3ee198d7bba86"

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
