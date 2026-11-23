#!/usr/bin/env bash
# The hand tool's cursor: the closed hand while dragging the canvas, the open hand once let go.
# macOS only, and it moves the real pointer for a few seconds: AppKit only puts a cursor up for a
# shown window under the real pointer, so a hidden run can't see this. The system cursor is
# sampled every millisecond.
set -euo pipefail
cd "$(dirname "$0")/.."

out=build/test/cursor
rm -rf "$out" tmp/test-cursor.db*
mkdir -p "$out" tmp
export DESIGNOBO_DB=tmp/test-cursor.db DESIGNOBO_FONTS=offline DESIGNOBO_CONTROL=${CURSOR_PORT:-47811}
app=${DESIGNOBO_BIN:-./build/designobo}
$app seed >/dev/null
swiftc -O tests/cursor/drag.swift -o build/cursor-drag

DESIGNOBO_SHOW=1 DESIGNOBO_SIZE=1200x760 $app >"$out/app.log" 2>&1 &
pid=$!
trap 'kill $pid 2>/dev/null || true; rm -f tmp/test-cursor.db*' EXIT
$app ctl idle "open:Designobo app — frames" fit tool:hand idle >/dev/null
said=$(build/cursor-drag "$pid" 3)
$app ctl quit >/dev/null 2>&1 || true

echo "$said"
if [[ $(grep -c ', 0 not$' <<<"$said") == 2 ]]; then
	echo "ok   the cursor is the closed hand while dragging the canvas, the open hand after"
else
	echo "FAIL the hand tool's cursor showed something else"
	exit 1
fi
