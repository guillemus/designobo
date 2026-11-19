#!/bin/sh
cd "$(dirname "$0")/.."
root=$PWD/build/onboarding
pidfile=build/onboarding.pid

old=$(cat "$pidfile" 2>/dev/null)
if [ -n "$old" ]; then
	case $(ps -o comm= -p "$old" 2>/dev/null) in
	*designobo)
		kill "$old" 2>/dev/null
		while kill -0 "$old" 2>/dev/null; do sleep 0.1; done
		;;
	esac
fi

db=$PWD/tmp/onboarding.db
rm -rf "$root" "$db" "$db"-wal "$db"-shm "$db".views*
mkdir -p "$root" "$PWD/tmp"

stop() {
	[ -n "$app" ] && kill "$app" 2>/dev/null
	exit 130
}
trap stop INT TERM

HOME=$root DESIGNOBO_DB=$db ./build/designobo &
app=$!
echo "$app" >"$pidfile"
wait "$app"
code=$?
[ "$(cat "$pidfile" 2>/dev/null)" = "$app" ] && rm -f "$pidfile"
exit "$code"
