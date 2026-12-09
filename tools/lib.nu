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
    glob $"($file).views*" | each {|view| rm -rf $view } | ignore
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
