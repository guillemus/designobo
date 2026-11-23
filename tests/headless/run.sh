#!/usr/bin/env bash
set -uo pipefail
cd "$(dirname "$0")/../.."

export HEADLESS_ROOT=${HEADLESS_ROOT:-build/test/headless}
root=$HEADLESS_ROOT
port=${HEADLESS_PORT:-47600}
jobs=${HEADLESS_JOBS:-8}
mkdir -p "$root" tmp

if [[ ! -x build/designobo || -n $(find src -newer build/designobo -name '*.odin' | head -1) ]]; then
	mise run build >/dev/null || exit 1
fi

base=$root/base.db
rm -f "$base" "$base"-wal "$base"-shm "$base".views*
DESIGNOBO_DB=$PWD/$base ./build/designobo seed >/dev/null || exit 1
sqlite3 "$base" 'PRAGMA wal_checkpoint(TRUNCATE)' >/dev/null

cases=()
for file in tests/headless/cases/*.sh; do
	name=$(basename "$file" .sh)
	if [[ $# == 0 ]]; then
		cases+=("$file")
		continue
	fi
	for prefix in "$@"; do
		if [[ $name == "$prefix"* ]]; then
			cases+=("$file")
			break
		fi
	done
done

if [[ ${#cases[@]} == 0 ]]; then
	echo "no cases match $*"
	exit 2
fi

started=$(date +%s)
listed=()
for i in "${!cases[@]}"; do listed+=("${cases[$i]}" $((port + i))); done
rm -rf "$root/results"
printf '%s\n' "${listed[@]}" | xargs -n2 -P "$jobs" bash tests/headless/case.sh >/dev/null
: >"$root/results.txt"
for file in "${cases[@]}"; do
	name=$(basename "$file" .sh)
	result=$root/results/$name
	if [[ ${HEADLESS_RECORD:-0} == 1 ]]; then result=$root/$name/video/result; fi
	if [[ -f $result ]]; then
		cat "$result" >>"$root/results.txt"
	else
		printf 'FAIL %s\n       the case stopped before its checks: %s\n' "$name" "$root/$name/steps.log" >>"$root/results.txt"
	fi
done
cat "$root/results.txt"

failed=$(grep -c '^FAIL' "$root/results.txt")
echo "$((${#cases[@]} - failed)) passed, $failed failed in $(($(date +%s) - started))s"

if [[ $failed -gt 0 && ${HEADLESS_VIDEO:-1} == 1 ]]; then
	listed=()
	i=0
	for name in $(awk '/^FAIL/ {print $2}' "$root/results.txt"); do
		listed+=("tests/headless/cases/$name.sh" $((port + 500 + i)))
		i=$((i + 1))
	done
	printf '%s\n' "${listed[@]}" | HEADLESS_RECORD=1 xargs -n2 -P "$jobs" bash tests/headless/case.sh >/dev/null
	for name in $(awk '/^FAIL/ {print $2}' "$root/results.txt"); do
		video=$root/$name/video/video.mp4
		if [[ -f $video ]]; then echo "video $video"; fi
	done
fi

[[ $failed == 0 ]]
