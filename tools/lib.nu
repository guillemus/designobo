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

def is-fresh [app: string] {
    if not ($app | path exists) { return false }

    let built_at = (ls $app).0.modified
    let changed = ls $"($repo)/src/**/*.odin" | any {|source| $source.modified > $built_at }
    not $changed
}

export def ensure-built [app: string = "build/designobo-fast"] {
    if not (is-fresh $app) {
        cd $repo
        ^mise run build:fast | ignore
    }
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

# The locks that keep how many test processes draw at once, over every checkout and shell of the user,
# to what the Mac can take. $TMPDIR would do for one shell only: others may have their own.
export def gpu-slots [] {
    let folder = if $nu.os-info.name == "macos" {
        ^getconf DARWIN_USER_TEMP_DIR | str trim | path join designobo-gpu
    } else {
        $"/tmp/designobo-gpu-(^id -u | str trim)"
    }
    mkdir $folder
    $folder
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
