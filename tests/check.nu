#!/usr/bin/env nu
# Type-checks everything at the same time: `mise run check`. Fails when any part does.
use ../tools/lib.nu [repo collections run-together]

const vet = [-vet-unused -vet-using-stmt -strict-style]

# Odin starts a thread per core; with six of them at once, two each are quicker.
def --wrapped odin-check [source: string, ...flags: string] {
    let all = [...(collections) ...$vet -thread-count:2 ...$flags]
    {name: ([$source ...$flags] | str join " "), run: {|| ^odin check $source ...$all | complete }}
}

def main [] {
    cd $repo
    let scripts = "for f in (glob **/*.nu --exclude [**/target/** build/** tmp/** .claude/**]) { nu-check --debug $f | ignore }"
    let failed = run-together --quiet [
        (odin-check src -define:DUI_TEST=true)
        (odin-check src)
        (odin-check tests/css)
        (odin-check tests/instances -no-entry-point)
        (odin-check tests/bench)
        (odin-check tools/motion)
        {name: "Nu scripts", run: {|| ^nu --no-config-file -c $scripts | complete }}
        {name: "schema map", run: {|| ^tools/schema.nu check | complete }}
    ]
    if $failed > 0 { exit 1 }
}
