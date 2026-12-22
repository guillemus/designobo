# What the two benchmarks share: building another commit, comparing and reporting.
use ../../tools/lib.nu [repo alive]

export const out = path self ../../build/bench

export def machine [] { ^sysctl -n machdep.cpu.brand_string | str trim }

# Two runs in a checkout would swap each other's builds and slow each other down.
export def claim [] {
    let pid_file = $"($out)/pid"
    let running = try { open --raw $pid_file | str trim | into int } catch { 0 }
    if (alive $running) {
        print -e $"another benchmark is running here \(pid ($running))"
        exit 2
    }

    $nu.pid | into string | save --force $pid_file
}

# Runs build, a closure of a source tree and a binary, on ref's files. The binary is kept per commit
# and key.
export def build-ref [ref: string, key: string, build: closure] {
    let commit = ^git -C $repo rev-parse --verify $"($ref)^{commit}" | str trim
    let bin = $"($out)/bin/($commit | str substring 0..11)-($key)"
    if ($bin | path exists) { return $bin }

    let tree = ^mktemp -d -t designobo-bench | str trim
    let failure = try {
        ^git -C $repo worktree add --detach --force $tree $commit o+e> /dev/null
        ^ln -sf $"($repo)/libs/dui/libdui_darwin_arm64.a" $"($tree)/libs/dui/libdui_darwin_arm64.a"
        mkdir $"($tree)/build"
        ^ln -s $"($repo)/build/lib" $"($tree)/build/lib"

        do $build $tree $bin
        null
    } catch {|err|
        $err
    }
    ^git -C $repo worktree remove --force $tree | complete | ignore

    if $failure != null {
        print -e $"couldn't build the benchmark on ($ref): its renderer may have another API"
        print -e $failure.rendered
        exit 2
    }
    $bin
}

# The builds to measure: this checkout's, and ref's when there is one.
export def builds [ref: any, key: string, build: closure] {
    let bin = $"($out)/bin/new"
    do $build $repo $bin
    let now_build = {name: now, bin: $bin}
    if $ref == null { return [$now_build] }

    # Paths of one length: argv is on the stack, and shifting it alone moves draw_ms by 10%.
    let old_bin = $"($out)/bin/old"
    cp --force (build-ref $ref $key $build) $old_bin
    [{name: before, bin: $old_bin} $now_build]
}

# Every number over a build's samples, their median or the best one; null when a case doesn't have it.
def summary [bench: record, samples: list<any>, build: string] {
    $samples | where build == $build | group-by name | items {|name, runs|
        let timed = $bench.times | reduce --fold {} {|time, row|
            let values = $runs | get -o $time.key | compact
            let value = if ($values | is-empty) { null } else if $time.key in $bench.best { $values | math min } else { $values | math median }
            $row | insert $time.key (if $value != null { $value | math round -p 4 })
        }
        let counted = $bench.counts | reduce --fold {} {|key, row|
            $row | insert $key ($runs | get $key | first)
        }
        {name: $name} | merge $timed | merge $counted
    }
}

# The numbers of now that moved from before, past their limits.
def changes [bench: record, before: list<any>, now: list<any>, limits: string, timed: bool] {
    $now | each {|row|
        let old = $before | where name == $row.name | get -o 0
        if $old == null { return [] }

        let slower = if not $timed { [] } else {
            $bench.times | each {|time|
                let was = $old | get -o $time.key
                let is = $row | get $time.key
                if $was == null { return null }
                # Something that never happened, such as a page that never finished drawing.
                if $is == null { return {name: $row.name, number: $time.key, was: $was, now: null, worse: true} }

                let moved = $is - $was
                let past = ($moved | math abs) > $time.floor and ($moved | math abs) > $was * ($time | get $limits)
                if $past { {name: $row.name, number: $time.key, was: $was, now: $is, worse: ($moved > 0)} }
            }
        }
        let counted = $bench.counts | each {|key|
            let was = $old | get $key
            let is = $row | get $key
            if $is != $was { {name: $row.name, number: $key, was: $was, now: $is, worse: ($is > $was)} }
        }
        $slower | append $counted | compact
    } | flatten
}

def show-changes [title: string, rows: list<any>] {
    if ($rows | is-empty) { return }

    print $"\n($title)"
    $rows | each {|row|
        let percent = if $row.now == null { "never" } else if $row.was == 0 { "new" } else {
            let share = ($row.now / $row.was - 1) * 100 | math round -p 1
            if $share > 0 { $"+($share)%" } else { $"($share)%" }
        }
        {case: $row.name, number: $row.number, before: $row.was, now: $row.now, change: $percent}
    } | table --index false | print
}

# Measures, compares and prints; exits with 1 when something got worse. bench holds:
#   baseline   the file of saved results
#   all        every case's name, to drop the ones that are gone from the baseline
#   times      a row per time: its key, its limit against a commit and the baseline, its floor. A
#              time is worse past both its limit (a share of the old one) and its floor
#   best       the times to take the best sample of, not the median
#   counts     the keys that don't vary between runs, so any growth is worse
#   measure    a closure of case names (null for all asked for) and rounds, giving a row per sample
#              with its name and build
#   show       a closure that prints the results
export def report [bench: record, rounds: int, against: any, update: bool] {
    let saved = if ($bench.baseline | path exists) { open $bench.baseline } else { {machine: "", cases: []} }
    let baseline_name = $bench.baseline | path basename
    let same_machine = $saved.machine == (machine)
    let limits = if $against == null { "baseline" } else { "against" }
    let timed = $against != null or $same_machine

    let compare = {|samples|
        let before = if $against == null { $saved.cases } else { summary $bench $samples before }
        changes $bench $before (summary $bench $samples now) $limits $timed
    }

    mut samples = do $bench.measure null $rounds
    $samples | to json | save --force $"($out)/samples.json"
    mut moved = do $compare $samples

    # A second look at what got worse, so one busy moment doesn't fail the run.
    let suspects = $moved | where worse | get name | uniq
    if ($suspects | is-not-empty) and not $update {
        $samples = $samples | append (do $bench.measure $suspects $rounds)
        $moved = do $compare $samples
    }

    $samples | to json | save --force $"($out)/samples.json"
    let results = summary $bench $samples now
    {machine: (machine), cases: $results} | to json | save --force $"($out)/latest.json"
    do $bench.show $results

    if $update {
        # One file holds one machine's times.
        let kept = if $same_machine { $saved.cases | where name not-in $results.name } else { [] }
        let merged = $kept | append $results | where name in $bench.all | sort-by name
        {machine: (machine), cases: $merged} | to json --indent 2 | $"($in)\n" | save --force $bench.baseline
        print $"($baseline_name) updated"
        return
    }

    let reference = $against | default $baseline_name
    if not $timed and ($saved.cases | is-not-empty) {
        print $"($baseline_name) is from another machine \(($saved.machine)): its times aren't compared"
    }
    let unknown = $results | where name not-in $saved.cases.name | get name
    if $against == null and ($unknown | is-not-empty) {
        print $"not in ($baseline_name), run with --update: ($unknown | str join ', ')"
    }

    let worse = $moved | where worse
    show-changes $"better than ($reference)" ($moved | where not worse)
    show-changes $"WORSE than ($reference)" $worse
    if ($worse | is-not-empty) { exit 1 }

    print $"\nnothing worse than ($reference)"
}
