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
    let variants = if ($variants | is-empty) { [base] } else { $variants }
    let tasks = $tasks | split row -r '\s+' | where { $in != "" }
    let out = $out | default ($env.TMPDIR? | default /tmp | path join designobo-agent-bench (stamp)) | path expand
    for v in $variants {
        if not (bin-of $v | path exists) {
            print -e $"no build/agent-bench/($v)/designobo: run build.nu REF ($v)"
            exit 1
        }
    }

    fixtures (bin-of $variants.0) $"($out)/fixtures"

    let queue = $variants | each {|v| $tasks | each {|t| 1..$reps | each {|r| [$v $t $r] } } } | flatten | flatten
    $queue | par-each --threads $jobs {|q| run-one $q.0 $q.1 $q.2 $out } | ignore

    ^python3 -I $"($here)/score.py" $out
}

def run-one [variant: string, task: string, rep: int, out: string] {
    let bin = bin-of $variant
    let dir = $"($out)/($variant)/($task)/($rep)"
    let lines = open --raw $"($here)/tasks/($task).txt" | str replace -r '\n$' '' | lines
    let prompt = $lines | skip 1 | str join "\n"

    rm -rf $dir
    mkdir $"($dir)/bin" $"($dir)/work" $"($dir)/shots"
    cp $"($out)/fixtures/($lines.0).db" $"($dir)/canvas.db"
    $"#!($nu.current-exe) --no-config-file
use ($here)/wrapper.nu
def --wrapped main [...args: string] { wrapper pass ($bin | to nuon) ($dir | to nuon) $args }
" | save --force $"($dir)/bin/designobo"
    ^chmod +x $"($dir)/bin/designobo"
    "" | save --force $"($dir)/calls.log"
    open --raw $"($repo)/assets/skill/SKILL.md" | str replace --all '{{designobo}}' $"($dir)/bin/designobo" | save --force $"($dir)/skill.md"

    let started = date now
    cd $"($dir)/work"
    let vars = {PATH: ($env.PATH | prepend $"($dir)/bin"), DESIGNOBO_DB: $"($dir)/canvas.db"}
    try {
        with-env $vars {
            null | ^timeout -s ALRM ($env.BENCH_TIMEOUT? | default 900) sandbox-exec -f $"($here)/sandbox.sb" -D $"HOME=($env.HOME)" -D $"RUN=($dir)" claude -p $prompt --model ($env.BENCH_MODEL? | default haiku) --setting-sources project --disable-slash-commands --strict-mcp-config --no-session-persistence --append-system-prompt-file $"($dir)/skill.md" --allowedTools Bash Read Write Edit --max-budget-usd ($env.BENCH_BUDGET? | default 2) --output-format stream-json --verbose o> $"($dir)/transcript.jsonl" e> $"($dir)/stderr.txt"
        }
    }
    $"(((date now) - $started) / 1sec | math floor)\n" | save --force $"($dir)/seconds"

    let ids = open $"($dir)/canvas.db" | query db "select id from frames where kind in ('design', '')" | get id
    for id in $ids {
        with-env {DESIGNOBO_DB: $"($dir)/canvas.db"} { ^$bin screenshot $id -o $"($dir)/shots/($id).png" | complete | ignore }
    }
    print $"done ($variant) ($task) ($rep)"
}
