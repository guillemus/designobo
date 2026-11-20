#!/bin/sh
set -eu

support="$HOME/Library/Application Support"
library="$support/Designobo"
parked="$support/Designobo.real"

[ -e "$parked" ] || {
	echo "no parked library at $parked" >&2
	exit 1
}

osascript -e 'quit app "Designobo"' 2>/dev/null || true
while pgrep -fq "Designobo.app/Contents/MacOS/designobo"; do sleep 0.2; done

if [ -e "$library" ]; then
	mv "$library" "$HOME/.Trash/Designobo library $(date +%Y-%m-%d\ %H.%M.%S)"
fi
mv "$parked" "$library"

echo "restored your library"
echo "run designobo setup if your agents lost the Designobo skill"
