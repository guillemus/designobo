export const repo = path self ..

export def stamp [] { date now | format date "%Y%m%d-%H%M%S" }

export def trash-name [what: string] { $"($what) (date now | format date '%Y-%m-%d %H.%M.%S')" }

export def alive [pid: int] { $pid > 0 and (^kill -0 $pid | complete).exit_code == 0 }

export def rm-db [file: string] {
    rm -f $file $"($file)-wal" $"($file)-shm"
    glob $"($file).views*" | each { rm -rf $in } | ignore
}

export def ensure-built [app: string = "build/designobo-fast"] {
    let fresh = ($app | path exists) and not (ls $"($repo)/src/**/*.odin" | any { $in.modified > (ls $app).0.modified })
    if not $fresh { cd $repo; ^mise run build:fast | ignore }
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
    try { ^($cmd.0) ...($cmd | skip 1); 0 } catch {|e| $e.exit_code? | default 1 }
}

export def collections [root: string = $repo] { [$"-collection:libs=($root)/libs" $"-collection:app=($root)/src"] }
