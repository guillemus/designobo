const repo = path self ../..

# What timeout exits with when it ran out.
const timed_out = 124

export def app [] { $env.DESIGNOBO_BIN? | default $"($repo)/build/designobo-fast" }
export def out [] { $env.HL_OUT }
export def db [] { $env.HL_DB }
export def recording [] { ($env.HEADLESS_RECORD? | default "0") == "1" }
def step-timeout [] { $env.HEADLESS_STEP_TIMEOUT? | default 20 }
def cli-timeout [] { $env.HEADLESS_CLI_TIMEOUT? | default 10 }

def first-match [pattern: string] {
    lines
        | where { $in =~ $pattern }
        | get 0?
        | default ""
}

export def fail [message: string] { $"($message)\n" | save --append $"(out)/failures" }

def log [message: string] { $"($message)\n" | save --append $"(out)/steps.log" }

def app-pid [] { try { open --raw $"(out)/app.pid" | into int } catch { 0 } }

export def alive [] {
    let stat = ^ps -o stat= -p (app-pid) | complete | get stdout | str trim
    $stat != "" and not ($stat | str starts-with Z)
}

def run-app [timeout: int, args: list<string>, --control]: any -> record {
    let input = $in | default ""
    let bin = app
    let result = if $control {
        with-env {DESIGNOBO_CONTROL: $env.HL_PORT} {
            $input | ^timeout $timeout $bin ...$args o+e>| complete
        }
    } else {
        with-env {DESIGNOBO_DB: (db)} {
            hide-env -i DESIGNOBO_CONTROL
            $input | ^timeout $timeout $bin ...$args o+e>| complete
        }
    }

    {said: ($result.stdout | str trim --right), code: $result.exit_code}
}

def launch [fonts: string = "offline"] {
    let log = $"(out)/app.log"
    let vars = {
        DESIGNOBO_DB: (db)
        DESIGNOBO_CONTROL: $env.HL_PORT
        DESIGNOBO_SIZE: 1440x900
        DESIGNOBO_FONTS: $fonts
        DESIGNOBO_HZ: 60
    }
    let bin = app
    let job = job spawn { with-env $vars { ^$bin app o+e>> $log } }

    mut pids = []
    for _ in 1..200 {
        $pids = job list | where id == $job | get pids.0? | default []
        if ($pids | is-not-empty) { break }

        sleep 5ms
    }
    $pids | get 0? | default 0 | save --force $"(out)/app.pid"

    let video = $"(out)/video.mp4"
    let first = if (recording) and not ($video | path exists) {
        $"record:($video)"
    } else {
        "idle"
    }
    let started = do-steps [idle $first]
    if $started.code != 0 {
        fail "the app didn't start"
        error make {msg: "the app didn't start"}
    }
}

def rm-db [file: string] {
    rm -f $file $"($file)-wal" $"($file)-shm"
    glob $"($file).views*" | each {|view| rm -rf $view } | ignore
}

export def start [fixture?: string, --online] {
    let from = if $fixture == null {
        $"($env.HL_ROOT)/base.db"
    } else {
        $"($env.HL_ROOT)/fixtures/($fixture).db"
    }
    rm-db (db)
    ^cp -c $from (db)
    launch (if $online { "online" } else { "offline" })
}

export def fixture [name: string, build: closure] {
    let key = open --raw $env.HL_CASE | hash sha256 | str substring 0..<12
    let path = $"($env.HL_ROOT)/fixtures/($name).db"
    let made = try { open --raw $"($path).key" | str trim } catch { "" }
    if ($path | path exists) and $made == $key { return }

    let building = $"($path).building"
    rm-db $building
    ^cp -c $"($env.HL_ROOT)/base.db" $building
    with-env {HL_DB: $building} { do $build }
    ^sqlite3 $building 'PRAGMA wal_checkpoint(TRUNCATE)' | ignore

    mv -f $building $path
    rm-db $building
    $key | save --force $"($path).key"
}

def do-steps [args: list<string>] {
    let said = $args | str join ' '
    if not (alive) {
        log $"$ steps ($said) \(the app is gone)"
        return {said: "", code: 1}
    }

    let result = run-app --control (step-timeout) [ctl ...$args]
    if $result.code == $timed_out {
        fail $"steps took over (step-timeout)s: ($said)"
    }
    log $"$ steps ($said)"
    log $result.said

    let error = $result.said | first-match '^FAIL '
    if $error != "" {
        fail $"a step failed: ($error | str substring 0..<200)"
    }
    $result
}

export def --wrapped steps [...args: string] { (do-steps $args).said }

def strays [] {
    let mine = app-pid
    let pids = ^pgrep -f designobo | complete | get stdout | lines
    for pid in $pids {
        if ($pid | into int) == $mine { continue }

        let vars = ^ps eww -p $pid | complete | get stdout
        if ($vars | str contains $"DESIGNOBO_DB=(db) ") {
            ^kill -9 $pid | complete | ignore
        }
    }
}

def run-cli [args: list<string>]: any -> record {
    let result = $in | run-app (cli-timeout) $args
    if $result.code == $timed_out { strays }

    let said = $args | str join ' '
    log $"$ designobo ($said | str substring 0..<300)"
    log ($result.said | str substring 0..<2000)

    if (recording) and (alive) {
        let first = $result.said
            | lines
            | get 0?
            | default ""
            | str substring 0..<120
        steps $"note:$ designobo ($said | str substring 0..<120)" | ignore
        steps $"caption:designobo ($said | str substring 0..<80) → ($first)" wait:900 caption: | ignore
    }

    if $result.code == $timed_out {
        fail $"designobo ($args.0) took over (cli-timeout)s"
    }
    if $result.code in 130..149 {
        let why = $result.said | first-match 'Bounds|panic|Invalid|unwrap' | str substring 0..<200
        fail $"designobo ($args.0) crashed \(($result.code)): ($why)"
    }
    $result
}

export def --wrapped cli [...args: string] { ($in | run-cli $args).said }
export def --wrapped cli-ok [...args: string] { ($in | run-cli $args).code == 0 }

export def id [kind: string]: string -> string {
    parse -r ($kind + ' (?<n>\d+)') | get n.0? | default ""
}

export def took []: string -> int {
    parse -r 'done in (?<ms>\d+) ms'
        | get ms
        | reverse
        | get 0?
        | default 999999
        | into int
}

export def project [name: string] { cli new-project $name | id page }

export def frame [page: string, name: string, w: int = 400, h: int = 300] {
    cli new-frame $page $name -w ($w | into string) -h ($h | into string) | id frame
}

export def open-project [name: string] {
    for _ in 1..10 {
        let said = steps $"open:($name)" fit idle
        if not ($said | str starts-with "no project") { return }

        steps wait:100 | ignore
    }
    fail $"the app never listed project \"($name)\""
}

export def expect [text, needle: string, what?: string] {
    if not ($text | into string | str contains $needle) {
        fail ($what | default $"expected \"($needle)\"")
    }
}

export def expect-not [text, needle: string, what?: string] {
    if ($text | into string | str contains $needle) {
        fail ($what | default $"unexpected \"($needle)\"")
    }
}

export def sql [query: string, ...params] {
    open (db)
        | query db $query -p $params
        | get 0
        | values
        | get 0
}

export def grep [pattern: string]: string -> string {
    lines | where { $in =~ $pattern } | str join "\n"
}

def index-matching [pattern: string] {
    enumerate | where { $in.item =~ $pattern } | get index.0?
}

export def between [from: string, to?: string]: string -> string {
    let all = $in | lines
    let start = $all | index-matching $from
    if $start == null { return "" }

    let rest = $all | skip $start
    let end = if $to == null {
        null
    } else {
        $rest | skip 1 | index-matching $to
    }
    let kept = if $end == null {
        $rest
    } else {
        $rest | first ($end + 2)
    }
    $kept | str join "\n"
}

export def repeat [n: int]: string -> string {
    let text = $in
    "" | fill --character "\u{1}" --width $n | str replace --all "\u{1}" $text
}

export def count-px [file: string, test: string, --crop: string, --per: int = 1] {
    let crop_args = if $crop == null {
        []
    } else {
        [-crop $crop +repage]
    }
    ^magick $file ...$crop_args -fx $"($test) ? 1 : 0" -format $"%[fx:round\(mean*w*h/($per))]" info: | into int
}

export def magenta [file: string] { count-px $file 'r>0.98 && g<0.02 && b>0.98' }

export def width [file: string] { ^magick identify -format '%w' $file | into int }

export def differing-px [a: string, b: string, crop: string] {
    let compared = ^magick compare -metric AE $"($a)($crop)" $"($b)($crop)" null: | complete
    $compared.stderr | split row " " | get 0
}

export def layer-index [id: string] {
    steps layers
        | lines
        | where { $in =~ '^\d+-0 ' }
        | enumerate
        | where { $in.item | str starts-with $"($id)-0 " }
        | get index.0?
        | default null
}

def gone [] {
    for _ in 1..100 {
        if not (alive) { break }

        sleep 50ms
    }
    if (alive) { ^kill (app-pid) | complete | ignore }
}

export def abort [message: string] {
    fail $message
    error make {msg: "aborted"}
}

export def threw [err: record] {
    if $err.msg == "aborted" { return }

    let at = $err.rendered
        | ansi strip
        | parse -r '\[(?<file>[^\]]*\.nu):(?<line>\d+):\d+\]'
        | get 0?
    let place = if $at == null {
        ""
    } else {
        $" at ($at.file | path relative-to $repo):($at.line)"
    }
    fail $"the case threw($place): ($err.msg)"
}

def check-frame-count [] {
    let shown = steps status | parse -r 'at project "(?<project>[^"]*)", page "(?<page>[^"]*)" \(\d+ pages\), (?<frames>\d+) frames'
    if ($shown | is-empty) { return }

    let place = $shown.0
    let query = "SELECT count(*) AS n FROM frames f JOIN pages g ON g.id = f.page JOIN projects p ON p.id = g.project WHERE p.name = ? AND g.name = ?"
    let counted = open (db) | query db $query -p [$place.project $place.page] | get n.0
    if $counted != ($place.frames | into int) {
        fail $"the app shows ($place.frames) frames on page \"($place.page)\", the database has ($counted)"
    }
}

export def finish [] {
    if not (alive) {
        let why = open --raw $"(out)/app.log" | first-match 'panicked|Bounds|Invalid|fault|unwrap'
        fail $"the app died: ($why | str substring 0..<200)"
    } else {
        if (steps idle:5 | took) >= 4500 {
            fail "the app didn't settle within 5s"
        }
        check-frame-count

        if (recording) { steps record-stop | ignore }
        steps quit | ignore
        gone
    }

    let doctor = run-app (cli-timeout) [doctor]
    log "$ designobo doctor"
    log $doctor.said
    if not ($doctor.said | str starts-with "ok:") {
        let said = $doctor.said
            | lines
            | first 3
            | each { str substring 0..<200 }
            | str join ';'
        fail $"doctor: ($said)"
    }

    try { launch } catch {}
    if (alive) {
        steps idle:5 | ignore
        if not (alive) { fail "the app crashes when reopened" }
    } else {
        fail "the app crashes when reopened"
    }
    if (alive) {
        steps quit | ignore
        gone
    }
    if (alive) { ^kill (app-pid) | complete | ignore }
    strays
}

export def run-case [file: string, port: int, dir: string, record: bool] {
    let name = $file | path parse | get stem
    let out = if $record {
        $"($dir)/($name)/video"
    } else {
        $"($dir)/($name)"
    }
    let db = $"($repo)/tmp/headless-($dir | path basename)-($name).db"
    rm -rf $out
    mkdir $out $"($dir)/fixtures"

    let recorded = if $record {
        "1"
    } else {
        "0"
    }
    let vars = {
        HL_CASE: $file
        HL_PORT: ($port | into string)
        HL_ROOT: $dir
        HL_OUT: $out
        HL_DB: $db
        HEADLESS_RECORD: $recorded
    }
    let script = $"use ($repo)/tests/headless/lib.nu *
try { source ($file | path expand) } catch {|e| threw $e }
finish"
    let ran = with-env $vars { ^nu --no-config-file -c $script o+e>| complete }
    if $ran.exit_code != 0 {
        let said = $ran.stdout | ansi strip | str trim | str substring 0..<300
        with-env $vars { fail $"the case's script failed: ($said)" }
    }
    rm-db $db

    let failures = try { open --raw $"($out)/failures" | str trim } catch { "" }
    let text = if $failures == "" {
        $"ok   ($name)"
    } else {
        let listed = $failures | lines | each { $'       ($in)' } | str join "\n"
        $"FAIL ($name)\n($listed)"
    }

    let result_file = if $record {
        $"($out)/result"
    } else {
        $"($dir)/results/($name)"
    }
    mkdir ($result_file | path dirname)
    $text | save --force $result_file
    $text
}
