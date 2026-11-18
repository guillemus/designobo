#!/usr/bin/env bash
# The agent's HTML is a frame's source: kept as written with only ids added, and rejected when
# the canvas can't draw it as written. CLI only, a few seconds.
set -euo pipefail
cd "$(dirname "$0")/.."

out=build/test/source
rm -rf "$out"
mkdir -p "$out"
export DESIGNOBO_DB=$out/library.db DESIGNOBO_FONTS=offline
cli=${DESIGNOBO_BIN:-./build/designobo}
$cli seed >/dev/null

fails=0
check() {
	if [ "$1" = "$2" ]; then echo "ok   $3"; else
		printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$3" "$2" "$1"
		fails=$((fails + 1))
	fi
}
has() { if grep -qF -- "$2" <<<"$1"; then echo "ok   $3"; else
	printf 'FAIL %s: no "%s" in\n%s\n' "$3" "$2" "$1"
	fails=$((fails + 1))
fi; }
noids() { sed 's/ id="[0-9]*-[0-9]*"//g; s/ data-text-id="[0-9]*-[0-9]*"//g'; }

fid=$($cli new-frame 6 "Source card" -w 360 -h 160 | awk '{print $2}')

card='<div data-name="Card" style="position: relative; height: 100%; padding: 24px; background: #ffffff; border: 1px solid #e5e5e5; border-radius: 12px">
  <p style="margin: 0; color: #111111; font: 600 20px/1.2 Inter, sans-serif">Card</p>
  <!-- a badge -->
  <span data-name="Badge" style="position: absolute; inset: 8px 8px auto auto; color: red">New</span>
</div>'

has "$($cli write "$fid" '<div style="color: var(--fg)">x</div>' 2>&1 || true)" "CSS variables aren't supported yet" "var() is rejected"
has "$($cli write "$fid" '<div style="color: var(--fg, #111)">x</div>' 2>&1 || true)" "CSS variables aren't supported yet" "var() with a fallback too"
has "$($cli write "$fid" '<div><span>x</div>' 2>&1 || true)" "line 1, col 13: </div> comes while <span>" "malformed HTML is rejected"
has "$($cli write "$fid" '<div style="float: left">x</div>' 2>&1 || true)" "floats are not supported" "unsupported CSS is rejected"
has "$($cli write "$fid" '<div style="display: flex">Hello <b>x</b></div>' 2>&1 || true)" "put it in its own element" "text beside elements is rejected"

$cli write "$fid" "$card" >/dev/null
check "$($cli html "$fid" -node "$fid-1" | noids)" "$card" "the frame keeps the agent's HTML as written"

$cli styles "$fid" "$fid-3" 'right: 9px' >/dev/null
check "$($cli html "$fid" -node "$fid-3" | noids)" '<span data-name="Badge" style="position: absolute; inset: 8px 8px auto auto; color: red; right: 9px">New</span>' "a style edit only sets that property"
$cli styles "$fid" "$fid-3" 'color:' >/dev/null
check "$($cli html "$fid" -node "$fid-3" | noids)" '<span data-name="Badge" style="position: absolute; inset: 8px 8px auto auto; right: 9px">New</span>' "and removes only what it removes"
$cli text "$fid" "$fid-2" 'Hello <b>there</b>' >/dev/null
check "$($cli html "$fid" -node "$fid-1" | noids | sed -n 3p)" '  <!-- a badge -->' "edits keep what's around them"

exit $fails
