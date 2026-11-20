#!/bin/sh
set -eu

support="$HOME/Library/Application Support"
library="$support/Designobo"
parked="$support/Designobo.real"

osascript -e 'quit app "Designobo"' 2>/dev/null || true
while pgrep -fq "Designobo.app/Contents/MacOS/designobo"; do sleep 0.2; done

rm -rf /Applications/Designobo.app "$HOME/Applications/Designobo.app"
[ ! -L "$HOME/.local/bin/designobo" ] || rm "$HOME/.local/bin/designobo"

if [ -e "$library" ]; then
	if [ -e "$parked" ]; then
		mv "$library" "$HOME/.Trash/Designobo library $(date +%Y-%m-%d\ %H.%M.%S)"
		echo "moved the last fresh install's library to the Trash"
	else
		mv "$library" "$parked"
		echo "parked your library at $parked"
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

curl -fsSL https://designobo.com/install.sh | sh
