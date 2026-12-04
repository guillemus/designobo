#!/usr/bin/env nu
# Frame times of UI-heavy scripted runs, for comparing two builds: tools/ui-bench.nu BIN [RUNS]
# BIN must be built with -define:DESIGNOBO_TRACE=true, like build/designobo-trace (mise build:trace).

const run_env = {DESIGNOBO_HZ: "60", DESIGNOBO_SIZE: "1440x900", DESIGNOBO_FONTS: "offline"}
const warmup_frames = 20

def moves [count: int, y0: int, y1: int, x: int] {
    0..<$count
        | each {|i| $"move:($x),($y0 + ($i * ($y1 - $y0) // $count))" }
        | str join ";"
}

def frame-times [trace: string] {
    open --raw $trace
        | lines
        | where { str starts-with "frame\t" }
        | each { split row "\t" | get 3 | into float }
        | skip $warmup_frames
}

def run-scene [bin: string, dir: string, name: string, run: int, steps: string] {
    let db = $"($dir)/($name)-($run).db"
    let trace = $"($dir)/($name)-($run).tsv"
    cp $"($dir)/base.db" $db

    let vars = $run_env | merge {DESIGNOBO_DB: $db, DESIGNOBO_TRACE: $trace, DESIGNOBO_DO: $steps}
    with-env $vars { ^$bin app o+e>| ignore }
    frame-times $trace
}

def measure [bin: string, dir: string, name: string, runs: int, steps: string] {
    let times = 1..$runs
        | each {|run| run-scene $bin $dir $name $run $steps }
        | flatten
        | sort
    let frames = $times | length

    {
        scene: $name
        frames: $frames
        p50: ($times | get ($frames // 2) | math round -p 3)
        p95: ($times | get ($frames * 95 // 100) | math round -p 3)
        mean: ($times | math avg | math round -p 3)
    }
}

def main [bin: string, runs: int = 3] {
    let bin = $bin | path expand
    let dir = mktemp -d
    with-env {DESIGNOBO_DB: $"($dir)/base.db"} { ^$bin seed | ignore }

    let scenes = {
        dashboard: $"idle;(moves 120 100 800 700)"
        editor: $"open:Fidelity loop;idle;click:@tab:Layers;click:@layer:Landing;wait:200;idle;(moves 120 100 600 200);(moves 120 100 700 1300)"
        palette: $"idle;key:cmd+k;wait:200;type:fidelity;(moves 60 200 500 700)"
    }
    $scenes | columns | each {|name|
        let steps = $scenes | get $name
        measure $bin $dir $name $runs $steps
    } | print

    rm -rf $dir
}
