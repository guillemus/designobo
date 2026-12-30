#!/usr/bin/env nu
# Render times per kind of design, compared with baseline.json or with another commit (README.md).
use ../../tools/lib.nu [repo]
use lib.nu [out claim builds report]

const here = path self .
const baseline_file = path self baseline.json

# Frames of the seed (tests/fixtures/seed.sql); the rest of the cases are the files in designs/.
const seed_cases = [
    [name project frame];
    [logs-table 1 4]
    [component-sheet 2 36]
    [data-screen 2 88]
    [landing 3 103]
    [mobile-inbox 3 104]
    [kanban 9 164]
    [note 9 166]
    [canvas-studio 10 287]
    [canvas-comments 10 289]
    [canvas-vapor 10 304]
    [theme-gallery 10 326]
]

# Two builds measured in turns compare tighter than today against the baseline's day.
const times = [
    [key against baseline floor];
    [open_ms 0.12 0.30 0.5]
    [load_ms 0.08 0.20 0.03]
    [layout_ms 0.08 0.20 0.02]
    [draw_ms 0.08 0.20 0.02]
    [zoom_ms 0.08 0.20 0.02]
    [gpu_ms 0.10 0.25 0.1]
]
const counts = [nodes instances draw_calls]

# The workspace folder of a tree: the root here, or blood/ in an older commit.
def workspace-of [tree: string] {
    if ($tree | path join workspace.blood | path exists) { $tree } else { $tree | path join blood }
}

def build [tree: string, bin: string] {
    let native = $tree | path join tools/blood-native.nu
    if ($native | path exists) { ^$nu.current-exe --no-config-file $native }
    cd (workspace-of $tree)
    let built = ^blood build perf.bench.main --release -o $bin | complete
    if $built.exit_code != 0 { error make {msg: $"blood build perf.bench.main failed\n($built.stdout)($built.stderr)"} }
}

def seed-projects [] {
    let db = $"($out)/seed.db"
    rm -f $db
    open --raw $"($repo)/db/schema.sql" | ^sqlite3 $db
    open --raw $"($repo)/tests/fixtures/seed.sql" | ^sqlite3 $db

    for project in ($seed_cases.project | uniq) {
        let query = $"SELECT json_group_array\(json_object\('id', f.id, 'name', f.name, 'html', f.html, 'next_id', f.next_id))
            FROM frames f JOIN pages p ON p.id = f.page WHERE p.project = ($project)"
        ^sqlite3 $db $query | save --force $"($out)/project-($project).json"
    }
    rm -f $db
}

def all-cases [] {
    let written = glob $"($here)/designs/*.html" | sort | each {|file|
        {name: ($file | path parse | get stem), args: [$file]}
    }
    let seeded = $seed_cases | each {|case|
        {name: $case.name, args: [$"($out)/project-($case.project).json" $"($case.frame)"]}
    }
    let screens = $written | append $seeded
    $screens | append {name: board, args: [board ...($screens.args | flatten)]}
}

def run-case [bin: string, case: record] {
    let done = ^$bin $case.name ...$case.args | complete
    if $done.exit_code != 0 {
        print -e $"($case.name) failed\n($done.stderr)"
        exit 2
    }
    $done.stdout | from json
}

# Every case on every build, a round at a time, so what slows the machine down slows them all.
def measure [builds: list<record>, cases: list<record>, rounds: int] {
    let samples = 1..$rounds | each {|round|
        print -n -e $"\rround ($round)/($rounds)"
        let order = if $round mod 2 == 0 { $builds | reverse } else { $builds }

        $cases | each {|case|
            $order | each {|build| run-case $build.bin $case | insert build $build.name }
        } | flatten
    }
    print -e ""

    $samples | flatten
}

def main [
    ...prefixes: string    # only the cases whose names start with one of these
    --against: string      # compare with this commit or branch, both measured now
    --update               # record the results as baseline.json
    --rounds: int = 5      # processes per case
    --shots                # save what every case draws to build/bench/shots and stop
] {
    mkdir $"($out)/bin" $"($out)/shots"
    let cases = all-cases | where {|case|
        ($prefixes | is-empty) or ($prefixes | any {|prefix| $case.name | str starts-with $prefix })
    }
    if ($cases | is-empty) {
        print -e $"no case starts with ($prefixes | str join ', ')"
        exit 2
    }

    claim
    seed-projects
    let harness = open --raw $"($repo)/perf/bench/package.blood" | hash sha256 | str substring 0..7
    let builder = {|tree, bin| build $tree $bin }
    let to_measure = builds $against $harness $builder

    if $shots {
        for case in $cases {
            with-env {BENCH_SHOT: $"($out)/shots/($case.name).png"} { run-case $to_measure.0.bin $case | ignore }
        }
        print $"($out)/shots"
        return
    }

    let bench = {
        baseline: $baseline_file
        all: (all-cases | get name)
        times: $times
        best: [open_ms] # some opens take 10 ms more, by chance
        counts: $counts
        measure: {|names, rounds|
            let asked = if $names == null { $cases } else { $cases | where name in $names }
            measure $to_measure $asked $rounds
        }
        show: {|results| $results | table --index false --width 200 | print }
    }
    report $bench $rounds $against $update
}
