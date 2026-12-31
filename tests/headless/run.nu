#!/usr/bin/env nu
use lib.nu [case-ports needs-gpu root-id run-case run-locks]
use ../../tools/lib.nu [ensure-built rm-db checkout-lock take-locks]

const repo = path self ../..
const script = path self

def stem [file: string] { $file | path parse | get stem }

# The libraries cases start from: the seed projects, and none.
def make-libraries [app: string, dir: string] {
    let seeded = $"($dir)/seeded.db"
    let empty = $"($dir)/empty.db"
    rm-db $seeded
    rm-db $empty
    ^$app --db $seeded seed | ignore
    touch $empty
    ^$app --db $empty projects | ignore
    ^sqlite3 $empty "INSERT INTO prefs (key, value) VALUES ('onboarded', '1')"
    for file in [$seeded $empty] {
        ^sqlite3 $file 'PRAGMA wal_checkpoint(TRUNCATE)' | ignore
    }
}

# Launch the real app with a visible window (--show) on a fresh DB to catch
# visible-only AppKit/Metal issues (e.g. wrong ObjC selectors in do_shell_show) without moving the pointer.
def visible-smoke [app: string, dir: string] {
    let db = $"($dir)/smoke.db"
    rm-db $db
    ^cp -c $"($dir)/empty.db" $db
    let ran = ^$app --db $db --show --do "idle;status" --offline-fonts --size 900x600 --timeout 15 app o+e>| complete
    rm-db $db
    if $ran.exit_code != 0 or not ($ran.stdout | str contains "at dashboard") {
        $"FAIL visible-smoke \(exit ($ran.exit_code)\)\n($ran.stdout | str trim)"
    } else {
        "ok   visible-smoke"
    }
}

def main [...prefixes: string] {
    cd $repo
    let dir = $env.HEADLESS_ROOT? | default "build/test/headless" | path expand
    let port = $env.HEADLESS_PORT? | default 47600 | into int
    # Its results are its own, and so are its apps' ports: on another run's it would drive that one's apps.
    let ports = run-locks $port (glob tests/headless/cases/*.nu | length)
    take-locks [(checkout-lock $"headless-(root-id $dir)") ...$ports] $script $prefixes
    # HEADLESS_JOBS is how many cases run at once in all, one per core unless set.
    let jobs = $env.HEADLESS_JOBS? | default (sys cpu | length) | into int | [$in 1] | math max
    mkdir $dir tmp

    if $env.DESIGNOBO_BIN? == null { ensure-built }
    let app = $env.DESIGNOBO_BIN? | default build/designobo-test | path expand

    make-libraries $app $dir

    let run_smoke = ($prefixes | is-empty) or ("visible-smoke" in $prefixes)
    let case_prefixes = $prefixes | where { $in != "visible-smoke" }
    let cases = if ($prefixes | is-not-empty) and ($case_prefixes | is-empty) {
        []
    } else {
        glob tests/headless/cases/*.nu | sort | where {|file|
            ($case_prefixes | is-empty) or ($case_prefixes | any {|prefix| stem $file | str starts-with $prefix })
        }
    }
    if ($cases | is-empty) and not $run_smoke {
        print $"no cases match ($prefixes | str join ' ')"
        exit 2
    }

    # The slowest first, by the last run's times, so that none is left running alone at the end.
    # One without a time may be slow, so it goes before them.
    let times_file = $"($dir)/times.nuon"
    let times = try { open $times_file } catch { {} }
    let queue = $cases | sort-by --reverse {|file| $times | get -o (stem $file) | default 1day }

    let check_shipped = $prefixes | is-empty
    let shipped_job = if $check_shipped {
        let log = $"($dir)/shipped-build.log"
        rm -f $log
        job spawn {
            let r = ^blood build desktop.main --dev -o build/designobo-unoptimized o+e>| complete
            {exit_code: $r.exit_code, out: $r.stdout} | to nuon | save --force $log
        }
    } else { null }

    let started = date now
    rm -rf $"($dir)/results"
    let indexed = $queue | enumerate | insert gpu {|case| needs-gpu $case.item }
    let drawing = $indexed | where gpu
    let others = $indexed | where not gpu
    # The ones that draw get up to half: no more than there are GPU slots for apps (drive/testing.blood).
    let drawing_jobs = [5 (if ($others | is-empty) { $jobs } else { $jobs // 2 }) ($drawing | length)] | math min
    let pools = if $drawing_jobs == 0 {
        [{threads: $jobs, cases: $indexed}]
    } else {
        [{threads: $drawing_jobs, cases: $drawing} {threads: ($jobs - $drawing_jobs), cases: $others}]
    }
    let runs = $pools | where { $in.cases | is-not-empty } | par-each {|pool|
        $pool.cases | par-each --threads $pool.threads {|case|
            let began = date now
            let result = run-case $case.item (case-ports $port $case.index) $dir
            {name: (stem $case.item), result: $result, took: ((date now) - $began)}
        }
    } | flatten | sort-by name
    let new_times = $runs | reduce --fold $times {|run, all| $all | upsert $run.name $run.took }
    $new_times | save --force $times_file

    let smoke_results = if $run_smoke { [(visible-smoke $app $dir)] } else { [] }
    let shipped_results = if $shipped_job != null {
        while ($shipped_job in (job list | get id)) { sleep 50ms }
        let r = open $"($dir)/shipped-build.log" | from nuon
        if $r.exit_code != 0 {
            [$"FAIL build:shipped \(what ships doesn't build\)\n($r.out | str trim)"]
        } else {
            ["ok   build:shipped"]
        }
    } else { [] }
    let results = [...($runs | get result) ...$smoke_results ...$shipped_results]
    let report = $results | str join "\n"
    $report | save --force $"($dir)/results.txt"
    print $report

    let failed = $results
        | where { str starts-with FAIL }
        | each { lines | first | split row ' ' | get 1 }
    let failed_count = $failed | length
    let passed_count = ($results | length) - $failed_count
    let took = (date now) - $started | into int | $in // 1_000_000_000
    print $"($passed_count) passed, ($failed_count) failed in ($took)s"

    if ($failed | is-not-empty) { exit 1 }
}
