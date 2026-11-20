#!/bin/sh
set -eu

support="$HOME/Library/Application Support"
data="$support/Designobo"
parked="$support/Designobo.parked"

[ -e "$parked" ] || {
	echo "no parked main database at $parked" >&2
	exit 1
}

osascript -e 'quit app "Designobo"' 2>/dev/null || true
while pgrep -fq "Designobo.app/Contents/MacOS/designobo"; do sleep 0.2; done

if [ -e "$data" ]; then
	mv "$data" "$HOME/.Trash/Designobo database $(date +%Y-%m-%d\ %H.%M.%S)"
fi
mv "$parked" "$data"

echo "restored the main database"
echo "run designobo setup if your agents lost the Designobo skill"
