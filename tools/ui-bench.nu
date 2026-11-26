#!/usr/bin/env nu
# Frame times of UI-heavy scripted runs, for comparing two builds: tools/ui-bench.nu BIN [RUNS]
# BIN must be built with -define:DESIGNOBO_TRACE=true, like build/designobo-trace (mise build:trace).

def moves [n: int, y0: int, y1: int, x: int] {
    0..<$n | each {|i| $"move:($x),($y0 + ($i * ($y1 - $y0) // $n))" } | str join ";"
}

def main [bin: string, runs: int = 3] {
    let bin = $bin | path expand
    let dir = mktemp -d
    let base = $"($dir)/base.db"
    with-env {DESIGNOBO_DB: $base} { ^$bin seed | ignore }
    let scenes = {
        dashboard: $"idle;(moves 120 100 800 700)"
        editor: $"open:Fidelity loop;idle;click:@layer:Landing;wait:200;idle;(moves 120 100 600 200);(moves 120 100 700 1300)"
        palette: $"idle;key:cmd+k;wait:200;type:fidelity;(moves 60 200 500 700)"
    }
    let env_base = {DESIGNOBO_HZ: "60", DESIGNOBO_SIZE: "1440x900", DESIGNOBO_FONTS: "offline"}
    $scenes | columns | each {|name|
        let times = 1..$runs | each {|r|
            let db = $"($dir)/($name)-($r).db"
            cp $base $db
            let trace = $"($dir)/($name)-($r).tsv"
            with-env ($env_base | merge {DESIGNOBO_DB: $db, DESIGNOBO_TRACE: $trace, DESIGNOBO_DO: ($scenes | get $name)}) { ^$bin o+e>| ignore }
            open --raw $trace | lines | where { str starts-with "frame\t" } | each { split row "\t" | get 3 | into float } | skip 20
        } | flatten | sort
        let n = $times | length
        {scene: $name, frames: $n, p50: ($times | get ($n // 2) | math round -p 3), p95: ($times | get ($n * 95 // 100) | math round -p 3), mean: ($times | math avg | math round -p 3)}
    } | print
    rm -rf $dir
}
