#!/usr/bin/env nu
# Builds and runs the tests of the design engine, the database, the renderer and the instances at the
# same time, and those of the test scripts themselves: `mise run test`. Fails when any part does. Each is built only when something changed.
use ../tools/lib.nu [repo collections run-together with-gpu-slot-for]

const link = "-extra-linker-flags:-Wl,-no_warn_duplicate_libraries"
# The database, the renderer and the instances share globals, so their tests run one at a time.
const one_thread = "-define:ODIN_TEST_THREADS=1"

# How long a suite that draws may keep its slot. They take seconds.
const limit = 5min

# --draws: it opens the GPU, so it waits for a slot.
def --wrapped suite [name: string, source: string, --draws, ...flags: string] {
    let bin = $"build/($name)-test"
    let all = [
        ...(collections)
        -build-mode:test
        -o:minimal
        -use-separate-modules
        -define:ODIN_TEST_TRACK_MEMORY=false
        ...$flags
    ]
    let run = {||
        let built = ^tools/build.nu $bin $source ...$all | complete
        if $built.exit_code != 0 {
            $built
        } else if $draws {
            with-gpu-slot-for $limit $"./($bin)"
        } else {
            ^$"./($bin)" | complete
        }
    }
    {name: $source, run: $run}
}

def main [] {
    cd $repo
    let failed = run-together [
        (suite design src/design)
        (suite db src/db $one_thread)
        (suite --draws render src/render $one_thread -define:THREAD_CHECKS=true $link)
        (suite --draws instances tests/instances $one_thread $link)
        {name: tests/harness.nu, run: {|| ^$nu.current-exe --no-config-file tests/harness.nu | complete }}
        {name: tests/css/judge.test.mjs, run: {|| ^node --test tests/css/judge.test.mjs | complete }}
    ]
    if $failed > 0 { exit 1 }
}
