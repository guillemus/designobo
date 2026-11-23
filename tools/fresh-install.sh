#!/bin/sh
set -eu

support="$HOME/Library/Application Support"
data="$support/Designobo"
parked="$support/Designobo.parked"

osascript -e 'quit app "Designobo"' 2>/dev/null || true
while pgrep -fq "Designobo.app/Contents/MacOS/designobo"; do sleep 0.2; done

rm -rf /Applications/Designobo.app "$HOME/Applications/Designobo.app"
[ ! -L "$HOME/.local/bin/designobo" ] || rm "$HOME/.local/bin/designobo"

if [ -e "$data" ]; then
	if [ -e "$parked" ]; then
		mv "$data" "$HOME/.Trash/Designobo database $(date +%Y-%m-%d\ %H.%M.%S)"
		echo "moved the last fresh install's database to the Trash"
	else
		mv "$data" "$parked"
		echo "parked the main database at $parked"
	fi
fi

for dir in .claude/skills .codeium/windsurf/skills .gemini/config/skills .config/agents/skills .config/goose/skills .kiro/skills; do
	[ ! -L "$HOME/$dir/designobo" ] || rm "$HOME/$dir/designobo"
done
skill="$HOME/.agents/skills/designobo"
if grep -qs "Installed by Designobo" "$skill/SKILL.md"; then
	rm -rf "$skill"
fi

tccutil reset All com.designobo.desktop >/dev/null 2>&1 || true

curl -fsSL https://native.designobo.com/install.sh | env -u DESIGNOBO_DB sh
