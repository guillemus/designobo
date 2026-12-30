#!/usr/bin/env nu
# Downloads dui's macOS library, which git doesn't have, from the dui release below, unless it's here
# already. A stamp beside it says for which tag it was put there, so a checkout that moves on to
# another tag gets the new one. libs-sync.nu copies a locally built one instead, and stamps it too.
use lib.nu repo

# When dui's deps/ changes, tag a dui release and update both.
export const tag = "v0.2.1"
const sha256 = "7481fc1d6153eb7d1f85a0bb931fa6e07fc7366b95f5a12bcd734bbbdd6ff1cb"

const file = "libdui_darwin_arm64.a"
const stamp_file = $"($repo)/libs/dui/($file).tag"

# Says that the library in libs/dui goes with this tag.
export def stamp-library [] {
    mkdir ($stamp_file | path dirname)
    $"($tag)\n" | save --force $stamp_file
}

def main [] {
    let url = $"https://github.com/duiorg/dui/releases/download/($tag)/($file)"
    let target = $repo | path join libs/dui $file
    let stamped = try { open --raw $stamp_file | str trim } catch { "" }
    if ($target | path exists) and $stamped == $tag { return }

    # A fresh clone has no libs/dui.
    mkdir ($target | path dirname)
    # Named by process: two builds can start at once.
    let partial = $repo | path join libs/dui $"download-($nu.pid).a"

    print $"downloading ($file) ($tag)"
    try { ^curl -fsSL --retry 3 -o $partial $url } catch {
        rm -f $partial
        error make {msg: $"can't download ($url)"}
    }
    let got = open --raw $partial | hash sha256
    if $got != $sha256 {
        rm -f $partial
        error make {msg: $"($url) has SHA-256 ($got), expected ($sha256)"}
    }
    rm -f $stamp_file
    mv -f $partial $target
    stamp-library
}
