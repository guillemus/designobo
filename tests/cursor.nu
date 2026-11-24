#!/usr/bin/env nu
# The hand tool's cursor: the closed hand while dragging the canvas, the open hand once let go.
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
let app = $env.DESIGNOBO_BIN? | default ./build/designobo
^$app seed | ignore
^swiftc -O tests/cursor/drag.swift -o build/cursor-drag

let pid = with-env {DESIGNOBO_SHOW: "1", DESIGNOBO_SIZE: "1200x760"} { detach $"($out)/app.log" $app }
let said = try {
    ^$app ctl idle "open:Designobo app — frames" fit tool:hand idle | ignore
    ^build/cursor-drag $pid 3
} catch { "" }
^$app ctl quit | complete | ignore
^kill $pid | complete | ignore
rm-db tmp/test-cursor.db

print $said
if ($said | lines | where { str ends-with ", 0 not" } | length) == 2 {
    print "ok   the cursor is the closed hand while dragging the canvas, the open hand after"
} else {
    print "FAIL the hand tool's cursor showed something else"
    exit 1
}
