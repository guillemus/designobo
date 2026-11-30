#!/usr/bin/env nu
use ../lib.nu [repo stamp]
use fixtures.nu

const here = path self .

def bin-of [variant: string] { $"($repo)/build/agent-bench/($variant)/designobo" }

def main [
    --reps (-n): int = 5
    --jobs (-j): int = 8
    --tasks (-t): string = "reuse extract handoff team grow-messy change-everywhere new-variant flow"
    --out (-o): string
    ...variants: string
] {
    let variants = if ($variants | is-empty) {
        [base]
    } else {
        $variants
    }
    let tasks = $tasks | split row -r '\s+' | where { $in != "" }
    let default_out = $env.TMPDIR? | default /tmp | path join designobo-agent-bench (stamp)
    let out = $out | default $default_out | path expand

    for variant in $variants {
        if not (bin-of $variant | path exists) {
            print -e $"no build/agent-bench/($variant)/designobo: run build.nu REF ($variant)"
            exit 1
        }
    }

    fixtures (bin-of $variants.0) $"($out)/fixtures"

    let queue = $variants | each {|variant|
        $tasks | each {|task|
            1..$reps | each {|rep| [$variant $task $rep] }
        }
    } | flatten | flatten
    $queue | par-each --threads $jobs {|job| run-one $job.0 $job.1 $job.2 $out } | ignore

    ^python3 -I $"($here)/score.py" $out
}

def run-one [variant: string, task: string, rep: int, out: string] {
    let bin = bin-of $variant
    let dir = $"($out)/($variant)/($task)/($rep)"
    let lines = open --raw $"($here)/tasks/($task).txt" | str replace -r '\n$' '' | lines
    let fixture = $lines.0
    let prompt = $lines | skip 1 | str join "\n"

    rm -rf $dir
    mkdir $"($dir)/bin" $"($dir)/work" $"($dir)/shots"
    cp $"($out)/fixtures/($fixture).db" $"($dir)/canvas.db"

    let wrapper = $"($dir)/bin/designobo"
    $"#!($nu.current-exe) --no-config-file
use ($here)/wrapper.nu
def --wrapped main [...args: string] { wrapper pass ($bin | to nuon) ($dir | to nuon) $args }
" | save --force $wrapper
    ^chmod +x $wrapper

    "" | save --force $"($dir)/calls.log"
    let skill = open --raw $"($repo)/assets/skill/SKILL.md" | str replace --all '{{designobo}}' $wrapper
    $skill | save --force $"($dir)/skill.md"

    let started = date now
    cd $"($dir)/work"
    let vars = {
        PATH: ($env.PATH | prepend $"($dir)/bin")
        DESIGNOBO_DB: $"($dir)/canvas.db"
    }
    let timeout = $env.BENCH_TIMEOUT? | default 900
    let model = $env.BENCH_MODEL? | default haiku
    let budget = $env.BENCH_BUDGET? | default 2
    let sandbox_args = [
        -f $"($here)/sandbox.sb"
        -D $"HOME=($env.HOME)"
        -D $"RUN=($dir)"
    ]
    let claude_args = [
        -p $prompt
        --model $model
        --setting-sources project
        --disable-slash-commands
        --strict-mcp-config
        --no-session-persistence
        --append-system-prompt-file $"($dir)/skill.md"
        --allowedTools Bash Read Write Edit
        --max-budget-usd $budget
        --output-format stream-json
        --verbose
    ]
    try {
        with-env $vars {
            null | ^timeout -s ALRM $timeout sandbox-exec ...$sandbox_args claude ...$claude_args o> $"($dir)/transcript.jsonl" e> $"($dir)/stderr.txt"
        }
    }
    let seconds = ((date now) - $started) / 1sec | math floor
    $"($seconds)\n" | save --force $"($dir)/seconds"

    let ids = open $"($dir)/canvas.db" | query db "select id from frames where kind in ('design', '')" | get id
    for id in $ids {
        with-env {DESIGNOBO_DB: $"($dir)/canvas.db"} {
            ^$bin screenshot $id -o $"($dir)/shots/($id).png" | complete | ignore
        }
    }
    print $"done ($variant) ($task) ($rep)"
}
