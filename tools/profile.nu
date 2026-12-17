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

def hidden [] { ($env.PROFILE_HIDDEN? | default "") != "" }

def optimization [] { $env.PROFILE_OPT? | default speed }

def linker-flags [] {
    let sdl_flags = "-extra-linker-flags:-L/opt/homebrew/opt/sdl3/lib -Wl,-rpath,/opt/homebrew/opt/sdl3/lib"
    $env.LINK? | default $sdl_flags
}

def --wrapped py [...args: string] { ^python3 -I tools/profile.py ...$args }

def --env setup [] {
    cd $repo
    mkdir (root) build

    if not ("build/profile" | path exists) {
        ^ln -sfn (root) build/profile
    }
}

def build-key [] {
    let source_hashes = glob src/** --no-dir
        | path relative-to $repo
        | sort
        | each {|file| $"(open --raw $file | hash sha256)  ($file)" }
    let odin_version = ^odin version
    let dui_hash = try { open --raw libs/dui/libdui_darwin_arm64.a | hash sha256 } catch { "" }

    let inputs = [
        $odin_version
        $"(optimization) (linker-flags)"
        $dui_hash
        (view source build)
        (view source link-command)
        (view source emit-llvm)
        (view source lower-constant-muls)
        ...$source_hashes
    ]
    $inputs | str join "\n" | hash sha256 | str substring 0..15
}

def link-command [tmp: string] {
    let printed = (
        ^odin build src ...(collections)
            $"-out:($tmp)/ld"
            -o:none
            -print-linker-flags
            -define:DUI_TEST=true
            -define:DESIGNOBO_TRACE=true
            (linker-flags)
    ) | complete
    $printed.stdout
}

def emit-llvm [tmp: string] {
    (
        ^odin build src ...(collections)
            $"-out:($tmp)"
            $"-o:(optimization)"
            -debug
            -build-mode:llvm
            -use-single-module
            -define:DUI_TEST=true
            -define:DESIGNOBO_TRACE=true
    )
}

# Odin's LLVM 20 writes multiplications of constants as constants, which llvm@21 refuses to read.
def lower-constant-muls [ir: string] {
    const as_instructions = r#'
        $_ = "" if /#dbg_value\(.* mul \(/;
        s/^  %(\d+) = xor i64 (%\d+), xor \(i64 mul \((i64 sub \(.*?\)\)), i64 (-?\d+)\), i64 (-?\d+)\)(.*)/  %mul$1 = mul $3, $4$6\n  %xor$1 = xor i64 %mul$1, $5$6\n  %$1 = xor i64 $2, %xor$1$6/;
    '#
    ^perl -pi -e $as_instructions $ir
}

def build [] {
    let dest = $"(root)/bin/(optimization)-(build-key)"
    let bin = $"($dest)/designobo-prof"
    if ($bin | path exists) {
        ^touch $dest
        return $bin
    }

    mkdir $"(root)/bin"
    let tmp = ^mktemp -d $"(root)/bin/.build.XXXXXX" | str trim
    let jobs = ^sysctl -n hw.ncpu | into int

    let build_jobs = [
        {|| link-command $tmp }
        {||
            emit-llvm $tmp
            ""
        }
    ]
    let printed_link = $build_jobs | par-each --keep-order {|job| do $job } | first

    lower-constant-muls $"($tmp)/designobo.ll"
    ^$"($llvm)/llvm-split" -j $jobs -o $"($tmp)/part" $"($tmp)/designobo.ll"
    let level = if (optimization) == none {
        0
    } else {
        2
    }
    0..<$jobs | par-each {|i|
        let part = $"($tmp)/part($i)"
        ^$"($llvm)/llc" $"-O($level)" -frame-pointer=non-leaf -filetype=obj $part -o $"($part).o"
    } | ignore

    let clang = $printed_link
        | lines
        | where { str starts-with "clang " }
        | each { str replace --all --regex '"[^"]*\.o"' '' }
        | each { str replace --regex ' -o "[^"]*"' '' }
        | str join "\n"
    let objects = 0..<$jobs | each { $"\"($tmp)/part($in).o\"" } | str join " "
    ^sh -c $"($clang) ($objects) -o \"($tmp)/designobo-prof\""
    ^dsymutil $"($tmp)/designobo-prof" | complete | ignore

    glob $"($tmp)/{designobo.ll,part*,ld*,link}" | each {|leftover| rm -rf $leftover } | ignore
    if ($dest | path exists) {
        rm -rf $tmp
    } else {
        mv $tmp $dest
    }

    $bin
}

def prune [] {
    let kept_runs = $env.PROFILE_KEEP? | default 30 | into int
    let old_runs = ls (root)
        | where type == dir and name =~ '-\d{8}-\d{6}$'
        | sort-by --reverse { $in.name | str substring (-15).. }
        | skip $kept_runs
    $old_runs | each {|run| rm -rf $run.name } | ignore

    let bin_dir = $"(root)/bin"
    if ($bin_dir | path exists) {
        let kept_builds = $env.PROFILE_KEEP_BUILDS? | default 8 | into int
        let build_dirs = ls -a $bin_dir | where type == dir
        let unfinished = $build_dirs | where { $in.name | path basename | str starts-with ".build." }
        let finished = $build_dirs | where { not ($in.name | path basename | str starts-with ".") }

        let an_hour_ago = (date now) - 1hr
        let abandoned = $unfinished | where modified < $an_hour_ago
        let old_builds = $finished | sort-by --reverse modified | skip $kept_builds
        $abandoned | append $old_builds | each {|build| rm -rf $build.name } | ignore
    }

    glob $"(root)/{designobo-prof*,ir}" | each {|leftover| rm -rf $leftover } | ignore
}

def clone-db [src: string, dst: string] {
    if ($src | path type) != file { return }

    with-env {SRC: $src, DST: $dst} {
        (
            ^sqlite3 $"file:($src)?mode=ro"
                BEGIN
                "SELECT count(*) FROM sqlite_schema"
                '.shell cp -c "$SRC" "$DST" && { [ ! -e "$SRC-wal" ] || cp -c "$SRC-wal" "$DST-wal"; }'
                COMMIT
        ) | ignore
    }

    if not ($dst | path exists) {
        error make {msg: $"could not clone ($src)"}
    }
}

def lock-is-stale [holder: string] {
    if $holder != "" {
        return (not (alive ($holder | into int)))
    }

    let locked_at = ls -D $"(root)/lock" | get -o 0.modified | default (date now)
    $locked_at < ((date now) - 1min)
}

def lock [] {
    mut said = false
    while (^mkdir $"(root)/lock" | complete).exit_code != 0 {
        let holder = try { open --raw $"(root)/lock/pid" | str trim } catch { "" }
        if (lock-is-stale $holder) {
            rm -rf $"(root)/lock"
            continue
        }

        if not $said {
            let shown_holder = if $holder == "" {
                "?"
            } else {
                $holder
            }
            print -e $"waiting for another profile run \(pid ($shown_holder)) so they don't skew each other"
        }
        $said = true
        sleep 500ms
    }

    $"($nu.pid)\n" | save --force $"(root)/lock/pid"
}

def locked [body: closure] {
    lock
    let failure = try {
        do $body
        null
    } catch {|err|
        $err
    }

    glob $"(root)/*/profile.db*" | each {|file| rm -rf $file } | ignore
    rm -rf $"(root)/lock"

    if $failure != null {
        print -e $failure.rendered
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

def copy-build [bin: string, dir: string] {
    let build_dir = $bin | path dirname
    ^cp -cR $build_dir $"($dir)/bin"
}

def save-source [bin: string, dir: string] {
    let changes = ^git status --porcelain -- src | complete | get stdout
    let commit = ^git log -1 --format='commit %h %s' | complete | get stdout | str trim
    let dirty_note = if $changes != "" {
        "with uncommitted changes in src"
    } else {
        ""
    }
    let build_name = $bin | path dirname | path basename

    let facts = [
        $"checkout ($repo)"
        $commit
        $dirty_note
        $"build ($build_name)"
    ]
    let text = $facts | where { $in != "" } | str join "\n"
    $"($text)\n" | save --force $"($dir)/source"
}

def --env prepare [kind: string, steps: list<string>] {
    if ($steps | is-empty) { usage }

    let planned = py steps ...$steps
    let bin = build
    prune

    let dir = new-dir $kind
    copy-build $bin $dir
    save-source $bin $dir

    let db = $env.PROFILE_DB? | default tmp/dev.db
    clone-db $db $"($dir)/profile.db"
    clone-db $"($db).views" $"($dir)/profile.db.views"
    ^sqlite3 $"($dir)/profile.db" "DELETE FROM prefs WHERE key = 'project'"
    $"($planned)\n" | save --force $"($dir)/steps"

    if not (hidden) { $env.DESIGNOBO_SHOW = 1 }
    $env.DESIGNOBO_DB = $"($dir)/profile.db"
    $env.DESIGNOBO_SIZE = $env.DESIGNOBO_SIZE? | default 1728x1080
    $env.DESIGNOBO_FONTS = "offline"

    {dir: $dir, steps: $planned, bin: $bin}
}

def --wrapped record [run: record, steps: string, ...extra: string] {
    let show = if (hidden) { [] } else { [--env DESIGNOBO_SHOW=1] }
    (
        ^xcrun xctrace record
            --no-prompt
            --quiet
            --instrument 'Time Profiler'
            --output $"($run.dir)/cpu.trace"
            --target-stdout $"($run.dir)/app.log"
            --env $"DESIGNOBO_DO=($steps);quit"
            ...$extra
            ...$show
            --env $"DESIGNOBO_DB=($env.DESIGNOBO_DB)"
            --env $"DESIGNOBO_SIZE=($env.DESIGNOBO_SIZE)"
            --env DESIGNOBO_FONTS=offline
            --launch -- $run.bin
    ) | ignore
}

def export-samples [dir: string] {
    (
        ^xcrun xctrace export
            --input $"($dir)/cpu.trace"
            --output $"($dir)/cpu.xml"
            --xpath '/trace-toc/run[@number="1"]/data/table[@schema="time-profile"]'
    ) | ignore
}

def export-toc [dir: string] {
    (
        ^xcrun xctrace export
            --input $"($dir)/cpu.trace"
            --toc
            --output $"($dir)/toc.xml"
    ) | ignore
}

def export-cpu [dir: string, --toc] {
    let jobs = [
        {|| export-samples $dir }
        {|| if $toc { export-toc $dir } }
    ]
    $jobs | par-each {|job| do $job } | ignore
}

def shots-to-png [dir: string] {
    glob $"($dir)/shots/*.tif" | par-each {|shot|
        let png = $shot | str replace --regex '\.tif$' '.png'
        let converted = ^sips -s format png $shot --out $png | complete
        if $converted.exit_code == 0 { rm -f $shot }
    } | ignore
}

def save-memory-maps [dir: string, pid: int] {
    try { ^footprint $pid o+e> $"($dir)/footprint.txt" }
    ^malloc_history $pid -allBySize o+e> $"($dir)/history.txt"
    ^kill $pid
}

def --env live-dir [kind: string] {
    let bin = build
    prune

    let dev_pid = try { open --raw build/dev.pid | str trim | into int } catch { 0 }
    if (alive $dev_pid) {
        ^kill $dev_pid
        while (alive $dev_pid) { sleep 100ms }
    }

    let dir = new-dir $kind
    copy-build $bin $dir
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
    let run = live-dir live
    print "use the app, then quit it (⌘Q) to write the report"
    let pid = detach $"($run.dir)/app.log" $run.bin app

    (
        ^xcrun xctrace record
            --no-prompt
            --quiet
            --instrument 'Time Profiler'
            --output $"($run.dir)/cpu.trace"
            --attach $pid
    ) | ignore
    export-cpu $run.dir
    py cpu $"($run.dir)/cpu.xml" | save --force $"($run.dir)/cpu.txt"

    print $"report ($run.dir)/cpu.txt"
    print $"trace  ($run.dir)/cpu.trace"
}

def "main live-mem" [] {
    setup
    let run = live-dir live-mem
    let pid = with-env {MallocStackLogging: 1} {
        detach $"($run.dir)/app.log" $run.bin app
    }
    input "use the app, then press Enter here to take the snapshot " | ignore

    save-memory-maps $run.dir $pid
    py mem $"($run.dir)/history.txt" | save --force $"($run.dir)/mem.txt"

    print $"report    ($run.dir)/mem.txt"
    print $"footprint ($run.dir)/footprint.txt"
}

def report-cpu [dir: string] {
    export-cpu $dir --toc

    let reports = [
        {|| py cpu $"($dir)/cpu.xml" | save --force $"($dir)/cpu.txt" }
        {|| py report $dir | save --force $"($dir)/report.md" }
    ]
    $reports | par-each {|report| do $report } | ignore
}

def --wrapped "main run" [...steps: string] {
    setup
    locked {
        let run = prepare run $steps
        mkdir $"($run.dir)/shots"
        let planned = py plan $run.steps $"($run.dir)/shots"
        record $run $planned --env $"DESIGNOBO_TRACE=($run.dir)/trace.tsv"

        let jobs = [
            {|| shots-to-png $run.dir }
            {|| report-cpu $run.dir }
        ]
        $jobs | par-each {|job| do $job } | ignore

        print $"report ($run.dir)/report.md"
    }
}

def --wrapped "main cpu" [...steps: string] {
    setup
    locked {
        let run = prepare cpu $steps
        record $run $run.steps
        export-cpu $run.dir
        py cpu $"($run.dir)/cpu.xml" | save --force $"($run.dir)/cpu.txt"

        print $"report ($run.dir)/cpu.txt"
        print $"trace  ($run.dir)/cpu.trace"
        print $"app    ($run.dir)/app.log"
    }
}

def --wrapped "main trace" [...steps: string] {
    setup
    locked {
        let run = prepare trace $steps
        record $run $run.steps --env $"DESIGNOBO_TRACE=($run.dir)/trace.tsv"
        export-cpu $run.dir --toc
        py spikes $run.dir | save --force $"($run.dir)/spikes.txt"

        print $"spikes ($run.dir)/spikes.txt"
    }
}

def status-count [log: string] {
    open --raw $log
        | lines
        | where { str contains "last frame" }
        | length
}

def --wrapped "main mem" [...steps: string] {
    setup
    locked {
        let run = prepare mem $steps
        let log = $"($run.dir)/app.log"
        let status_steps = ($run.steps | split row "status" | length) - 1
        let app_steps = $"($run.steps);memory;status;wait:600000;quit"
        let pid = with-env {MallocStackLogging: 1, DESIGNOBO_DO: $app_steps} {
            detach $log $run.bin app
        }

        while (status-count $log) <= $status_steps {
            if not (alive $pid) {
                error make {msg: $"the app quit before the steps finished, see ($log)"}
            }
            sleep 500ms
        }
        save-memory-maps $run.dir $pid

        let memory = open --raw $log
            | lines
            | where { str starts-with "memory " }
            | each { str substring 7.. }
        let maps = py mem $"($run.dir)/history.txt"
        let report = $memory | append "" | append $maps | str join "\n"
        $"($report)\n" | save --force $"($run.dir)/mem.txt"

        print $"report    ($run.dir)/mem.txt"
        print $"footprint ($run.dir)/footprint.txt"
        print $"app       ($log)"
    }
}

def --wrapped "main tree" [dir: string, ...rest: string] {
    if ($rest | is-empty) { usage }

    cd $repo
    py tree $"($dir)/cpu.xml" ...$rest
}

def --wrapped "main lines" [dir: string, ...rest: string] {
    cd $repo
    let symbols = $"($dir)/bin/designobo-prof.dSYM"
    if not ($symbols | path exists) {
        print -e $"($dir) has no bin/designobo-prof.dSYM"
        exit 1
    }

    py lines $"($dir)/cpu.xml" $"($symbols)/Contents/Resources/DWARF/designobo-prof" ...$rest
}

def --wrapped "main spikes" [...args: string] {
    if ($args | is-empty) { usage }

    cd $repo
    py spikes ...$args
}

def --wrapped "main smooth" [...args: string] {
    setup
    locked {
        prune
        py smooth (root) (build) ...$args
    }
}

def --wrapped "main smooth-fixture" [...args: string] {
    setup
    locked {
        prune
        py smooth-fixture (root) (build) ...$args
    }
}
