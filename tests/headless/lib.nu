use ../../tools/lib.nu [gpu-slots port-locks]

const repo = path self ../..

# Global CLI flags every dev-build invocation takes: where the library is, never waiting on the disk,
# the GPU slots folder and the notify ports. Fonts are offline when the case asked.
export def base-flags [] {
    let flags = [
        --sync-off
        --gpu-slots (gpu-slots)
        --notify ($env.HL_NOTIFY? | default "45000")
    ]
    if ($env.HL_FONTS? == "offline") { $flags ++ [--offline-fonts] } else { $flags }
}

# Makes the CLI commands and launches of this case use offline fonts.
export def --env offline-fonts [] {
    $env.HL_FONTS = "offline"
}

# What timeout exits with when it ran out.
const timed_out = 124

export def app [] { $env.DESIGNOBO_BIN? | default $"($repo)/build/designobo-test" }
export def out [] { $env.HL_OUT }
export def db [] { $env.HL_DB }
def step-timeout [] { $env.HEADLESS_STEP_TIMEOUT? | default 20 | into int }
def cli-timeout [] { $env.HEADLESS_CLI_TIMEOUT? | default 10 | into int }

# How many CLI commands a case may run at once.
export def cli-jobs [] { $env.HEADLESS_JOBS? | default (sys cpu | length) | into int }

def first-match [pattern: string] {
    lines
        | where { $in =~ $pattern }
        | get 0?
        | default ""
}

export def fail [message: string] { $"($message)\n" | save --append $"(out)/failures" }

# How long something took, for the log.
def since [began: datetime] { $"[(((date now) - $began) // 1ms)ms]" }

def log [message: string] { $"($message)\n" | save --append $"(out)/steps.log" }

def app-pid [] { try { open --raw $"(out)/app.pid" | into int } catch { 0 } }

# The app runs as a job of the case's Nu, which ends with it.
export def alive [] {
    let app_job = try { open --raw $"(out)/app.job" | into int } catch { return false }
    $app_job in (job list | get id)
}

def run-app [timeout: int, args: list<string>]: any -> record {
    let input = $in | default ""
    let bin = app
    let flags = [...(base-flags) --db (db) --timeout ($timeout | into string)]
    let result = $input | ^$bin ...$flags ...$args o+e>| complete

    {said: ($result.stdout | str trim --right), code: $result.exit_code}
}

# Posts steps to the app, as `designobo ctl` sends them, without a process for each.
def post-steps [steps: string] {
    let url = $"http://127.0.0.1:($env.HL_PORT)/"
    let limit = step-timeout | into duration --unit sec
    $steps | http post --max-time $limit --content-type text/plain --headers {X-Designobo-Control: "1"} $url
}

def launch [fonts: string = "offline"] {
    let log = $"(out)/app.log"
    let flags = ([
        --db (db)
        --control $env.HL_PORT
        --size ($env.HL_SIZE? | default "1440x900")
        --hz 60
        --sync-off
        --gpu-slots (gpu-slots)
        --notify ($env.HL_NOTIFY? | default "45000")
    ]
        ++ (if $fonts == "offline" { [--offline-fonts] } else { [] })
        ++ (if $env.HL_CLOCK? == "virtual" { [--virtual-clock] } else { [] })
        ++ (if $env.HL_GPU? == "null" { [--null-gpu] } else { [] }))
    let said_before = try { open --raw $log | str length } catch { 0 }
    let bin = app
    let job = job spawn { ^$bin ...$flags app o+e>> $log }

    mut pids = []
    for _ in 1..200 {
        $pids = job list | where id == $job | get pids.0? | default []
        if ($pids | is-not-empty) { break }

        sleep 5ms
    }
    $pids | get 0? | default 0 | save --force $"(out)/app.pid"

    $job | save --force $"(out)/app.job"

    # Until it listens there's nobody to post to. Waiting for a GPU slot isn't its own time: it gives
    # up on that by itself after 180 s, unless it hangs before it gets there.
    let slot_deadline = (date now) + 200sec
    let limit = step-timeout | into duration --unit sec
    mut deadline = (date now) + $limit
    mut waiting = $env.HL_GPU == "metal"
    mut started = false
    while (alive) and ($waiting or (date now) < $deadline) {
        if $waiting {
            $waiting = try { (open --raw $log | str substring $said_before.. | str contains "has a GPU slot") == false } catch { true }
            $deadline = (date now) + $limit
            if $waiting and (date now) > $slot_deadline { break }
            if $waiting { sleep 5ms; continue }
        }
        $started = try { post-steps "idle;idle" | ignore; true } catch { false }
        if $started { break }

        sleep 5ms
    }
    if not $started {
        let slot = if $waiting and (alive) {
            "it never got to a GPU slot"
        } else {
            try { open --raw $log | first-match "GPU slot (came|of)|can't open the GPU slot" } catch { "" }
        }
        fail $"the app didn't start($slot | if $in == '' { '' } else { $': ($in)' })"
        error make {msg: "the app didn't start"}
    }
}

def rm-db [file: string] {
    rm -f $file $"($file)-wal" $"($file)-shm"
}

# Starts the app on an empty library, on a fixture, or with --seeded on the ten seed projects.
export def start [fixture?: string, --online, --seeded] {
    let from = if $seeded {
        $"($env.HL_ROOT)/seeded.db"
    } else if $fixture == null {
        $"($env.HL_ROOT)/empty.db"
    } else {
        $"($env.HL_ROOT)/fixtures/($fixture).db"
    }
    rm-db (db)
    ^cp -c $from (db)
    launch (if $online { "online" } else { "offline" })
}

# Builds a library once for the case, on an empty one, or with --seeded on the ten seed projects.
export def fixture [name: string, build: closure, --seeded] {
    let key = [$env.HL_CASE $"($repo)/tests/headless/lib.nu"] | each { open --raw $in } | str join | hash sha256 | str substring 0..<12
    let path = $"($env.HL_ROOT)/fixtures/($name).db"
    let made = try { open --raw $"($path).key" | str trim } catch { "" }
    if ($path | path exists) and $made == $key { return }

    let building = $"($path).building"
    rm-db $building
    let from = if $seeded { "seeded" } else { "empty" }
    ^cp -c $"($env.HL_ROOT)/($from).db" $building
    with-env {HL_DB: $building} { do $build }
    ^sqlite3 $building 'PRAGMA wal_checkpoint(TRUNCATE)' | ignore

    mv -f $building $path
    rm-db $building
    $key | save --force $"($path).key"
}

# The benchmark's project: the same 120 screens on the pages "screens" and "board", 600 on "big", and
# the empty "start".
export def bench-board [] {
    cd $"($repo)/tests/bench/canvas"
    open --raw board.sql | ^sqlite3 -bail (db)
    ^sqlite3 (db) "DELETE FROM images WHERE sha NOT IN (SELECT image FROM frame_images)"
}

# Starts the app again on the database it left.
export def restart [] {
    gone
    launch
}

def do-steps [args: list<string>] {
    let said = $args | str join ' '
    if not (alive) {
        log $"$ steps ($said) \(the app is gone)"
        return {said: "", code: 1}
    }

    let began = date now
    let result = try {
        {said: (post-steps ($args | str join ";") | str trim --right), code: 0}
    } catch {|e|
        if (date now) - $began >= (step-timeout | into duration --unit sec) {
            fail $"steps took over (step-timeout)s: ($said)"
        }
        {said: $"no answer: ($e.msg) ($e.debug)", code: 1}
    }
    log $"$ steps ($said) (since $began)"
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
    let pids = ^pgrep -f $"^(app)" | complete | get stdout | lines
    if ($pids | is-empty) { return }

    let found = ^ps eww -o pid=,command= -p ($pids | str join ,) | complete | get stdout | lines
    for process in ($found | where { str contains $"--db (db) " }) {
        let pid = $process | str trim | split row " " | first
        if ($pid | into int) != $mine { ^kill -9 $pid | complete | ignore }
    }
}

def run-cli [args: list<string>]: any -> record {
    let input = $in
    let began = date now
    let result = $input | run-app (cli-timeout) $args
    if $result.code == $timed_out { strays }

    let said = $args | str join ' '
    log $"$ designobo ($said | str substring 0..<300) (since $began)"
    log ($result.said | str substring 0..<2000)

    if $result.code == $timed_out {
        fail $"designobo ($args.0) took over (cli-timeout)s"
    }
    if $result.code in 130..149 {
        let why = $result.said | first-match 'Bounds|panic|Invalid|unwrap' | str substring 0..<200
        fail $"designobo ($args.0) crashed \(($result.code)): ($why)"
    }
    $result
}

# Runs CLI commands one after another in a single process, for setting up many frames: each is its
# arguments, or {args, stdin}. Gives what each said; a command that fails fails the case.
export def cli-batch [commands: list, --timeout: int = 60]: nothing -> list<string> {
    let batch = $commands | each {|command|
        let whole = if ($command | describe) =~ "^record" { $command } else { {args: $command, stdin: ""} }
        $whole | update args { each { into string } }
    }
    let began = date now
    let result = $batch | to json --raw | run-app $timeout [batch]
    log $"$ designobo batch of ($commands | length) (since $began)"
    log ($result.said | str substring 0..<2000)
    if $result.code != 0 {
        let why = $result.said | first-match '^designobo:|Bounds|panic|Invalid|unwrap' | str substring 0..<200
        fail $"a batch of ($commands | length) commands failed \(($result.code)): ($why)"
    }
    $result.said | split row -r '\x{1e}\d+\n?' | first ($commands | length) | each { str trim --right }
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

# Whether the app comes to rest within some seconds: of its own clock, which the virtual one skips
# through, and also of real ones.
export def settles [seconds: int = 5, --within: duration = 4500ms] {
    let said = steps $"idle:($seconds)"
    not ($said | str contains "still busy") and ($said | took) < ($within / 1ms)
}

# How many frames the app makes while it's left alone. Between steps it runs on the real clock.
export def frames-over [time: duration] {
    let made = {|| steps status | parse -r 'failed, (?<n>\d+) frames' | get n.0 | into int }
    let before = do $made
    sleep $time
    (do $made) - $before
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

def pixels [...args: string] {
    let result = run-app 30 [pixels ...$args]
    if $result.code != 0 { error make {msg: $result.said} }
    $result.said
}

# Pixels whose red, green and blue are all between low's and high's, inclusive.
export def count-px [file: string, low: list<int>, high: list<int>, --crop: string = "", --per: int = 1] {
    let count = pixels count $file ($low | str join ",") ($high | str join ",") $crop | into int
    ($count / $per) + 0.5 | math floor
}

export def magenta [file: string] { count-px $file [250 0 250] [255 5 255] }

# The box, in the crop, around every size by size block of pixels between low and high; null without one.
export def block-of-px [file: string, low: list<int>, high: list<int>, size: int, crop: string] {
    pixels block $file ($low | str join ",") ($high | str join ",") ($size | into string) $crop
        | parse -r '^(?<w>\d+)x(?<h>\d+)\+(?<x>\d+)\+(?<y>\d+)$'
        | into int w h x y
        | get 0?
}

export def width [file: string] { pixels size $file | split row " " | first | into int }

export def differing-px [a: string, b: string, crop: string] { pixels diff $a $b $crop }

# How much each picture of folder a differs from the one of the same name in b.
export def differing-pictures [a: string, b: string] {
    pixels diff $a $b | lines | split column "\t" name px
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
    for _ in 1..1000 {
        if not (alive) { break }

        sleep 5ms
    }
    if (alive) { ^kill (app-pid) | complete | ignore }
    rm -f $"(out)/app.job"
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
        let why = open --raw $"(out)/app.log" | first-match '(?i)panic|Bounds|Invalid|fault|unwrap'
        fail $"the app died: ($why | str substring 0..<200)"
    } else {
        if not (settles) { fail "the app didn't settle within 5s" }
        check-frame-count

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

# Cases whose app takes shots, makes a picture or plays a video need the real GPU. The rest run on one
# that draws nothing, where the app stops at any of these. Their CLI's pictures are real either way.
export def needs-gpu [file: string] {
    let source = open --raw $file | str replace --all --regex '(?m)^\s*#.*$' "" | str replace --all "export PATH" ""
    if $source =~ 'HL_GPU = "null"' { return false }

    $source =~ '\bshot:|\brecord-real:|(?i)eyedrop|button:export|\bvideo'
}

# Names a folder of results in what is kept outside it, whichever folder it's in.
export def root-id [dir: string] {
    let hash = $dir | path expand | path split | path join | hash sha256 | str substring 0..<12
    $"($dir | path basename)-($hash)"
}

# How far below HEADLESS_PORT the ports start on which the apps are told of writes, and how many each may
# listen on (NOTIFY_PORTS in library/notify.blood).
const notify_below = 3200
const notify_ports = 16

# A case's ports: the one its app is driven on, and the first of those it's told of writes on.
export def case-ports [first: int, index: int] {
    {control: ($first + $index), notify: ($first - $notify_below + $index * $notify_ports)}
}

# The locks of every port that a run of so many cases may use.
export def run-locks [first: int, cases: int] {
    if $cases * $notify_ports > $notify_below { error make {msg: $"($cases) cases need a larger notify_below"} }

    let notify = $first - $notify_below
    [...(port-locks $first $cases) ...(port-locks $notify ($cases * $notify_ports))] | uniq
}

export def run-case [file: string, ports: record<control: int, notify: int>, dir: string] {
    let name = $file | path parse | get stem
    let out = $"($dir)/($name)"
    let db = $"($repo)/tmp/headless-(root-id $dir)-($name).db"
    rm -rf $out
    mkdir $out $"($dir)/fixtures"

    let vars = {
        HL_CASE: $file
        HL_PORT: ($ports.control | into string)
        HL_ROOT: $dir
        HL_OUT: $out
        HL_DB: $db
        HL_GPU: (if (needs-gpu $file) { "metal" } else { "null" })
        HL_CLOCK: ($env.HEADLESS_CLOCK? | default virtual)
    } | merge {HL_NOTIFY: ($ports.notify | into string)}
    let script = $"use ($repo)/tests/headless/lib.nu *
try { source ($file | path expand) } catch {|e| threw $e }
finish"
    let ran = with-env $vars { ^$nu.current-exe --no-config-file -c $script o+e>| complete }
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

    let result_file = $"($dir)/results/($name)"
    mkdir ($result_file | path dirname)
    $text | save --force $result_file
    $text
}
