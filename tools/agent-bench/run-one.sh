#!/bin/bash
set -uo pipefail

variant=$1
task=$2
rep=$3
out=$4
model=${BENCH_MODEL:-haiku}

here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../.." && pwd)
bin="$root/build/agent-bench/$variant/designobo"
dir="$out/$variant/$task/$rep"
fixture=$(head -1 "$here/tasks/$task.txt")
prompt=$(tail -n +2 "$here/tasks/$task.txt")

rm -rf "$dir"
mkdir -p "$dir/bin" "$dir/work" "$dir/shots"
cp "$out/fixtures/$fixture.db" "$dir/canvas.db"

cat >"$dir/bin/designobo" <<WRAP
#!/bin/bash
export DESIGNOBO_DB="$dir/canvas.db"
"$bin" "\$@" >"$dir/.out" 2>"$dir/.err"
code=\$?
cat "$dir/.out"
cat "$dir/.err" >&2
{
	printf '%s\t' "\$code"
	printf '%q ' "\$@"
	printf '\n'
	[ "\$code" = 0 ] || sed 's/^/\t! /' "$dir/.err"
} >>"$dir/calls.log"
exit \$code
WRAP
chmod +x "$dir/bin/designobo"
: >"$dir/calls.log"

sed "s|{{designobo}}|$dir/bin/designobo|g" "$root/assets/skill/SKILL.md" >"$dir/skill.md"

start=$(date +%s)
(
	cd "$dir/work" &&
		PATH="$dir/bin:$PATH" DESIGNOBO_DB="$dir/canvas.db" perl -e 'alarm shift; exec @ARGV' "${BENCH_TIMEOUT:-900}" \
			sandbox-exec -f "$here/sandbox.sb" -D HOME="$HOME" -D RUN="$dir" \
			claude -p "$prompt" --model "$model" \
			--setting-sources project --disable-slash-commands --strict-mcp-config --no-session-persistence \
			--append-system-prompt-file "$dir/skill.md" \
			--allowedTools Bash Read Write Edit \
			--max-budget-usd "${BENCH_BUDGET:-2}" \
			--output-format stream-json --verbose </dev/null >"$dir/transcript.jsonl" 2>"$dir/stderr.txt"
)
echo $(($(date +%s) - start)) >"$dir/seconds"

for id in $(sqlite3 "$dir/canvas.db" "select id from frames where kind in ('design', '')"); do
	DESIGNOBO_DB="$dir/canvas.db" "$bin" screenshot "$id" -o "$dir/shots/$id.png" >/dev/null 2>&1
done
rm -f "$dir/.out" "$dir/.err"
echo "done $variant $task $rep"
