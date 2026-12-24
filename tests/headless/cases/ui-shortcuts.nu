# Shortcuts are changed in Settings: recorded, taken from another command, removed and reset.
use ../lib.nu *

def saved [] { open (db) | query db "SELECT value FROM prefs WHERE key = 'shortcuts'" | get value.0? | default "" }
def record [name: string, ...keys: string] {
    steps key:cmd+/ wait:200 $"click:@Record the shortcut of ($name)" wait:200 ...$keys wait:100
}

# A shortcut from before: Duplicate has ⌘P, and Focus took Hand's H.
fixture shortcuts {
    project Garden | ignore
    open (db) | query db "INSERT INTO prefs (key, value) VALUES ('shortcuts', 'Duplicate=cmd+p\nFocus=h\nGone=cmd+j\n')"
}
start shortcuts
open-project Garden

expect (steps key:h wait:100 status) "tool Move" "a default gives way to a saved shortcut"
steps key:h wait:100 | ignore
let found = steps key:cmd+/ wait:200 "type:cmd+p" wait:100 snapshot
expect $found "the shortcut of Duplicate" "typing keys finds what they run"
expect $found "Reset to ⌘D" "saved from before"
expect-not $found "Search frames" "and nothing else"
steps "click:@Close" wait:200 | ignore

# It saves on its own, and the old keys stop working.
record "Search projects, pages and notes" key:cmd+j wait:1800 | ignore
expect (saved) "Search=cmd+j" "a recorded shortcut saves after a moment"
steps "click:@Close" wait:200 | ignore
expect-not (steps key:cmd+k wait:200 snapshot) 'option "' "the old shortcut does nothing"
expect (steps key:cmd+j wait:200 snapshot) 'option "New project"' "the new one works"
expect-not (steps key:cmd+j wait:200 snapshot) 'option "' "and closes it again"

# One that another command has moves only with Replace.
let taken = record "Search frames" key:cmd+j wait:1800 snapshot
expect $taken "“Search projects, pages and notes” has it" "the recorder says who has it"
expect-not (saved) "Search_Frames" "and waits"
steps "click:@button:Replace" wait:200 | ignore
expect (saved) "Search_Frames=cmd+j" "Replace takes it"
expect (saved | lines | where $it =~ "^Search=" | to text) "Search=\n" "from the other command"
steps "click:@Close" wait:200 | ignore

# What can't be used isn't saved.
expect (record "Search frames" key:cmd+z key:enter snapshot) "“Undo” always has it" "undo can't be taken"
expect (steps key:p wait:100 snapshot) "Add ⌘ or ⌃ to it" "nor can a letter alone, away from the canvas"
expect (steps key:cmd+w wait:100 snapshot) "“Close” always has it" "⌘W doesn't close Settings here"
steps key:esc wait:200 | ignore
expect (steps snapshot) "Search shortcuts" "Esc closes only the recorder"
expect (saved) "Search_Frames=cmd+j" "and changes nothing"

# Removing, and going back.
steps "click:@Record the shortcut of Search frames" wait:200 key:backspace wait:200 | ignore
expect (saved | lines | where $it =~ "^Search_Frames=" | to text) "Search_Frames=\n" "Delete removes it"
steps "click:@button:Reset to ⌘K" wait:200 | ignore
expect-not (saved) "Search=" "a reset one isn't kept"
steps "click:@button:Reset all" wait:200 | ignore
expect (saved | str length | into string) "0" "Reset all forgets them all"
expect-not (steps snapshot) "Reset" "with nothing left to reset"
steps key:esc wait:300 | ignore
expect (steps key:cmd+f wait:200 snapshot) "Palette" "the defaults work again"
steps key:esc wait:200 | ignore

# Resetting one whose default another command took asks first.
steps key:cmd+/ wait:200 "type:duplicate" wait:200 "click:@Record the shortcut of Duplicate" wait:200 key:cmd+k wait:100 "click:@button:Replace" wait:200 | ignore
steps "click:@Close" wait:200 | ignore
let asked = steps key:cmd+/ wait:200 "type:search projects" wait:200 "click:@button:Reset to ⌘K" wait:1800 snapshot
expect $asked "“Duplicate” has it" "Reset says who has the default"
expect (saved) "Duplicate=cmd+k" "and waits"
steps key:esc wait:200 | ignore
expect (saved) "Duplicate=cmd+k" "Esc leaves it there"
steps "click:@button:Reset to ⌘K" wait:200 "click:@button:Replace" wait:200 | ignore
expect (saved) "Duplicate=\n" "Replace takes it back"
expect-not (saved) "Search=" "and Search has its default"
steps "click:@button:Reset all" wait:200 "click:@Close" wait:200 | ignore

# Zoom to fit has two defaults, here with a command each: it asks about both before changing any.
steps key:cmd+/ wait:200 "type:zoom to" wait:200 "click:@Record the shortcut of Zoom to selection" wait:200 key:shift+1 wait:100 "click:@button:Replace" wait:200 | ignore
steps "click:@Record the shortcut of Zoom to 100%" wait:200 key:cmd+0 wait:100 "click:@button:Replace" wait:200 | ignore
let both_taken = saved
expect (steps "click:@button:Reset to ⇧1" wait:200 snapshot) "“Zoom to selection” has it" "it asks about the first"
expect (steps "click:@button:Replace" wait:200 snapshot) "“Zoom to 100%” has it" "then about the second"
expect (saved) $both_taken "with nothing changed yet"
steps "click:@button:Replace" wait:200 | ignore
expect-not (saved) "Zoom_Fit" "then it has both again"
expect (saved) "Zoom_Selection=\nZoom_100=\n" "and the others neither"
steps "click:@button:Reset all" wait:200 "click:@Close" wait:200 | ignore
