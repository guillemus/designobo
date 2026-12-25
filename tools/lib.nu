export const repo = path self ..

export def stamp [] { date now | format date "%Y%m%d-%H%M%S" }

export def trash-name [what: string] {
    let moved_at = date now | format date '%Y-%m-%d %H.%M.%S'
    $"($what) ($moved_at)"
}

export def alive [pid: int] {
    if $pid <= 0 { return false }

    (^kill -0 $pid | complete).exit_code == 0
}

export def rm-db [file: string] {
    rm -f $file $"($file)-wal" $"($file)-shm"
}

# Builds build/designobo-fast unless it's up to date, which tools/build.nu knows from everything it reads.
export def ensure-built [] {
    cd $repo
    let built = ^mise run build:fast | complete
    if $built.exit_code != 0 { error make {msg: $"build:fast failed\n($built.stdout)($built.stderr)"} }
}

# A file for lockf in this checkout, for what only one run at a time may use here.
export def checkout-lock [name: string] { $repo | path join tmp/locks $name }

# Starts a test script over under locks, unless it already has them: a second run that needs one of them
# then stops at once ("already locked") instead of deleting what the first one is using. Call it before
# anything else. lockf lets go of a lock when the script ends, however it does.
export def --env take-locks [files: list<string>, script: string, args: list<string> = []] {
    let held = $files | str join ":"
    if $env.SUITE_LOCK? == $held {
        # Not for what the script runs, which may be another suite.
        hide-env SUITE_LOCK
        return
    }

    for file in $files { mkdir ($file | path dirname) }
    $env.SUITE_LOCK = $held
    let locked = $files | each {|file| [lockf -k -t 0 $file] } | flatten
    exec ...$locked $nu.current-exe --no-config-file $script ...$args
}

export def --wrapped detach [log: string, ...cmd: string] {
    ^sh -c 'log=$1; shift; nohup "$@" </dev/null >"$log" 2>&1 & echo $!' sh $log ...$cmd | into int
}

export def stop-previous [pidfile: string] {
    let pid = try { open --raw $pidfile | str trim | into int } catch { 0 }
    if not (alive $pid) { return }

    ^pkill -P $pid | complete | ignore
    ^kill $pid | complete | ignore
    while (alive $pid) { sleep 100ms }
}

export def --wrapped exit-code [...cmd: string] {
    try {
        ^($cmd.0) ...($cmd | skip 1)
        0
    } catch {|err|
        $err.exit_code? | default 1
    }
}

export def collections [root: string = $repo] {
    [
        $"-collection:libs=($root)/libs"
        $"-collection:app=($root)/src"
        "-define:DSQL_SQLITE_LIB=../../build/lib/libsqlite3.a"
    ]
}

# Points `cli` at a database: the installed app's, or db. The installed app's own CLI writes to its
# database, so a newer checkout never migrates it.
export def --env use-cli [db?: path] {
    let installed = "/Applications/Designobo.app/Contents/MacOS/designobo"
    let own = $db == null and ($installed | path exists)
    let built = $env.DESIGNOBO_BIN? | default $"($repo)/build/designobo-fast"

    $env.DESIGNOBO_DB = $db | default ($env.HOME | path join "Library/Application Support/Designobo/main.db")
    $env.DESIGNOBO_CLI = if $own { $installed } else { $built }
}

export def --wrapped cli [...args: string] {
    let run = ^($env.DESIGNOBO_CLI) ...$args | complete
    if $run.exit_code != 0 { error make {msg: $"designobo ($args | str join ' '): ($run.stderr)"} }
    $run.stdout
}

# A page's id, making the project and the page if they aren't there.
export def find-page [project: string, name: string, about: string] {
    let projects = cli projects | lines | split column "\t" id name
    if $project in $projects.name {
        let found = cli pages $project | parse -r '(?m)^page (?<id>\d+) "(?<name>.*)" \d+ frames' | where name == $name | get id.0?
        if $found != null { return $found }

        cli pages new $project $name -describe $about | parse -r 'page (?<id>\d+)' | get id.0
    } else {
        let first = cli new-project $project | parse -r 'page (?<id>\d+)' | get id.0
        cli pages rename $first $name | ignore
        cli describe -page $first $about | ignore
        $first
    }
}

# Runs every job, {name, run}, at the same time. A job's run returns {exit_code, stdout, stderr}, as
# complete does. Prints what each said, in order, and says how many failed.
export def run-together [jobs: list, --quiet]: nothing -> int {
    let results = $jobs | par-each --keep-order --threads ([($jobs | length) 1] | math max) {|job|
        let began = date now
        let result = try { do $job.run } catch {|err| {exit_code: 1, stdout: "", stderr: $err.rendered} }
        {name: $job.name, took: ((date now) - $began), ...$result}
    }

    for result in $results {
        let failed = $result.exit_code != 0
        let output = [$result.stdout? $result.stderr?] | compact --empty | each { str trim } | str join "\n"
        if ($output | is-not-empty) and ($failed or not $quiet) { print $output }

        let took = $result.took | into int | $in / 1_000_000_000 | math round --precision 2
        let state = if $failed { "FAIL" } else { "ok  " }
        print $"($state) ($result.name) ($took)s"
    }

    $results | where exit_code != 0 | length
}

# A folder of locks over every checkout and shell of the user. $TMPDIR would do for one shell only: others
# may have their own.
def user-locks [name: string] {
    let folder = if $nu.os-info.name == "macos" {
        ^getconf DARWIN_USER_TEMP_DIR | str trim | path join $name
    } else {
        $"/tmp/($name)-(^id -u | str trim)"
    }
    mkdir $folder
    $folder
}

# The locks that keep how many test processes draw at once to what the Mac can take.
export def gpu-slots [] { user-locks designobo-gpu }

const port_block = 200

# The locks of a range of ports, one for each block of them it touches: two runs with a port in common, from
# any checkout, have a lock in common.
export def port-locks [first: int, count: int] {
    let folder = user-locks designobo-ports
    let last = $first + ([$count 1] | math max) - 1
    ($first // $port_block)..($last // $port_block) | each {|block| $"($folder)/($block * $port_block)" }
}

# As many as src/testing.odin's GPU_APPS and as long as its GPU_SLOT_WAIT: they share the locks.
const gpu_apps = 5
const gpu_slot_wait = 180sec

# Runs a command that draws, which doesn't take a slot itself, once it has one. Gives what complete does.
export def --wrapped with-gpu-slot [...cmd: string] {
    let folder = gpu-slots
    let deadline = (date now) + $gpu_slot_wait
    while (date now) < $deadline {
        for slot in 0..<$gpu_apps {
            let ran = ^lockf -k -t 0 $"($folder)/app-($slot)" ...$cmd | complete
            let busy = $ran.exit_code == 75 and ($ran.stderr | str ends-with "already locked\n")
            if not $busy { return $ran }
        }
        sleep 10ms
    }
    {
        exit_code: 75
        stdout: ""
        stderr: $"no GPU slot came free in ($gpu_slot_wait): other tests hold every one of ($folder)/app-*"
    }
}

# with-gpu-slot for a command that may hang: ends it after limit, so that it can't keep the slot. The limit
# goes inside the slot, and doesn't count the wait for one.
export def --wrapped with-gpu-slot-for [limit: duration, ...cmd: string] {
    let ran = with-gpu-slot timeout -k 10 ($limit / 1sec | into string) ...$cmd
    if $ran.exit_code not-in [124 137] { return $ran }

    $ran | update stderr $"($ran.stderr)\n($cmd | first 2 | str join ' ') was ended after ($limit)"
}
