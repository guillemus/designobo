#!/bin/bash
set -euo pipefail

ref=$1
name=${2:-$1}
root=$(cd "$(dirname "$0")/../.." && pwd)
out="$root/build/agent-bench/$name"
tree=$(mktemp -d "${TMPDIR:-/tmp}/designobo-agent-bench-tree.XXXX")

trap 'git -C "$root" worktree remove --force "$tree" >/dev/null 2>&1 || rm -rf "$tree"' EXIT

if [ -d "$ref" ]; then
	rsync -a --exclude build --exclude .git "$ref/" "$tree/"
	git -C "$ref" diff HEAD >"$out.diff" 2>/dev/null || true
else
	git -C "$root" worktree add --detach --force "$tree" "$ref" >/dev/null
fi
mkdir -p "$tree/build" "$out"
ln -s "$root/build/lib" "$tree/build/lib"

odin build "$tree/src" -out:"$out/designobo" -o:none \
	"-extra-linker-flags:-L/opt/homebrew/opt/sdl3/lib -Wl,-rpath,/opt/homebrew/opt/sdl3/lib"

[ -d "$ref" ] && mv "$out.diff" "$out/diff" || git -C "$root" rev-parse "$ref" >"$out/ref"
echo "$out/designobo"
