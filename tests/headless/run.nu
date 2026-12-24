#!/usr/bin/env nu
use lib.nu run-case
use ../../tools/lib.nu ensure-built

const repo = path self ../..

def stem [file: string] { $file | path parse | get stem }

def main [...prefixes: string] {
    cd $repo
    let dir = $env.HEADLESS_ROOT? | default "build/test/headless" | path expand
    let port = $env.HEADLESS_PORT? | default 47600 | into int
    let jobs = $env.HEADLESS_JOBS? | default (sys cpu | length) | into int
    mkdir $dir tmp

    if $env.DESIGNOBO_BIN? == null { ensure-built }
    let app = $env.DESIGNOBO_BIN? | default build/designobo-fast | path expand

    let base = $"($dir)/base.db"
    rm -f $base $"($base)-wal" $"($base)-shm"
    with-env {DESIGNOBO_DB: $base} { ^$app seed | ignore }
    ^sqlite3 $base 'PRAGMA wal_checkpoint(TRUNCATE)' | ignore

    let cases = glob tests/headless/cases/*.nu | sort | where {|file|
        ($prefixes | is-empty) or ($prefixes | any {|prefix| stem $file | str starts-with $prefix })
    }
    if ($cases | is-empty) {
        print $"no cases match ($prefixes | str join ' ')"
        exit 2
    }

    # The slowest first, by the last run's times, so that none is left running alone at the end.
    # One without a time may be slow, so it goes before them.
    let times_file = $"($dir)/times.nuon"
    let times = try { open $times_file } catch { {} }
    let queue = $cases | sort-by --reverse {|file| $times | get -o (stem $file) | default 1day }

    let started = date now
    rm -rf $"($dir)/results"
    let runs = $queue | enumerate | par-each --threads $jobs {|case|
        let began = date now
        let result = run-case $case.item ($port + $case.index) $dir
        {name: (stem $case.item), result: $result, took: ((date now) - $began)}
    } | sort-by name
    let new_times = $runs | reduce --fold $times {|run, all| $all | upsert $run.name $run.took }
    $new_times | save --force $times_file

    let results = $runs | get result
    let report = $results | str join "\n"
    $report | save --force $"($dir)/results.txt"
    print $report

    let failed = $results
        | where { str starts-with FAIL }
        | each { lines | first | split row ' ' | get 1 }
    let failed_count = $failed | length
    let passed_count = ($cases | length) - $failed_count
    let took = (date now) - $started | into int | $in // 1_000_000_000
    print $"($passed_count) passed, ($failed_count) failed in ($took)s"

    if ($failed | is-not-empty) { exit 1 }
}
