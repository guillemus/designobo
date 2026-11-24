#!/usr/bin/env nu
const here = path self .

def main [--check] {
    cd $here
    let tmp = mktemp -d
    open --raw gpu.wgsl | lines | each {|line|
        let line = $line
        | str replace -r '@group\(0\) @binding\(0\) (var<uniform> viewport)' '@group(1) @binding(0) $1'
        | str replace -r '@group\(0\) @binding\(1\) (var smp)' '@group(2) @binding(4242) $1'
        let n = $line | parse -r '@group\(0\) @binding\((?<n>\d+)\)' | get n.0?
        if $n == null { $line } else {
            $line | str replace $"@group\(0) @binding\(($n))" $"@group\(2) @binding\((($n | into int) - 2))"
        }
    } | str join "\n" | $in + "\n" | save $"($tmp)/gpu.wgsl"
    ^naga --keep-coordinate-space $"($tmp)/gpu.wgsl" $"($tmp)/gpu.spv"

    let spv = open --raw $"($tmp)/gpu.spv" | into binary
    rm -rf $tmp
    let hits = $spv | bytes index-of --all 0x[21 00 00 00 92 10 00 00]
    | where {|i| $i >= 8 and ($spv | bytes at ($i - 8)..($i - 5)) == 0x[47 00 04 00] }
    if ($hits | length) != 1 { error make {msg: "sampler binding not found"} }
    let at = $hits.0 + 4
    let spv = bytes build ($spv | bytes at 0..($at - 1)) 0x[00 00 00 00] ($spv | bytes at ($at + 4)..)

    if not $check {
        $spv | save --force gpu.spv
    } else if (open --raw gpu.spv | into binary) != $spv {
        print -e "src/render/gpu.spv is stale: run src/render/spv.nu"
        exit 1
    }
}
