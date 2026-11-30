#!/usr/bin/env nu
use lib.nu trash-name

const skill_dirs = [
    .claude/skills
    .codeium/windsurf/skills
    .gemini/config/skills
    .config/agents/skills
    .config/goose/skills
    .kiro/skills
]

let support = $"($env.HOME)/Library/Application Support"
let data = $"($support)/Designobo"
let parked = $"($support)/Designobo.parked"

^osascript -e 'quit app "Designobo"' | complete | ignore
while (^pgrep -fq "Designobo.app/Contents/MacOS/designobo" | complete).exit_code == 0 { sleep 200ms }

rm -rf /Applications/Designobo.app $"($env.HOME)/Applications/Designobo.app"
let bin = $"($env.HOME)/.local/bin/designobo"
if ($bin | path type) == symlink { rm $bin }

if ($data | path exists) {
    if ($parked | path exists) {
        let trashed = trash-name 'Designobo database'
        mv $data $"($env.HOME)/.Trash/($trashed)"
        print "moved the last fresh install's database to the Trash"
    } else {
        mv $data $parked
        print $"parked the main database at ($parked)"
    }
}

for dir in $skill_dirs {
    let link = $"($env.HOME)/($dir)/designobo"
    if ($link | path type) == symlink { rm $link }
}

let skill = $"($env.HOME)/.agents/skills/designobo"
let ours = try { open --raw $"($skill)/SKILL.md" | str contains "Installed by Designobo" } catch { false }
if $ours { rm -rf $skill }

^tccutil reset All com.designobo.desktop | complete | ignore

do {
    hide-env -i DESIGNOBO_DB
    http get https://native.designobo.com/install.sh | ^sh
}
