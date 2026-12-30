#!/usr/bin/env nu
# Frame times of the app itself on generated boards, compared like run.nu's (README.md).
use ../../tools/lib.nu [repo rm-db]
use lib.nu [out claim builds report]

const here = path self .
const boards = path self canvas
const baseline_file = path self canvas/baseline.json

# How canvas/board.sql lays its pages out.
const pages = [
    [name id target];
    [screens 1 11067]
    [board 2 21067]
    [big 3 31315]
]
const writes_each = 6
const rest_ms = 1000

# How an action's frames are told from the rest of its run: `built` are the ones that drew the scene
# again; `hit` is the busiest frame after each of its steps that start with `step`, and `write` after
# each write of another process.
const actions = [
    [name frames step];
    [pan-far built ""]
    [pan built ""]
    [zoom built ""]
    [drag built ""]
    [hover hit "move:"]
    [select-all hit "key:cmd+a"]
    [type hit "type:"]
    [rewrite write ""]
    [add write ""]
    [rename write ""]
    [delete write ""]
]

const times = [
    [key against baseline floor];
    [first_ms 0.50 1.00 8]
    [open_ms 0.20 0.30 30]
    [rest_ms 0.25 0.50 40]
    [memory_mb 0.05 0.10 10]
    [typical_ms 0.25 0.35 0.4]
    [p95_ms 0.60 0.80 2]
    [worst_ms 0.75 1.00 5]
    [gpu_ms 0.40 0.60 1]
    [shown_ms 0.50 0.70 30]
]

# The workspace folder of a tree: the root here, or blood/ in an older commit.
def workspace-of [tree: string] {
    if ($tree | path join workspace.blood | path exists) { $tree } else { $tree | path join blood }
}

def build [tree: string, bin: string] {
    let native = $tree | path join tools/blood-native.nu
    if ($native | path exists) { ^$nu.current-exe --no-config-file $native }
    cd (workspace-of $tree)
    let built = ^blood build desktop.dev.main --release -o $bin | complete
    if $built.exit_code != 0 { error make {msg: $"blood build desktop.dev.main failed\n($built.stdout)($built.stderr)"} }
}

# Each build seeds its own database, as their schemas may differ.
def fixture [build: record] {
    let db = $"($out)/canvas/($build.name).db"
    rm-db $db
    cd $repo
    ^$build.bin --db $db seed | ignore

    cd $boards
    open --raw board.sql | ^sqlite3 -bail $db
    ^sqlite3 $db "PRAGMA journal_mode = DELETE; VACUUM" | ignore
}

def steps [page: record, shots: any] {
    let look = $"camon:($page.target)-0,0.5"
    # A cap, as a page that never settles would wait for ever.
    let settle = "idle:1"
    let shot = {|name| if $shots == null { [] } else { [$"shot:($shots)/($page.name)-($name).png"] } }
    # What a segment does, after its setup has settled, so the setup isn't timed.
    let segment = {|name, setup, doing|
        [log:scn=- ...$setup $settle $"log:scn=($name)" ...$doing log:scn=- ...(do $shot $name)]
    }
    let times = {|count, ...steps| 1..$count | each { $steps } | flatten }

    let hovers = 0..<40 | each {|i| $"move:(420 + $i * 37 mod 900),(140 + $i * 53 mod 800)" }
    let drags = ["1010,650" "890,570" "1010,650" "890,570" "1010,650"] | each {|to| $"drag:@Edit target>($to)" }

    # The memory opening a page takes for a while is given back about 1.5 s later.
    [
        "open:Bench" $settle
        "log:scn=open" $"visit:($page.name)" "idle:2" "wait-real:1500" "log:scn=rest" $"wait-real:($rest_ms)" "log:scn=-"
        ...(do $segment pan-far ["camfit:0.5,0.5,2"] ["coast:8,3,120" "coast:-8,-3,120"])
        ...(do $segment pan [$look] ["coast:24,8,120" "coast:-24,-8,120"])
        ...(do $segment zoom ["camfit:0.5,0.5,1"] [
            ...(do $times 20 "cmdwheel:890,570|60")
            ...(do $times 20 "cmdwheel:890,570|-60")
        ])
        ...(do $segment hover [$look] $hovers)
        ...(do $segment select-all ["camfit:0.5,0.5,1"] (do $times 5 key:cmd+a wait-real:60 key:esc wait-real:60))
        ...(do $segment drag [$look] $drags)
        ...(do $segment type [key:esc $look $settle "click:@Edit target" "dbl:@Edit target"] (do $times 20 type:a wait-real:20))
        ...($actions | where frames == write | each {|action|
            do $segment $action.name [key:esc key:esc key:esc $look] [$"wait-real:($writes_each * 200 + 500)"]
        } | flatten)
        quit
    ]
}

# Another process writing while the app shows the page, as an agent does: it rewrites a screen, then
# adds copies of it, renames them and deletes them. Returns when each write was done, in the trace's
# clock, by action.
def write-outside [db: string, trace: string, frame: int] {
    let bumped = "rev = \(SELECT value FROM counters WHERE name = 'rev')"

    $actions | where frames == write | each {|action|
        while not ((try { open --raw $trace } catch { "" }) | str contains $"log:scn=($action.name)\n") { sleep 100ms }

        let done = 1..$writes_each | each {|i|
            sleep 200ms
            let copy = 900000 + $i
            let sizes = if $i mod 2 == 1 { ["12.5px" "12.25px"] } else { ["12.25px" "12.5px"] }
            let change = match $action.name {
                rewrite => $"
                    UPDATE frames
                    SET html = replace\(html, 'font-size: ($sizes.0)', 'font-size: ($sizes.1)'), ($bumped)
                    WHERE id = ($frame)"
                add => $"
                    INSERT INTO frames \(id, page, name, x, y, position, html, next_id, updated_at, rev)
                    SELECT ($copy), page, 'Added ($i)', x + ($i * 40), y + ($i * 40), ($copy),
                        replace\(html, ' id=\"($frame)-', ' id=\"($copy)-'), next_id, 0,
                        \(SELECT value FROM counters WHERE name = 'rev')
                    FROM frames WHERE id = ($frame)"
                rename => $"UPDATE frames SET name = 'Renamed ($i)', ($bumped) WHERE id = ($copy)"
                delete => $"DELETE FROM frames WHERE id = ($copy)"
            }
            ^sqlite3 -bail -cmd ".timeout 2000" $db $"
                BEGIN IMMEDIATE;
                UPDATE counters SET value = value + 1 WHERE name = 'rev';
                ($change);
                COMMIT;
                SELECT unixepoch\('subsec') * 1000;" | into float
        }
        {action: $action.name, done: $done}
    }
}

def percentile [share: float] {
    let sorted = $in | sort
    $sorted | get ([(($sorted | length) * $share | into int) (($sorted | length) - 1)] | math min)
}

def read-trace [file: string] {
    let lines = open --raw $file | lines | split column "\t" --collapse-empty=false
    let kinds = $lines | group-by column0
    let steps = $kinds.step | each {|line| {at: ($line.column1 | into float), step: $line.column4} }
    # A tick's cpu and gpu lines follow it, one each.
    let ticks = $kinds.tick | zip $kinds.cpu | zip $kinds.gpu | each {|line|
        let tick = $line.0.0
        {
            at: ($tick.column1 | into float)
            end: (($tick.column1 | into float) + ($tick.column4 | into float))
            cpu: ($line.0.1.column1 | into float)
            gpu: ($line.1.column2 | into float)
            visible: ($tick.column9 | into int)
            missing: (($tick.column12 | into int) + ($tick.column13 | into int))
            built: (($tick.column21 | into int) > 0)
            mb: (($tick.column23 | into int) / 1048576)
        }
    }
    # Blood's app writes these instead of ticks for the turns of its loop that do nothing.
    let idle = $kinds.idle? | default [] | each {|line| {at: ($line.column1 | into float), cpu: ($line.column2 | into float), mb: (($line.column3 | into int) / 1048576)} }
    {steps: $steps, ticks: $ticks, idle: $idle}
}

def round [places: int = 3] { math round -p $places }

def measured [action: record, trace: record, writes: table] {
    let start = $trace.steps | where step == $"log:scn=($action.name)" | get 0.at
    let stop = $trace.steps | where step == "log:scn=-" and at > $start | get 0.at
    let ticks = $trace.ticks | where at >= $start and at < $stop

    let hits = if $action.frames == write { $writes | where action == $action.name | get 0.done } else if $action.frames == hit {
        $trace.steps | where at >= $start and at < $stop | where {|row| $row.step | str starts-with $action.step } | get at
    } else { [] }
    let samples = if $action.frames == built { $ticks | where built } else {
        # The next write can land during the frame that draws this one, whose `at` is then after it.
        let over = if $action.frames == write { 1 } else { 0 }
        $hits | append $stop | window 2 | each {|span|
            let count = $ticks | where at >= $span.0 and at < $span.1 | length
            $ticks | where at >= $span.0 | first ($count + $over) | sort-by cpu | last 1
        } | flatten
    }
    if ($samples | length) < 5 {
        error make {msg: $"($action.name) drew ($samples | length) frames: its steps no longer do anything"}
    }

    let shown = if $action.name == rewrite {
        $hits | each {|write| ($ticks | where built and end > $write | get 0.end) - $write } | math median | round 1
    }
    {
        typical_ms: ($samples.cpu | math median | round)
        p95_ms: ($samples.cpu | percentile 0.95 | round)
        worst_ms: ($samples.cpu | math max | round)
        gpu_ms: (($ticks.gpu | math sum) / ([($ticks | where gpu > 0 | length) 1] | math max) | round)
        shown_ms: $shown
    }
}

def opening [trace: record] {
    let visit = $trace.steps | where step =~ '^visit:' | get 0.at
    let rest = $trace.steps | where step == "log:scn=rest" | get 0.at
    let ticks = $trace.ticks | where end > $visit
    let drawn = $ticks | where visible > 0 and missing == 0 and end < $rest | get -o 0.end
    let resting = $ticks | where at >= $rest and at < $rest + $rest_ms
    let idle = $trace.idle | where at >= $rest and at < $rest + $rest_ms
    {
        first_ms: ($ticks.0.end - $visit | round 1)
        open_ms: (if $drawn != null { $drawn - $visit | round 1 })
        rest_ms: ([0.0 ...$resting.cpu ...$idle.cpu] | math sum | round 1)
        memory_mb: ([...$resting.mb ...$idle.mb] | math max | round 1)
    }
}

# One run of the app on one page: a row for opening it and one per action.
def run-page [build: record, page: record, shots: any] {
    let dir = $"($out)/canvas"
    let db = $"($dir)/run.db"
    let trace = $"($dir)/trace-($build.name).tsv"
    let script = $"($dir)/steps"
    let writes = $"($dir)/writes.json"
    rm-db $db
    rm -f $trace $writes
    ^cp -c $"($dir)/($build.name).db" $db
    steps $page $shots | str join ";" | save --force $script

    let frame = $page.target + 1
    let writer = job spawn { write-outside $db $trace $frame | to json | save --force $writes }
    let done = ^$build.bin --db $db --trace $trace --do $"@($script)" --size 1728x1080 --hz 120 --offline-fonts app | complete
    if $done.exit_code != 0 or ($done.stdout | str contains "FAIL") {
        try { job kill $writer }
        print -e $"\n($page.name) failed\n($done.stdout)\n($done.stderr)"
        exit 2
    }

    let edited = ^sqlite3 $db $"
        SELECT instr\(ran.html, 'aaaaaaaaaa') > 0 AND ran.x > made.x
        FROM frames ran JOIN made.frames made USING \(id)
        WHERE ran.id = ($page.target)" -cmd $"ATTACH '($dir)/($build.name).db' AS made" | str trim
    if $edited != "1" {
        print -e $"\n($page.name): Edit target wasn't dragged and typed in"
        exit 2
    }

    let trace = read-trace $trace
    let writes = open $writes
    [
        ({name: $"($page.name) open", build: $build.name} | merge (opening $trace))
        ...($actions | each {|action|
            {name: $"($page.name) ($action.name)", build: $build.name} | merge (measured $action $trace $writes)
        })
    ]
}

def measure [builds: list<record>, asked: list<record>, rounds: int] {
    let samples = 1..$rounds | each {|round|
        print -n -e $"\rround ($round)/($rounds)"
        let order = if $round mod 2 == 0 { $builds | reverse } else { $builds }

        $asked | each {|page| $order | each {|build| run-page $build $page null } | flatten } | flatten
    }
    print -e ""

    $samples | flatten
}

def show [results: list<any>] {
    let opened = $results | where first_ms != null
    let frames = $results | where first_ms == null

    $opened | select name first_ms open_ms rest_ms memory_mb | table --index false | print
    $frames | select name typical_ms p95_ms worst_ms gpu_ms shown_ms | table --index false --width 200 | print
}

def main [
    ...names: string       # only these pages: screens, board, big
    --against: string      # compare with this commit or branch, both measured now
    --update               # record the results as canvas/baseline.json
    --rounds: int          # runs of the app per page: 2, or 3 to update
    --shots                # save the canvas after every action to build/bench/shots and stop
] {
    # Now and then a run is fast by chance, which a baseline of two would keep.
    let rounds = $rounds | default (if $update { 3 } else { 2 })
    let asked = $pages | where {|page| ($names | is-empty) or $page.name in $names }
    if ($asked | is-empty) {
        print -e $"the pages are ($pages.name | str join ', ')"
        exit 2
    }

    mkdir $"($out)/bin" $"($out)/shots" $"($out)/canvas"
    claim
    let builder = {|tree, bin| build $tree $bin }
    let to_measure = builds $against canvas $builder
    for build in $to_measure { fixture $build }

    if $shots {
        for page in $asked { run-page $to_measure.0 $page $"($out)/shots" | ignore }
        print $"($out)/shots"
        return
    }

    let bench = {
        baseline: $baseline_file
        all: ($pages.name | each {|page| [open ...$actions.name] | each {|action| $"($page) ($action)" } } | flatten)
        times: $times
        best: []
        counts: []
        measure: {|cases, rounds|
            let again = $cases | default [] | each { split row " " | first } | uniq
            measure $to_measure ($asked | where {|page| $cases == null or $page.name in $again }) $rounds
        }
        show: {|results| show $results }
    }
    report $bench $rounds $against $update
}
