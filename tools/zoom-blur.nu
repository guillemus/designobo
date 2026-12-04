#!/usr/bin/env nu
use lib.nu [repo stamp]

const project = "Port: Logs workspace"
const page = "big frames stress test"
const size = [1440 900]
const scenarios = {to5: [30 15], to7: [30 21], to10: [30 27], to15: [30 34], flick: [90 7], slow: [10 63]}
const pass_ms = 50

def num [x: number, width: int, --sign] {
    let rounded = $x | math round | into int | into string
    let text = if $sign and $x >= 0 {
        $"+($rounded)"
    } else {
        $rounded
    }
    $text | fill -a r -w $width
}

def scenario-steps [out: string, name: string, video: bool] {
    let x = $size.0 // 2
    let y = $size.1 // 2
    let scenario = $scenarios | get $name
    let wheel = $scenario.0
    let turns = $scenario.1

    let record = if $video {
        [$"record-real:($out)/($name).mp4"]
    } else {
        []
    }
    let stop = if $video {
        [record-real-stop]
    } else {
        []
    }

    [cam:0.5,0.5,0.02 idle:30 wait-real:1500]
        | append $record
        | append [wait-real:100 $"log:scn=($name)/zoom"]
        | append (1..$turns | each { $"cmdwheel:($x),($y)|($wheel)" })
        | append [$"log:scn=($name)/after" wait-real:900]
        | append $stop
}

def steps [out: string, names: list<string>, video: bool] {
    let body = $names | each {|name| scenario-steps $out $name $video } | flatten
    [$"open:($project)" $"page:($page)"]
        | append $body
        | append quit
        | str join ";"
}

# The scenarios with this kind of mark (zoom, after or end).
def marked [marks: record, kind: string] {
    $marks
        | columns
        | where { str ends-with $"/($kind)" }
        | each { str replace $"/($kind)" "" }
}

def read-trace [path: string] {
    mut marks = {}
    mut ticks = []
    for line in (open --raw $path | lines) {
        let fields = $line | split row "\t"

        if $fields.0 == step {
            let at = $fields.1 | into float
            let step = $fields.4
            let mark = $step | parse -r '^log:scn=(?<name>\w+)/(?<kind>zoom|after)'

            if ($mark | is-not-empty) {
                $marks = $marks | upsert $"($mark.0.name)/($mark.0.kind)" $at
            } else if ($step | str starts-with "wait-real:") {
                for name in (marked $marks after) {
                    if $"($name)/end" not-in $marks {
                        let wait = $step | str substring 10.. | into float
                        $marks = $marks | insert $"($name)/end" ($at + $wait)
                    }
                }
            } else if ($step | str starts-with "cmdwheel:") {
                for name in (marked $marks zoom) {
                    if $"($name)/after" not-in $marks {
                        $marks = $marks | upsert $"($name)/last" $at
                    }
                }
            }
        } else if $fields.0 == tick {
            $ticks ++= [{
                t: ($fields.1 | into float)
                visible: ($fields.9 | into int)
                sharp: ($fields.10 | into int)
                soft: ($fields.11 | into int)
                zooming: ($fields.19 | into int)
                work: ($fields.2 | into float)
            }]
        }
    }

    {marks: $marks, ticks: $ticks}
}

def is-paced [gaps: list] {
    if ($gaps | is-empty) { return false }

    let median = $gaps | get (($gaps | length) // 2)
    $median > 7 and $median < 10 and ($gaps | last) < 60
}

def soft-times [soft: list, start: float, last: float] {
    if ($soft | is-empty) {
        return {first_ms: 0, last_ms: 0, after_ms: 0, work_ms: 0}
    }

    let last_soft = ($soft | last).t
    {
        first_ms: ($soft.0.t - $start)
        last_ms: ($last_soft - $start)
        after_ms: ([($last_soft - $last) 0] | math max)
        work_ms: ($soft.work | math avg)
    }
}

def measure [marks: record, ticks: list, name: string, end: float] {
    let start = $marks | get $"($name)/zoom"
    let last = $marks | get $"($name)/last"
    let span = $ticks | where t >= $start and t < $end

    let gaps = $span
        | window 2
        | where { $in.0.t < $last + 400 }
        | each { $in.1.t - $in.0.t }
        | sort
    let soft = $span | where soft > 0
    let soft_times = soft-times $soft $start $last

    let settled = $span | where t > $last and zooming == 0 | get -o 0.t
    let zooming_until = if $settled != null {
        $settled - $start
    } else {
        0
    }
    let visible = if ($span | is-empty) {
        0
    } else {
        ($span | last).visible
    }

    {
        paced: (is-paced $gaps)
        wheel_ms: ($last - $start)
        first_soft_ms: $soft_times.first_ms
        last_soft_ms: $soft_times.last_ms
        soft_after_ms: $soft_times.after_ms
        zooming_until_ms: $zooming_until
        soft_frames: ($soft | length)
        visible: $visible
        work_ms: $soft_times.work_ms
    }
}

def draw-label [png: string, label: string, background: string] {
    let style = [
        -background $background
        -gravity south
        -splice "0x36"
        -fill white
        -font /System/Library/Fonts/Menlo.ttc
        -pointsize 20
        -annotate +0+6 $label
    ]
    ^magick $png ...$style $png
}

def label-frames [out: string, name: string, ticks: list, start: float, last: float] {
    let times = open --raw $"($out)/($name).log"
        | parse -r 'frame \d+ at (?<at>[\d.]+)'
        | get at
        | into float
    let frames = $"($out)/($name)"
    mkdir $frames
    ^ffmpeg -loglevel error -y -i $"($out)/($name).mp4" -fps_mode passthrough $"($frames)/%04d.png"

    mut tick_idx = 0
    mut labels = []
    for i in 0..<($times | length) {
        let at = $times | get $i
        let number = $i + 1 | fill -a r -w 4 -c '0'
        let png = $"($frames)/($number).png"
        if not ($png | path exists) { break }

        while $tick_idx + 1 < ($ticks | length) and ($ticks | get ($tick_idx + 1)).t <= $at {
            $tick_idx += 1
        }
        let tick = $ticks | get $tick_idx

        let phase = if $at <= $last {
            "wheel"
        } else {
            "after wheel"
        }
        let background = if $tick.soft > 0 {
            "#c81e1e"
        } else {
            "#1e8c3c"
        }
        let label = $"(num ($at - $start) 5 --sign) ms  ($phase)  visible ($tick.visible)  sharp ($tick.sharp)  soft ($tick.soft)  zooming ($tick.zooming)"
        $labels ++= [{png: $png, label: $label, background: $background}]
    }

    $labels | par-each {|item| draw-label $item.png $item.label $item.background } | ignore
}

def verdict-of [measured: record] {
    if not $measured.paced {
        return "INVALID (frames not paced by the display: the window was covered)"
    }
    if $measured.soft_after_ms <= $pass_ms { return "PASS" }

    "FAIL"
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

        let end = $trace.marks | get -o $"($name)/end" | default inf
        let measured = measure $trace.marks $trace.ticks $name $end
        let verdict = verdict-of $measured
        if $verdict != PASS { $failed = true }

        let work = $measured.work_ms | math round -p 1 | into string -d 1
        let parts = [
            $"($verdict | fill -w 4) ($name | fill -w 6) wheel (num $measured.wheel_ms 4) ms, "
            $"soft from (num $measured.first_soft_ms 4) to (num $measured.last_soft_ms 4) ms: "
            $"(num $measured.soft_after_ms 4) ms after the wheel "
            $"\(zooming until (num $measured.zooming_until_ms 4)), ($measured.soft_frames) soft frames, "
            $"($measured.visible) visible, ($work) ms work per soft frame"
        ]
        print ($parts | str join)

        if $video {
            let start = $trace.marks | get $"($name)/zoom"
            let last = $trace.marks | get $"($name)/last"
            label-frames $out $name $trace.ticks $start $last
        }
    }

    print $"run in ($out)"
    if $failed { exit 1 }

    exit 0
}

# Zoom fast from 2% on the big stress page and measure how long screens stay soft (stretched
# pictures). One launch runs every case.
def main [
    ...names: string # any of to5, to7, to10, to15, flick, slow
    --video # record each case in real time, frames labelled
    --db: string # the database to copy (tmp/dev.db)
    --trace: string # measure an earlier run's trace.tsv instead of launching the app
] {
    let names = if ($names | is-empty) {
        $scenarios | columns
    } else {
        $names
    }
    for name in $names {
        if $name not-in $scenarios {
            print -e $"unknown scenario ($name)"
            exit 1
        }
    }
    if $trace != null {
        report $names ($trace | path expand | path dirname) $video
    }

    cd $repo
    ^mise run build:trace | ignore
    let out = $"($repo)/build/zoom-blur/(stamp)"
    mkdir $out

    let src = $db | default $"($repo)/tmp/dev.db"
    let copy = $"($out)/zoom.db"
    let failure = try {
        ^cp -c $src $copy
        if ($"($src).views" | path exists) {
            ^cp -c $"($src).views" $"($copy).views"
        }
        ^sqlite3 $copy "DELETE FROM prefs WHERE key = 'project'"
        steps $out $names $video | save $"($out)/steps"

        let vars = {
            DESIGNOBO_DO: $"@($out)/steps"
            DESIGNOBO_TRACE: $"($out)/trace.tsv"
            DESIGNOBO_SHOW: "1"
            DESIGNOBO_DB: $copy
            DESIGNOBO_SIZE: $"($size.0)x($size.1)"
            DESIGNOBO_FONTS: offline
        }
        with-env $vars {
            try { ^./build/designobo-trace app o+e> $"($out)/app.log" }
        }
        null
    } catch {|err|
        $err
    }
    rm -f $copy $"($copy).views" $"($copy)-wal" $"($copy)-shm"

    if $failure != null {
        print -e $failure.rendered
        exit 1
    }
    report $names $out $video
}
