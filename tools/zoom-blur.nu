#!/usr/bin/env nu
use lib.nu [repo stamp]

const project = "Port: Logs workspace"
const page = "big frames stress test"
const size = [1440 900]
const scenarios = {to5: [30 15], to7: [30 21], to10: [30 27], to15: [30 34], flick: [90 7], slow: [10 63]}
const pass_ms = 50

def num [x: number, width: int, --sign] {
    let s = $x | math round | into int | into string
    let s = if $sign and $x >= 0 { $"+($s)" } else { $s }
    $s | fill -a r -w $width
}

def steps [out: string, names: list<string>, video: bool] {
    let x = $size.0 // 2
    let y = $size.1 // 2
    let body = $names | each {|name|
        let s = $scenarios | get $name
        [cam:0.5,0.5,0.02 idle:30 wait-real:1500]
        | append (if $video { [$"record-real:($out)/($name).mp4"] } else { [] })
        | append [wait-real:100 $"log:scn=($name)/zoom"]
        | append (1..$s.1 | each { $"cmdwheel:($x),($y)|($s.0)" })
        | append [$"log:scn=($name)/after" wait-real:900]
        | append (if $video { [record-real-stop] } else { [] })
    } | flatten
    [$"open:($project)" $"page:($page)"] | append $body | append quit | str join ";"
}

def read-trace [path: string] {
    mut marks = {}
    mut ticks = []
    for line in (open --raw $path | lines) {
        let f = $line | split row "\t"
        if $f.0 == step {
            let m = $f.4 | parse -r '^log:scn=(?<name>\w+)/(?<kind>zoom|after)'
            if ($m | is-not-empty) {
                $marks = $marks | upsert $"($m.0.name)/($m.0.kind)" ($f.1 | into float)
            } else if ($f.4 | str starts-with "wait-real:") {
                for k in ($marks | columns | where { str ends-with "/after" }) {
                    let name = $k | str replace "/after" ""
                    if $"($name)/end" not-in $marks {
                        $marks = $marks | insert $"($name)/end" (($f.1 | into float) + ($f.4 | str substring 10.. | into float))
                    }
                }
            } else if ($f.4 | str starts-with "cmdwheel:") {
                for k in ($marks | columns | where { str ends-with "/zoom" }) {
                    let name = $k | str replace "/zoom" ""
                    if $"($name)/after" not-in $marks {
                        $marks = $marks | upsert $"($name)/last" ($f.1 | into float)
                    }
                }
            }
        } else if $f.0 == tick {
            $ticks ++= [{
                t: ($f.1 | into float), visible: ($f.9 | into int), sharp: ($f.10 | into int)
                soft: ($f.11 | into int), zooming: ($f.19 | into int), work: ($f.2 | into float)
            }]
        }
    }
    {marks: $marks, ticks: $ticks}
}

def measure [marks: record, ticks: list, name: string, end: float] {
    let t0 = $marks | get $"($name)/zoom"
    let last = $marks | get $"($name)/last"
    let span = $ticks | where t >= $t0 and t < $end
    let gaps = $span | window 2 | where { $in.0.t < $last + 400 } | each { $in.1.t - $in.0.t } | sort
    let mid = if ($gaps | is-empty) { 0 } else { $gaps | get (($gaps | length) // 2) }
    let paced = ($gaps | is-not-empty) and $mid > 7 and $mid < 10 and ($gaps | last) < 60
    let soft = $span | where soft > 0
    let settled = $span | where t > $last and zooming == 0 | get -o 0.t
    let any = $soft | is-not-empty
    {
        paced: $paced
        wheel_ms: ($last - $t0)
        first_soft_ms: (if $any { $soft.0.t - $t0 } else { 0 })
        last_soft_ms: (if $any { ($soft | last).t - $t0 } else { 0 })
        soft_after_ms: (if $any { [(($soft | last).t - $last) 0] | math max } else { 0 })
        zooming_until_ms: (if $settled != null { $settled - $t0 } else { 0 })
        soft_frames: ($soft | length)
        visible: (if ($span | is-empty) { 0 } else { ($span | last).visible })
        work_ms: (if $any { $soft.work | math avg } else { 0 })
    }
}

def label-frames [out: string, name: string, ticks: list, t0: float, last: float] {
    let times = open --raw $"($out)/($name).log" | parse -r 'frame \d+ at (?<at>[\d.]+)' | get at | into float
    let frames = $"($out)/($name)"
    mkdir $frames
    ^ffmpeg -loglevel error -y -i $"($out)/($name).mp4" -fps_mode passthrough $"($frames)/%04d.png"
    mut k = 0
    mut labels = []
    for i in 0..<($times | length) {
        let at = $times | get $i
        let png = $"($frames)/($i + 1 | fill -a r -w 4 -c '0').png"
        if not ($png | path exists) { break }
        while $k + 1 < ($ticks | length) and ($ticks | get ($k + 1)).t <= $at { $k += 1 }
        let tick = $ticks | get $k
        let phase = if $at <= $last { "wheel" } else { "after wheel" }
        let label = $"(num ($at - $t0) 5 --sign) ms  ($phase)  visible ($tick.visible)  sharp ($tick.sharp)  soft ($tick.soft)  zooming ($tick.zooming)"
        $labels ++= [{png: $png, label: $label, bg: (if $tick.soft > 0 { "#c81e1e" } else { "#1e8c3c" })}]
    }
    $labels | par-each {|l|
        ^magick $l.png -background $l.bg -gravity south -splice 0x36 -fill white -font /System/Library/Fonts/Menlo.ttc -pointsize 20 -annotate +0+6 $l.label $l.png
    } | ignore
}

def report [names: list<string>, out: string, video: bool] {
    let trace = read-trace $"($out)/trace.tsv"
    mut failed = false
    for name in $names {
        if $"($name)/zoom" not-in $trace.marks {
            print $"MISSING ($name): the run stopped before it"
            $failed = true
            continue
        }
        let m = measure $trace.marks $trace.ticks $name ($trace.marks | get -o $"($name)/end" | default inf)
        let verdict = if not $m.paced {
            "INVALID (frames not paced by the display: the window was covered)"
        } else if $m.soft_after_ms <= $pass_ms { "PASS" } else { "FAIL" }
        if $verdict != PASS { $failed = true }
        print ($"($verdict | fill -w 4) ($name | fill -w 6) wheel (num $m.wheel_ms 4) ms, soft from (num $m.first_soft_ms 4) to "
            + $"(num $m.last_soft_ms 4) ms: (num $m.soft_after_ms 4) ms after the wheel "
            + $"\(zooming until (num $m.zooming_until_ms 4)), ($m.soft_frames) soft frames, "
            + $"($m.visible) visible, ($m.work_ms | math round -p 1 | into string -d 1) ms work per soft frame")
        if $video { label-frames $out $name $trace.ticks ($trace.marks | get $"($name)/zoom") ($trace.marks | get $"($name)/last") }
    }
    print $"run in ($out)"
    exit (if $failed { 1 } else { 0 })
}

# Zoom fast from 2% on the big stress page and measure how long screens stay soft (stretched
# pictures). One launch runs every case.
def main [
    ...names: string # any of to5, to7, to10, to15, flick, slow
    --video # record each case in real time, frames labelled
    --db: string # the database to copy (tmp/dev.db)
    --trace: string # measure an earlier run's trace.tsv instead of launching the app
] {
    let names = if ($names | is-empty) { $scenarios | columns } else { $names }
    for n in $names {
        if $n not-in $scenarios {
            print -e $"unknown scenario ($n)"
            exit 1
        }
    }
    if $trace != null { report $names ($trace | path expand | path dirname) $video }

    cd $repo
    ^mise run build:trace | ignore
    let out = $"($repo)/build/zoom-blur/(stamp)"
    mkdir $out
    let src = $db | default $"($repo)/tmp/dev.db"
    let copy = $"($out)/zoom.db"
    let ran = try {
        ^cp -c $src $copy
        if ($"($src).views" | path exists) { ^cp -c $"($src).views" $"($copy).views" }
        ^sqlite3 $copy "DELETE FROM prefs WHERE key = 'project'"
        steps $out $names $video | save $"($out)/steps"
        let vars = {
            DESIGNOBO_DO: $"@($out)/steps", DESIGNOBO_TRACE: $"($out)/trace.tsv", DESIGNOBO_SHOW: "1"
            DESIGNOBO_DB: $copy, DESIGNOBO_SIZE: $"($size.0)x($size.1)", DESIGNOBO_FONTS: offline
        }
        with-env $vars { try { ^./build/designobo-trace o+e> $"($out)/app.log" } }
        null
    } catch {|e| $e }
    rm -f $copy $"($copy).views" $"($copy)-wal" $"($copy)-shm"
    if $ran != null {
        print -e $ran.rendered
        exit 1
    }
    report $names $out $video
}
