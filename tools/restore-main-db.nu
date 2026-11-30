#!/usr/bin/env nu
use lib.nu trash-name

let support = $"($env.HOME)/Library/Application Support"
let data = $"($support)/Designobo"
let parked = $"($support)/Designobo.parked"

if not ($parked | path exists) {
    print -e $"no parked main database at ($parked)"
    exit 1
}

^osascript -e 'quit app "Designobo"' | complete | ignore
while (^pgrep -fq "Designobo.app/Contents/MacOS/designobo" | complete).exit_code == 0 { sleep 200ms }

if ($data | path exists) {
    let trashed = trash-name 'Designobo database'
    mv $data $"($env.HOME)/.Trash/($trashed)"
}
mv $parked $data

print "restored the main database"
print "run designobo setup if your agents lost the Designobo skill"
