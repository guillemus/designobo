#!/usr/bin/env nu
use lib.nu run-case
use ../../tools/lib.nu ensure-built

const repo = path self ../..

def stem [file: string] { $file | path parse | get stem }

def main [...prefixes: string] {
    cd $repo
    let dir = $env.HEADLESS_ROOT? | default "build/test/headless" | path expand
    let port = $env.HEADLESS_PORT? | default 47600 | into int
    let jobs = $env.HEADLESS_JOBS? | default 8 | into int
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

    let started = date now
    rm -rf $"($dir)/results"
    let results = $cases | enumerate | par-each --keep-order --threads $jobs {|case|
        run-case $case.item ($port + $case.index) $dir false
    }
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

    let video = $env.HEADLESS_VIDEO? | default "1"
    if ($failed | is-not-empty) and $video == "1" {
        $failed | enumerate | par-each --threads $jobs {|case|
            let file = $"tests/headless/cases/($case.item).nu"
            run-case $file ($port + 500 + $case.index) $dir true
        } | ignore

        for name in $failed {
            let video = $"($dir)/($name)/video/video.mp4"
            if ($video | path exists) { print $"video ($video)" }
        }
    }

    if ($failed | is-not-empty) { exit 1 }
}
