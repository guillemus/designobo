#!/usr/bin/env nu
# Looks for data races with ThreadSanitizer: the renderer's tests, then the headless tests, on
# builds that watch every memory access. It fails on any report, and also when the renderer's tests
# without their locks get none, as then a clean run would mean nothing. Reports land in
# build/tsan/reports.
#
# Slow, and heavy on the machine: for CI, or by hand after changing what threads share. HEADLESS_JOBS
# is how many apps run at once in all, 2 unless set. Arguments pick the headless tests by prefix.
use ../tools/lib.nu [repo collections exit-code with-gpu-slot]

const out = "build/tsan"
const reports = "build/tsan/reports"
const suppressions = path self tsan.supp

# The failures of a headless test that count here. The rest is what the case itself checks, which can
# go wrong just because the app is many times slower, as when a toast is gone before it's looked for.
const breaks = "the app died|the app didn't start|crash|took over|the case threw|script failed"

def --wrapped build [source: string, bin: string, ...flags: string] {
    # Homebrew's clang links a runtime that crashes as it starts on recent macOS; Apple's doesn't.
    let clang = ^xcrun -f clang | str trim | path dirname
    let shared = [
        ...(collections $repo)
        $"-out:($bin)"
        -o:speed
        -use-separate-modules
        -debug
        -sanitize:thread
        -minimum-os-version:15.0
        "-extra-linker-flags:-Wl,-no_warn_duplicate_libraries -Wl,-no_compact_unwind"
    ]
    with-env {PATH: ($env.PATH | prepend $clang)} { ^odin build $source ...$shared ...$flags }
}

def --wrapped build-render [bin: string, ...flags: string] {
    let test = [
        -build-mode:test
        -define:ODIN_TEST_THREADS=1
        -define:ODIN_TEST_TRACK_MEMORY=false
        -define:THREAD_CHECKS=true
    ]
    build src/render $bin ...$test ...$flags
}

# What the sanitizer needs to write its reports into build/tsan/reports, named after what ran.
def options [name: string] {
    let symbolizer = "/opt/homebrew/opt/llvm@21/bin/llvm-symbolizer"
    let found = if ($symbolizer | path exists) { [$"external_symbolizer_path=($symbolizer)"] } else { [] }
    let all = [
        $"log_path=($repo)/($reports)/($name)"
        $"suppressions=($suppressions)"
        halt_on_error=0
        exitcode=0
        # The app quits without waiting for its threads.
        report_thread_leaks=0
        history_size=4
        ...$found
    ]
    {TSAN_OPTIONS: ($all | str join " ")}
}

# Each place with a race, and how often it was seen.
def races [name: string] {
    glob $"($reports)/($name).*"
        | each { open --raw $in | lines | where { str starts-with "SUMMARY: ThreadSanitizer" } }
        | flatten
        | str replace "SUMMARY: ThreadSanitizer: " ""
        | str replace $"($repo)/" ""
        | uniq --count
        | sort-by count --reverse
}

def show [found: table] {
    for race in $found { print $"  ($race.count)x ($race.value)" }
}

def main [...cases: string] {
    cd $repo
    rm -rf $out
    mkdir $reports
    mut failed = false

    print "building with ThreadSanitizer"
    build-render $"($out)/render-unlocked" -define:THREAD_FAULT=true
    build-render $"($out)/render"
    build src $"($out)/designobo" -define:DUI_TEST=true -define:LOAD_THREADS=6

    # Without its locks HarfBuzz may crash or hang, so only the reports count.
    with-env (options unlocked) { with-gpu-slot timeout 300 $"($out)/render-unlocked" } | ignore
    let missed = races unlocked | is-empty
    if $missed {
        print "FAIL the sanitizer saw nothing wrong without the locks, so it can't be trusted here"
        $failed = true
    } else {
        print "ok   the sanitizer sees the missing locks"
    }

    let render = with-env (options render) { with-gpu-slot timeout 600 $"($out)/render" }
    if $render.exit_code != 0 {
        print $"FAIL the renderer's tests\n($render.stdout)($render.stderr)"
        $failed = true
    }

    let vars = {
        DESIGNOBO_BIN: $"($repo)/($out)/designobo"
        HEADLESS_ROOT: $"($repo)/build/test/headless-tsan"
        HEADLESS_JOBS: ($env.HEADLESS_JOBS? | default 2)
        HEADLESS_STEP_TIMEOUT: 180
        HEADLESS_CLI_TIMEOUT: 90
    }
    rm -f $"($vars.HEADLESS_ROOT)/results.txt"
    with-env ($vars | merge (options app)) { exit-code tests/headless/run.nu ...$cases } | ignore
    let results = try { open --raw $"($vars.HEADLESS_ROOT)/results.txt" } catch { "" }
    let broken = $results | lines | where { $in =~ $breaks }
    if $results == "" {
        print "FAIL the headless tests didn't run"
        $failed = true
    } else if ($broken | is-not-empty) {
        print $"FAIL the app crashed or hung\n($broken | str join "\n")"
        $failed = true
    } else {
        print "ok   no crashes; a FAIL above is only the app being slow here, if test:headless passes"
    }

    for name in [render app] {
        let found = races $name
        if ($found | is-empty) {
            print $"ok   no races in ($name)"
        } else {
            print $"FAIL races in ($name), in full in ($reports)/($name).*"
            show $found
            $failed = true
        }
    }

    if $failed { exit 1 }
}
