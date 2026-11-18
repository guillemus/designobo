#!/bin/sh
# `mise run dev`: opens the dev app, closing one already open, and rebuilds and reopens it
# whenever the app quits with ⌘R (exit code 75, RESTART_EXIT in src/main.odin).
cd "$(dirname "$0")/.."
pidfile=build/dev.pid
bin=${DEV_BIN:-./build/designobo-dev}
task=${DEV_BUILD:-build-dev}

old=$(cat "$pidfile" 2>/dev/null)
if [ -n "$old" ] && kill "$old" 2>/dev/null; then
	while kill -0 "$old" 2>/dev/null; do sleep 0.1; done
fi

stop() {
	[ -n "$app" ] && kill "$app" 2>/dev/null
	exit 130
}
trap stop INT TERM

export DESIGNOBO_DB=build/dev.db DESIGNOBO_DEV=1
[ -f "$DESIGNOBO_DB" ] || "$bin" seed >/dev/null || exit 1
while :; do
	"$bin" &
	app=$!
	echo "$app" >"$pidfile"
	wait "$app"
	code=$?
	[ "$code" -eq 75 ] || break
	echo "designobo: rebuilding"
	mise run "$task" || break
done
[ "$(cat "$pidfile" 2>/dev/null)" = "$app" ] && rm -f "$pidfile"
exit "$code"
