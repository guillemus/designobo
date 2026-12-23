# ⌘K finds projects and pages, never frames, and starts with the pages last opened.
use ../lib.nu *

def expect-at [state: string, project: string, page: string, what: string] {
    expect $state $'at project "($project)", page "($page)"' $what
}

start
let garden = project Garden
let library = project Library
cli pages new Library "Reading room" -describe "x" | ignore
cli new-frame $garden Zebra -w 400 -h 300 | ignore

open-project Garden
expect-at (steps key:cmd+k "type:library reading" key:enter idle status) Library "Reading room" "a word of the project and one of the page"
expect-at (steps key:cmd+k key:enter idle status) Garden "Page 1" "nothing typed: Enter goes back to the last page"
expect-at (steps key:cmd+k key:enter idle status) Library "Reading room" "and back again"
expect-at (steps key:cmd+k type:garden key:enter idle status) Garden "Page 1" "a project by its name"

let found = steps key:cmd+k type:zebra wait:100 snapshot
expect $found "Nothing matches." "a frame's name finds nothing"
steps key:esc | ignore

# ⌘F finds the open page's frames, by name or by their section's.
let barn = cli new-frame $garden Barn -x 3000 -w 400 -h 300 | id frame
let note = cli note $garden "Barn door" | id frame
cli new-section $garden Animals $barn | ignore
cli new-frame $library "Barn owl" -w 400 -h 300 | ignore
steps wait:500 idle | ignore

let found = steps key:cmd+f type:barn wait:100 snapshot
expect $found '"Barn"' "⌘F lists a frame of the page"
expect-not $found "Barn owl" "but not another page's"
expect-not $found "Barn door" "nor notes"
expect (steps key:enter wait:500 idle status) $"selection: ($barn)-0" "Enter selects the frame"

steps key:esc "key:cmd+f" type:animals key:enter wait:500 idle | ignore
expect (steps status) $"selection: ($barn)-0" "a section's name finds its frames"

# The two shortcuts go from one to the other, and each closes its own.
expect-not (steps key:cmd+k key:cmd+f wait:100 snapshot) '"New project"' "⌘F in ⌘K leaves only frames"
expect (steps type:zebra key:cmd+k wait:100 snapshot) 'option "New project"' "⌘K in ⌘F goes back, with nothing typed"
expect-not (steps key:cmd+k wait:100 snapshot) 'option "' "⌘K again closes it"
expect (steps key:cmd+k "type:search frames" key:enter wait:200 snapshot) 'option "Zebra"' "⌘K has it as a command"
expect-not (steps key:cmd+f wait:100 snapshot) 'option "' "⌘F again closes it"

steps home idle | ignore
expect-not (steps key:cmd+f wait:100 snapshot) 'option "' "on the dashboard ⌘F does nothing"
expect (steps key:cmd+k key:cmd+f wait:100 snapshot) 'option "Library"' "nor in its ⌘K"
steps key:esc | ignore
