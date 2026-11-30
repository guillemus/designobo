#!/usr/bin/env nu
use lib.nu run-case
use ../../tools/lib.nu ensure-built

const repo = path self ../..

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

    let cases = glob tests/headless/cases/*.nu | sort
    | where {|f| ($prefixes | is-empty) or ($prefixes | any {|p| $f | path parse | get stem | str starts-with $p }) }
    if ($cases | is-empty) {
        print $"no cases match ($prefixes | str join ' ')"
        exit 2
    }

    let started = date now
    rm -rf $"($dir)/results"
    let results = $cases | enumerate | par-each --keep-order --threads $jobs {|c| run-case $c.item ($port + $c.index) $dir false }
    $results | str join "\n" | save --force $"($dir)/results.txt"
    print ($results | str join "\n")

    let failed = $results | where { str starts-with FAIL } | each { lines | first | split row ' ' | get 1 }
    let took = (date now) - $started | into int | $in // 1_000_000_000
    print $"(($cases | length) - ($failed | length)) passed, ($failed | length) failed in ($took)s"

    if ($failed | is-not-empty) and ($env.HEADLESS_VIDEO? | default "1") == "1" {
        $failed | enumerate | par-each --threads $jobs {|c|
            run-case $"tests/headless/cases/($c.item).nu" ($port + 500 + $c.index) $dir true
        } | ignore
        for name in $failed {
            let video = $"($dir)/($name)/video/video.mp4"
            if ($video | path exists) { print $"video ($video)" }
        }
    }
    if ($failed | is-not-empty) { exit 1 }
}
