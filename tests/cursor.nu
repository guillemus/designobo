#!/usr/bin/env nu
# The cursor stays put: the pointing hand while moving over a button and a layer, the open hand over
# the canvas with the hand tool, the closed hand while dragging it and the open hand once let go.
# macOS only, and it moves the real pointer for a few seconds: AppKit only puts a cursor up for a
# shown window under the real pointer, so a hidden run can't see this. The system cursor is
# sampled every millisecond.
use ../tools/lib.nu [repo rm-db detach]

cd $repo
let out = "build/test/cursor"
rm -rf $out
rm-db tmp/test-cursor.db
mkdir $out tmp

$env.DESIGNOBO_DB = "tmp/test-cursor.db"
$env.DESIGNOBO_FONTS = "offline"
$env.DESIGNOBO_CONTROL = $env.CURSOR_PORT? | default "47811"
let app = $env.DESIGNOBO_BIN? | default ./build/designobo-fast

^$app seed | ignore
^swiftc -O tests/cursor/drag.swift -o build/cursor-drag
^swiftc -O tests/cursor/hover.swift -o build/cursor-hover

# Where the first target that starts this way is, as "x,y".
def at [snapshot: string, target: string] {
    $snapshot
        | lines
        | where ($it | str contains $" ($target)")
        | first
        | split row " "
        | last
}

let pid = with-env {DESIGNOBO_SHOW: "1", DESIGNOBO_SIZE: "1200x760"} {
    detach $"($out)/app.log" $app app
}
let said = try {
    ^$app ctl idle "open:Designobo app — frames" fit idle | ignore

    let snapshot = ^$app ctl snapshot
    let logo = at $snapshot 'button "All projects"'
    let layer = at $snapshot 'layer "'
    let hover = ^build/cursor-hover $pid 1.5 $"($logo),pointer" $"($layer),pointer"

    ^$app ctl tool:hand idle | ignore
    let canvas = ^build/cursor-hover $pid 1.5 700,600,open
    let drag = ^build/cursor-drag $pid 3
    [$hover $canvas $drag] | str join "\n"
} catch {|err|
    $err.msg
}

^$app ctl quit | complete | ignore
^kill $pid | complete | ignore
rm-db tmp/test-cursor.db

print $said
let steady = $said | lines | where { str ends-with ", 0 not" }
if ($steady | length) == 5 {
    print "ok   the cursor never changes while hovering or dragging"
} else {
    print "FAIL the cursor showed something else"
    exit 1
}
