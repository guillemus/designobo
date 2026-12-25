use ../lib.nu *

# The checks that the app comes to rest must see one that doesn't, on the virtual clock too: the
# welcome screen moves for as long as it's open.
start
steps idle key:cmd+k "type:Welcome and setup" wait:150 key:enter wait:800
let still_busy = steps idle:5
expect $still_busy "still busy after 5 s" "idle didn't say that the welcome screen never settles"
if (settles) { fail "settles took the welcome screen for settled" }
let drawn = frames-over 500ms
if $drawn < 10 { fail $"frames-over counted ($drawn) frames of an endless animation" }

steps key:esc wait:800 idle
if not (settles) { fail "the app doesn't settle once the welcome screen is closed" }
