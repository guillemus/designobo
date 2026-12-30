#!/usr/bin/env nu
# Compares the renderer with Chrome on the CSS fixtures: `mise run test:css [prefix...] [-update] [-keep]`.
# Chrome draws what changed while css-test builds, then css-test draws them all in a few parts.
use ../../tools/lib.nu [repo run-together checkout-lock take-locks with-gpu-slot-for]

const script = path self
# How many Chromes, and how many css-tests, draw at once. Each waits for a GPU slot first.
const parts = 4
const limit = 20min

def css-test [] { "./build/css-test" }

def build [] {
    cd $repo
    mkdir ((css-test) | path dirname)
    ^blood build css.main --release -o (css-test) | complete
}

def --wrapped main [...args: string] {
    take-locks [(checkout-lock css)] $script $args
    cd $repo
    let args = $args | where { is-not-empty }
    let shards = 0..<$parts | each {|part| $"-shard=($part)/($parts)" }

    let chrome = $shards | each {|shard|
        {name: $"Chrome ($shard)", run: {|| with-gpu-slot-for $limit node tests/css/chrome.mjs ...$args $shard }}
    }
    if (run-together --quiet [{name: "build css-test", run: {|| build }} ...$chrome]) > 0 { exit 1 }

    # -update writes one baseline.json, so one process draws them all.
    let drawing = if "-update" in $args { [""] } else { $shards }
    let failed = run-together ($drawing | each {|shard|
        {name: $"css-test ($shard)", run: {|| with-gpu-slot-for $limit (css-test) ...$args $shard }}
    })
    if $failed > 0 { exit 1 }
}
