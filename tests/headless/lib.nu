const repo = path self ../..

def app [] { $env.DESIGNOBO_BIN? | default $"($repo)/build/designobo-fast" }
export def out [] { $env.HL_OUT }
export def db [] { $env.HL_DB }
export def recording [] { ($env.HEADLESS_RECORD? | default "0") == "1" }
def step-timeout [] { $env.HEADLESS_STEP_TIMEOUT? | default 20 }
def cli-timeout [] { $env.HEADLESS_CLI_TIMEOUT? | default 10 }
def first-match [pattern: string] { lines | where { $in =~ $pattern } | get 0? | default "" }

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
    let r = if $control {
        with-env {DESIGNOBO_CONTROL: $env.HL_PORT} { $input | ^timeout $timeout $bin ...$args o+e>| complete }
    } else {
        with-env {DESIGNOBO_DB: (db)} {
            hide-env -i DESIGNOBO_CONTROL
            $input | ^timeout $timeout $bin ...$args o+e>| complete
        }
    }
    {said: ($r.stdout | str trim --right), code: $r.exit_code}
}

def launch [] {
    let log = $"(out)/app.log"
    let vars = {
        DESIGNOBO_DB: (db)
        DESIGNOBO_CONTROL: $env.HL_PORT
        DESIGNOBO_SIZE: 1440x900
        DESIGNOBO_FONTS: offline
        DESIGNOBO_HZ: 60
    }
    let bin = app
    let job = job spawn { with-env $vars { ^$bin o+e>> $log } }
    mut pids = []
    for _ in 1..200 {
        $pids = job list | where id == $job | get pids.0? | default []
        if ($pids | is-not-empty) { break }
        sleep 5ms
    }
    $pids | get 0? | default 0 | save --force $"(out)/app.pid"
    let first = if (recording) and not ($"(out)/video.mp4" | path exists) { $"record:(out)/video.mp4" } else { "idle" }
    if (do-steps [idle $first]).code != 0 {
        fail "the app didn't start"
        error make {msg: "the app didn't start"}
    }
}

def rm-db [file: string] {
    rm -f $file $"($file)-wal" $"($file)-shm"
    glob $"($file).views*" | each { rm -rf $in } | ignore
}

export def start [fixture?: string] {
    let from = if $fixture == null { $"($env.HL_ROOT)/base.db" } else { $"($env.HL_ROOT)/fixtures/($fixture).db" }
    rm-db (db)
    ^cp -c $from (db)
    launch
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
    let r = run-app --control (step-timeout) [ctl ...$args]
    if $r.code == 124 { fail $"steps took over (step-timeout)s: ($said)" }
    log $"$ steps ($said)"
    log $r.said
    let error = $r.said | first-match '^FAIL '
    if $error != "" { fail $"a step failed: ($error | str substring 0..<200)" }
    $r
}

export def --wrapped steps [...args: string] { (do-steps $args).said }

def strays [] {
    let mine = app-pid
    for pid in (^pgrep -f designobo | complete | get stdout | lines) {
        if ($pid | into int) == $mine { continue }
        let vars = ^ps eww -p $pid | complete | get stdout
        if ($vars | str contains $"DESIGNOBO_DB=(db) ") { ^kill -9 $pid | complete | ignore }
    }
}

def run-cli [args: list<string>]: any -> record {
    let r = $in | run-app (cli-timeout) $args
    if $r.code == 124 { strays }
    let said = $args | str join ' '
    log $"$ designobo ($said | str substring 0..<300)"
    log ($r.said | str substring 0..<2000)
    if (recording) and (alive) {
        let first = $r.said | lines | get 0? | default "" | str substring 0..<120
        steps $"note:$ designobo ($said | str substring 0..<120)" | ignore
        steps $"caption:designobo ($said | str substring 0..<80) → ($first)" wait:900 caption: | ignore
    }
    if $r.code == 124 { fail $"designobo ($args.0) took over (cli-timeout)s" }
    if $r.code in 130..149 {
        let why = $r.said | first-match 'Bounds|panic|Invalid|unwrap' | str substring 0..<200
        fail $"designobo ($args.0) crashed \(($r.code)): ($why)"
    }
    $r
}

export def --wrapped cli [...args: string] { ($in | run-cli $args).said }
export def --wrapped cli-ok [...args: string] { ($in | run-cli $args).code == 0 }

export def id [kind: string]: string -> string {
    parse -r ($kind + ' (?<n>\d+)') | get n.0? | default ""
}

export def took []: string -> int {
    parse -r 'done in (?<ms>\d+) ms' | get ms | reverse | get 0? | default 999999 | into int
}

export def project [name: string] { cli new-project $name | id page }

export def frame [page: string, name: string, w: int = 400, h: int = 300] {
    cli new-frame $page $name -w ($w | into string) -h ($h | into string) | id frame
}

export def open-project [name: string] {
    for _ in 1..10 {
        if not (steps $"open:($name)" fit idle | str starts-with "no project") { return }
        steps wait:100 | ignore
    }
    fail $"the app never listed project \"($name)\""
}

export def expect [text, needle: string, what?: string] {
    if not ($text | into string | str contains $needle) { fail ($what | default $"expected \"($needle)\"") }
}

export def expect-not [text, needle: string, what?: string] {
    if ($text | into string | str contains $needle) { fail ($what | default $"unexpected \"($needle)\"") }
}

export def sql [query: string, ...params] { open (db) | query db $query -p $params | get 0 | values | get 0 }

export def grep [pattern: string]: string -> string { lines | where { $in =~ $pattern } | str join "\n" }

export def between [from: string, to?: string]: string -> string {
    let all = $in | lines
    let start = $all | enumerate | where { $in.item =~ $from } | get index.0?
    if $start == null { return "" }
    let rest = $all | skip $start
    let end = if $to == null { null } else { $rest | skip 1 | enumerate | where { $in.item =~ $to } | get index.0? }
    if $end == null { $rest | str join "\n" } else { $rest | first ($end + 2) | str join "\n" }
}

export def repeat [n: int]: string -> string {
    let s = $in
    "" | fill --character "\u{1}" --width $n | str replace --all "\u{1}" $s
}

export def count-px [file: string, test: string, --crop: string, --per: int = 1] {
    let crop = if $crop == null { [] } else { [-crop $crop +repage] }
    ^magick $file ...$crop -fx $"($test) ? 1 : 0" -format $"%[fx:round\(mean*w*h/($per))]" info: | into int
}

export def magenta [file: string] { count-px $file 'r>0.98 && g<0.02 && b>0.98' }

export def width [file: string] { ^magick identify -format '%w' $file | into int }

export def differing-px [a: string, b: string, crop: string] {
    ^magick compare -metric AE $"($a)($crop)" $"($b)($crop)" null: | complete | get stderr | split row " " | get 0
}

export def layer-index [id: string] {
    steps layers | lines | where { $in =~ '^\d+-0 ' } | enumerate
    | where { $in.item | str starts-with $"($id)-0 " } | get index.0? | default null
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

export def threw [e: record] {
    if $e.msg == "aborted" { return }
    let at = $e.rendered | ansi strip | parse -r '\[(?<file>[^\]]*\.nu):(?<line>\d+):\d+\]' | get 0?
    let place = if $at == null { "" } else { $" at ($at.file | path relative-to $repo):($at.line)" }
    fail $"the case threw($place): ($e.msg)"
}

export def finish [] {
    if not (alive) {
        let why = open --raw $"(out)/app.log" | first-match 'panicked|Bounds|Invalid|fault|unwrap'
        fail $"the app died: ($why | str substring 0..<200)"
    } else {
        if (steps idle:5 | took) >= 4500 { fail "the app didn't settle within 5s" }
        let shown = steps status | parse -r 'at project "(?<project>[^"]*)", page "(?<page>[^"]*)" \(\d+ pages\), (?<frames>\d+) frames'
        if ($shown | is-not-empty) {
            let s = $shown.0
            let sql = "SELECT count(*) AS n FROM frames f JOIN pages g ON g.id = f.page JOIN projects p ON p.id = g.project WHERE p.name = ? AND g.name = ?"
            let counted = open (db) | query db $sql -p [$s.project $s.page] | get n.0
            if $counted != ($s.frames | into int) {
                fail $"the app shows ($s.frames) frames on page \"($s.page)\", the database has ($counted)"
            }
        }
        if (recording) { steps record-stop | ignore }
        steps quit | ignore
        gone
    }

    let doctor = run-app (cli-timeout) [doctor]
    log "$ designobo doctor"
    log $doctor.said
    if not ($doctor.said | str starts-with "ok:") {
        fail $"doctor: ($doctor.said | lines | first 3 | each { str substring 0..<200 } | str join ';')"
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
    let out = if $record { $"($dir)/($name)/video" } else { $"($dir)/($name)" }
    let db = $"($repo)/tmp/headless-($dir | path basename)-($name).db"
    rm -rf $out
    mkdir $out $"($dir)/fixtures"
    let vars = {
        HL_CASE: $file
        HL_PORT: ($port | into string)
        HL_ROOT: $dir
        HL_OUT: $out
        HL_DB: $db
        HEADLESS_RECORD: (if $record { "1" } else { "0" })
    }
    let script = $"use ($repo)/tests/headless/lib.nu *
try { source ($file | path expand) } catch {|e| threw $e }
finish"
    let r = with-env $vars { ^nu --no-config-file -c $script o+e>| complete }
    if $r.exit_code != 0 {
        with-env $vars { fail $"the case's script failed: ($r.stdout | ansi strip | str trim | str substring 0..<300)" }
    }
    rm-db $db
    let result = if $record { $"($out)/result" } else { $"($dir)/results/($name)" }
    mkdir ($result | path dirname)
    let failures = try { open --raw $"($out)/failures" | str trim } catch { "" }
    let text = if $failures == "" { $"ok   ($name)" } else {
        $"FAIL ($name)\n($failures | lines | each { $'       ($in)' } | str join "\n")"
    }
    $text | save --force $result
    $text
}
