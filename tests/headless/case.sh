#!/usr/bin/env bash
set -uo pipefail
cd "$(dirname "$0")/../.."

case_file=$1
port=$2
name=$(basename "$case_file" .sh)
root=${HEADLESS_ROOT:-build/test/headless}
out=$root/$name
base=$root/base.db
fixtures=$root/fixtures
db=$PWD/tmp/headless-$(basename "$root")-$name.db
mkdir -p "$out" "$fixtures" tmp
if [[ ${HEADLESS_RECORD:-0} == 1 ]]; then out=$out/video; fi
rm -rf "$out"
mkdir -p "$out"

source tests/headless/lib.sh
source "$case_file"
finish

rm -f "$db" "$db"-wal "$db"-shm "$db".views*
result=$root/results/$name
if [[ ${HEADLESS_RECORD:-0} == 1 ]]; then result=$out/result; fi
mkdir -p "$(dirname "$result")"
if [[ ! -s $out/failures ]]; then
	echo "ok   $name" | tee "$result"
	exit 0
fi

{
	echo "FAIL $name"
	sed 's/^/       /' "$out/failures"
} | tee "$result"
exit 1
