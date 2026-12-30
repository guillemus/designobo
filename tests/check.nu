#!/usr/bin/env nu
# Type-checks, lints, and verifies ObjC selectors, Nu scripts, and the schema map: `mise run check`.
use ../tools/lib.nu [repo run-together]
use ../tools/blood-native.nu ensure-blood-native

def main [] {
    cd $repo
    ensure-blood-native
    let scripts = "for f in (glob **/*.nu --exclude [**/target/** build/** tmp/** .claude/** .blood/**]) { nu-check --debug $f | ignore }"
    let failed = run-together --quiet [
        {name: "Blood check", run: {|| ^blood check --all-errors | complete }}
        {name: "Blood lint", run: {|| ^blood lint | complete }}
        {name: "ObjC selectors", run: {|| ^python3 tools/check-objc.py | complete }}
        {name: "Nu scripts", run: {|| ^nu --no-config-file -c $scripts | complete }}
        {name: "schema map", run: {|| ^tools/schema.nu check | complete }}
    ]
    if $failed > 0 { exit 1 }
}
