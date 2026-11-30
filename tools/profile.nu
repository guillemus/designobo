#!/usr/bin/env nu
use lib.nu [repo stamp alive detach collections]

const usage = "tools/profile.nu build                     optimized build with frame pointers and symbols
tools/profile.nu run STEP...               per-step report: frame times, CPU, footprint and a screenshot per group of steps
tools/profile.nu cpu STEP...               CPU profile (xctrace Time Profiler) of a scripted run
tools/profile.nu mem STEP...               where virtual memory was mapped (malloc_history) after a scripted run
tools/profile.nu live                      open the app on tmp/dev.db and CPU profile it until you quit it
tools/profile.nu live-mem                  open the app on tmp/dev.db; press Enter to rank memory maps
tools/profile.nu tree DIR FUNCTION [MS [DEPTH]]   call tree under FUNCTION, samples after MS
tools/profile.nu lines DIR [MS]            source lines with the most self time, samples after MS
tools/profile.nu trace STEP...             CPU profile with the per-frame trace, for spikes
tools/profile.nu spikes DIR [MS [FUNC]]    CPU of frames whose work is over MS (8), by function, or the tree under FUNC
tools/profile.nu smooth [OPTIONS]          the smoothness gate, see tools/PROFILING.md (--help for options)
tools/profile.nu smooth-fixture [DB]       build the gate's fixture databases from DB (tmp/dev.db)

STEP xN repeats the step before it N times in all: wheel:900,500|2|3 x60"

const llvm = "/opt/homebrew/opt/llvm@21/bin"

def root [] { $env.PROFILE_ROOT? | default $"($env.HOME)/Library/Caches/designobo/profile" }
def opt [] { $env.PROFILE_OPT? | default speed }
def link [] { $env.LINK? | default "-extra-linker-flags:-L/opt/homebrew/opt/sdl3/lib -Wl,-rpath,/opt/homebrew/opt/sdl3/lib" }

def --wrapped py [...args: string] { ^python3 -I tools/profile.py ...$args }

def --env setup [] {
    cd $repo
    mkdir (root) build
    if not ("build/profile" | path exists) { ^ln -sfn (root) build/profile }
}

def build [] {
    let files = glob src/** --no-dir | path relative-to $repo | sort | each {|f| $"(open --raw $f | hash sha256)  ($f)" }
    let key = [
        (^odin version)
        $"(opt) (link)"
        (try { open --raw libs/dui/libdui.a | hash sha256 } catch { "" })
        (view source build)
        ...$files
    ] | str join "\n" | hash sha256 | str substring 0..15
    let dest = $"(root)/bin/(opt)-($key)"
    let bin = $"($dest)/designobo-prof"
    if ($bin | path exists) {
        ^touch $dest
        return $bin
    }
    mkdir $"(root)/bin"
    let tmp = ^mktemp -d $"(root)/bin/.build.XXXXXX" | str trim
    let jobs = ^sysctl -n hw.ncpu | into int
    let link = [
        {|| ^odin build src ...(collections) $"-out:($tmp)/ld" -o:none -print-linker-flags -define:DUI_TEST=true -define:DESIGNOBO_TRACE=true (link) | complete | get stdout }
        {|| ^odin build src ...(collections) $"-out:($tmp)" $"-o:(opt)" -debug -build-mode:llvm -use-single-module -define:DUI_TEST=true -define:DESIGNOBO_TRACE=true; "" }
    ] | par-each --keep-order {|job| do $job } | first
    ^$"($llvm)/llvm-split" -j $jobs -o $"($tmp)/part" $"($tmp)/designobo.ll"
    let level = if (opt) == none { 0 } else { 2 }
    0..<$jobs | par-each {|i| ^$"($llvm)/llc" $"-O($level)" -frame-pointer=non-leaf -filetype=obj $"($tmp)/part($i)" -o $"($tmp)/part($i).o" } | ignore
    let cmd = $link | lines | where { str starts-with "clang " } | each { str replace --all -r '"[^"]*\.o"' '' | str replace -r ' -o "[^"]*"' '' } | str join "\n"
    let parts = 0..<$jobs | each { $"\"($tmp)/part($in).o\"" } | str join " "
    ^sh -c $"($cmd) ($parts) -o \"($tmp)/designobo-prof\""
    ^dsymutil $"($tmp)/designobo-prof" | complete | ignore
    glob $"($tmp)/{designobo.ll,part*,ld*,link}" | each { rm -rf $in } | ignore
    if ($dest | path exists) { rm -rf $tmp } else { mv $tmp $dest }
    $bin
}

def prune [] {
    let keep = $env.PROFILE_KEEP? | default 30 | into int
    ls (root) | where type == dir and name =~ '-\d{8}-\d{6}$'
    | sort-by -r { $in.name | str substring (-15).. } | skip $keep | each { rm -rf $in.name } | ignore
    if ($"(root)/bin" | path exists) {
        let bins = ls -a $"(root)/bin" | where type == dir
        $bins | where { ($in.name | path basename | str starts-with ".build.") and $in.modified < ((date now) - 1hr) } | each { rm -rf $in.name } | ignore
        $bins | where { not ($in.name | path basename | str starts-with ".") } | sort-by -r modified
        | skip ($env.PROFILE_KEEP_BUILDS? | default 8 | into int) | each { rm -rf $in.name } | ignore
    }
    glob $"(root)/{designobo-prof*,ir}" | each { rm -rf $in } | ignore
}

def clone-db [src: string, dst: string] {
    if ($src | path type) != file { return }
    with-env {SRC: $src, DST: $dst} {
        ^sqlite3 $"file:($src)?mode=ro" BEGIN "SELECT count(*) FROM sqlite_schema" '.shell cp -c "$SRC" "$DST" && { [ ! -e "$SRC-wal" ] || cp -c "$SRC-wal" "$DST-wal"; }' COMMIT | ignore
    }
    if not ($dst | path exists) { error make {msg: $"could not clone ($src)"} }
}

def lock [] {
    mut said = false
    while (^mkdir $"(root)/lock" | complete).exit_code != 0 {
        let held = try { open --raw $"(root)/lock/pid" | str trim } catch { "" }
        let stale = if $held != "" { not (alive ($held | into int)) } else {
            (ls -D $"(root)/lock" | get -o 0.modified | default (date now)) < ((date now) - 1min)
        }
        if $stale {
            rm -rf $"(root)/lock"
            continue
        }
        if not $said { print -e $"waiting for another profile run \(pid (if $held == '' { '?' } else { $held })) so they don't skew each other" }
        $said = true
        sleep 500ms
    }
    $"($nu.pid)\n" | save --force $"(root)/lock/pid"
}

def locked [body: closure] {
    lock
    let result = try { do $body; null } catch {|e| $e }
    glob $"(root)/*/profile.db*" | each { rm -rf $in } | ignore
    rm -rf $"(root)/lock"
    if $result != null {
        print -e $result.rendered
        exit 1
    }
}

def new-dir [kind: string] {
    loop {
        let dir = $"(root)/($kind)-(stamp)"
        if (^mkdir $dir | complete).exit_code == 0 { return $dir }
        sleep 1sec
    }
}

def --env prepare [kind: string, steps: list<string>] {
    if ($steps | is-empty) { usage }
    let planned = py steps ...$steps
    let bin = build
    prune
    let dir = new-dir $kind
    ^cp -cR ($bin | path dirname) $"($dir)/bin"
    let dirty = ^git status --porcelain -- src | complete | get stdout
    [
        $"checkout ($repo)"
        (^git log -1 --format='commit %h %s' | complete | get stdout | str trim)
        (if $dirty != "" { "with uncommitted changes in src" } else { "" })
        $"build ($bin | path dirname | path basename)"
    ] | where { $in != "" } | str join "\n" | $"($in)\n" | save --force $"($dir)/source"
    let db = $env.PROFILE_DB? | default tmp/dev.db
    clone-db $db $"($dir)/profile.db"
    clone-db $"($db).views" $"($dir)/profile.db.views"
    ^sqlite3 $"($dir)/profile.db" "DELETE FROM prefs WHERE key = 'project'"
    $"($planned)\n" | save --force $"($dir)/steps"
    $env.DESIGNOBO_SHOW = 1
    $env.DESIGNOBO_DB = $"($dir)/profile.db"
    $env.DESIGNOBO_SIZE = $env.DESIGNOBO_SIZE? | default 1728x1080
    $env.DESIGNOBO_FONTS = "offline"
    {dir: $dir, steps: $planned, bin: $bin}
}

def --wrapped record [p: record, steps: string, ...extra: string] {
    (^xcrun xctrace record --no-prompt --quiet --instrument 'Time Profiler' --output $"($p.dir)/cpu.trace"
        --target-stdout $"($p.dir)/app.log" --env $"DESIGNOBO_DO=($steps);quit" ...$extra
        --env DESIGNOBO_SHOW=1 --env $"DESIGNOBO_DB=($env.DESIGNOBO_DB)" --env $"DESIGNOBO_SIZE=($env.DESIGNOBO_SIZE)"
        --env DESIGNOBO_FONTS=offline
        --launch -- $p.bin) | ignore
}

def export-cpu [dir: string, --toc] {
    [
        {|| ^xcrun xctrace export --input $"($dir)/cpu.trace" --output $"($dir)/cpu.xml" --xpath '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]' | ignore }
        {|| if $toc { ^xcrun xctrace export --input $"($dir)/cpu.trace" --toc --output $"($dir)/toc.xml" | ignore } }
    ] | par-each {|job| do $job } | ignore
}

def shots-to-png [dir: string] {
    glob $"($dir)/shots/*.tif" | par-each {|f|
        if (^sips -s format png $f --out ($f | str replace -r '\.tif$' '.png') | complete).exit_code == 0 { rm -f $f }
    } | ignore
}

def --env live-dir [kind: string] {
    let bin = build
    prune
    let old = try { open --raw build/dev.pid | str trim | into int } catch { 0 }
    if (alive $old) {
        ^kill $old
        while (alive $old) { sleep 100ms }
    }
    let dir = new-dir $kind
    ^cp -cR ($bin | path dirname) $"($dir)/bin"
    $env.DESIGNOBO_DB = $env.PROFILE_DB? | default tmp/dev.db
    {dir: $dir, bin: $bin}
}

def usage [] {
    print -e $usage
    exit 2
}

def main [] { usage }

def "main build" [] {
    setup
    print (build)
}

def "main live" [] {
    setup
    let p = live-dir live
    print "use the app, then quit it (⌘Q) to write the report"
    let pid = detach $"($p.dir)/app.log" $p.bin
    ^xcrun xctrace record --no-prompt --quiet --instrument 'Time Profiler' --output $"($p.dir)/cpu.trace" --attach $pid | ignore
    export-cpu $p.dir
    py cpu $"($p.dir)/cpu.xml" | save --force $"($p.dir)/cpu.txt"
    print $"report ($p.dir)/cpu.txt"
    print $"trace  ($p.dir)/cpu.trace"
}

def "main live-mem" [] {
    setup
    let p = live-dir live-mem
    let pid = with-env {MallocStackLogging: 1} { detach $"($p.dir)/app.log" $p.bin }
    input "use the app, then press Enter here to take the snapshot " | ignore
    try { ^footprint $pid o+e> $"($p.dir)/footprint.txt" }
    ^malloc_history $pid -allBySize o+e> $"($p.dir)/history.txt"
    ^kill $pid
    py mem $"($p.dir)/history.txt" | save --force $"($p.dir)/mem.txt"
    print $"report    ($p.dir)/mem.txt"
    print $"footprint ($p.dir)/footprint.txt"
}

def --wrapped "main run" [...steps: string] {
    setup
    locked {
        let p = prepare run $steps
        mkdir $"($p.dir)/shots"
        let planned = py plan $p.steps $"($p.dir)/shots"
        record $p $planned --env $"DESIGNOBO_TRACE=($p.dir)/trace.tsv"
        [
            {|| shots-to-png $p.dir }
            {||
                export-cpu $p.dir --toc
                [
                    {|| py cpu $"($p.dir)/cpu.xml" | save --force $"($p.dir)/cpu.txt" }
                    {|| py report $p.dir | save --force $"($p.dir)/report.md" }
                ] | par-each {|job| do $job } | ignore
            }
        ] | par-each {|job| do $job } | ignore
        print $"report ($p.dir)/report.md"
    }
}

def --wrapped "main cpu" [...steps: string] {
    setup
    locked {
        let p = prepare cpu $steps
        record $p $p.steps
        export-cpu $p.dir
        py cpu $"($p.dir)/cpu.xml" | save --force $"($p.dir)/cpu.txt"
        print $"report ($p.dir)/cpu.txt"
        print $"trace  ($p.dir)/cpu.trace"
        print $"app    ($p.dir)/app.log"
    }
}

def --wrapped "main trace" [...steps: string] {
    setup
    locked {
        let p = prepare trace $steps
        record $p $p.steps --env $"DESIGNOBO_TRACE=($p.dir)/trace.tsv"
        export-cpu $p.dir --toc
        py spikes $p.dir | save --force $"($p.dir)/spikes.txt"
        print $"spikes ($p.dir)/spikes.txt"
    }
}

def --wrapped "main mem" [...steps: string] {
    setup
    locked {
        let p = prepare mem $steps
        let states = ($p.steps | split row "status" | length) - 1
        let pid = with-env {MallocStackLogging: 1, DESIGNOBO_DO: $"($p.steps);memory;status;wait:600000;quit"} {
            detach $"($p.dir)/app.log" $p.bin
        }
        while (open --raw $"($p.dir)/app.log" | lines | where { str contains "last frame" } | length) <= $states {
            if not (alive $pid) { error make {msg: $"the app quit before the steps finished, see ($p.dir)/app.log"} }
            sleep 500ms
        }
        try { ^footprint $pid o+e> $"($p.dir)/footprint.txt" }
        ^malloc_history $pid -allBySize o+e> $"($p.dir)/history.txt"
        ^kill $pid
        let memory = open --raw $"($p.dir)/app.log" | lines | where { str starts-with "memory " } | each { str substring 7.. }
        $memory | append "" | append (py mem $"($p.dir)/history.txt") | str join "\n" | $"($in)\n" | save --force $"($p.dir)/mem.txt"
        print $"report    ($p.dir)/mem.txt"
        print $"footprint ($p.dir)/footprint.txt"
        print $"app       ($p.dir)/app.log"
    }
}

def --wrapped "main tree" [dir: string, ...rest: string] {
    if ($rest | is-empty) { usage }
    cd $repo
    py tree $"($dir)/cpu.xml" ...$rest
}

def --wrapped "main lines" [dir: string, ...rest: string] {
    cd $repo
    if not ($"($dir)/bin/designobo-prof.dSYM" | path exists) {
        print -e $"($dir) has no bin/designobo-prof.dSYM"
        exit 1
    }
    py lines $"($dir)/cpu.xml" $"($dir)/bin/designobo-prof.dSYM/Contents/Resources/DWARF/designobo-prof" ...$rest
}

def --wrapped "main spikes" [...args: string] {
    if ($args | is-empty) { usage }
    cd $repo
    py spikes ...$args
}

def --wrapped "main smooth" [...args: string] {
    setup
    locked { prune; py smooth (root) (build) ...$args }
}

def --wrapped "main smooth-fixture" [...args: string] {
    setup
    locked { prune; py smooth-fixture (root) (build) ...$args }
}
