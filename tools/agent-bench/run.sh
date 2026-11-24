#!/bin/bash
set -euo pipefail

reps=5
jobs=8
tasks="reuse extract handoff team grow-messy change-everywhere new-variant flow"
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
out="${TMPDIR:-/tmp}/designobo-agent-bench/$(date +%Y%m%d-%H%M%S)"

while getopts "n:j:t:o:" opt; do
	case $opt in
	n) reps=$OPTARG ;;
	j) jobs=$OPTARG ;;
	t) tasks=$OPTARG ;;
	o) out=$OPTARG ;;
	*) exit 2 ;;
	esac
done
shift $((OPTIND - 1))
variants=${*:-base}

for variant in $variants; do
	[ -x "$root/build/agent-bench/$variant/designobo" ] || {
		echo "no build/agent-bench/$variant/designobo: run build.sh REF $variant" >&2
		exit 1
	}
done

first=${variants%% *}
"$here/fixtures.sh" "$root/build/agent-bench/$first/designobo" "$out/fixtures"

for variant in $variants; do
	for task in $tasks; do
		for rep in $(seq 1 "$reps"); do
			echo "$variant $task $rep $out"
		done
	done
done | xargs -P "$jobs" -L 1 "$here/run-one.sh"

python3 -I "$here/score.py" "$out"
