#!/usr/bin/env nu
# Runs `odin build SOURCE FLAGS... -out:OUT`, unless OUT is already that build: same flags, which carry
# the commit and whether the checkout is dirty (tools/stamp.nu), and same files. BUILD_FORCE=1 builds
# anyway.
#   tools/build.nu build/designobo-fast src -o:speed ...
use lib.nu repo

# Everything a build reads besides its own folder: the code, what it embeds (assets, the bench designs), the libraries it
# links, and mise.toml for the version of Odin.
const inputs = [src libs assets tests/bench/designs build/lib mise.toml tools/build.nu]

# Path, size and time of every input. A build made while a file changed keeps the older ones, so the
# next run builds again.
def input-stats [source: string] {
    ^find ...($inputs | append $source | uniq) -type f -exec stat -f "%N %z %Fm" "{}" +
}

def output-stat [out: string] { ^stat -f "%z %Fm" $out }

def --wrapped main [out: string, source: string, ...flags: string] {
    cd $repo
    let key = [$source ...$flags (input-stats $source | lines | sort | str join "\n")] | str join "\n" | hash sha256
    let key_file = $"build/keys/($out | path basename)"
    let built = try { open --raw $key_file } catch { "" }
    let forced = $env.BUILD_FORCE? == "1"
    if not $forced and ($out | path exists) and $built == $"($key) (output-stat $out)" { return }

    mkdir build/keys
    rm -f $key_file
    ^odin build $source $"-out:($out)" ...$flags
    $"($key) (output-stat $out)" | save --force --raw $key_file
}
