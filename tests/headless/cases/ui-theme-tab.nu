# The Theme tab edits a theme in place: the canvas shows a change at once, and only Save writes it.
use ../lib.nu *

def purple [name: string] {
    let file = $"(out)/($name).png"
    steps idle $"shot:($file)" | ignore
    count-px $file [120 54 233] [128 62 241] --per 1000
}

def pick [name: string, hex: string] {
    steps $"click:@Change ($name)" click:@Hex key:cmd+a $"type:($hex)" key:enter idle | ignore
}

def rev [] { sql "SELECT rev FROM themes WHERE name = 'Acme'" }

start
let page = project Themed
let id = frame $page Card 600 400
let other = frame $page Other 300 200
cli theme new Acme | ignore
cli theme use Themed Acme | ignore
cli write $id '<div style="width:600px;height:400px;background:var(--primary)"></div>' | ignore
cli write $other '<div style="width:300px;height:200px;background:var(--accent)"></div>' | ignore
open-project Themed
steps click:@tab:Theme idle "see:!@button:Save" | ignore
let saved_rev = rev

# Shown at once, not written yet, not even in the views kept for the next time.
pick primary 7C3AED
steps "see:@1 change" see:@button:Save | ignore
if (purple changed) < 5 { fail "the canvas didn't show the new color before saving" }
if (rev) != $saved_rev { fail "a change was written before Save" }
expect-not (cli theme show Acme) "7c3aed" "the theme changed before Save"

# It lasts while another project is open.
steps home idle open:Themed idle click:@tab:Theme "see:@1 change" | ignore
if (purple reopened) < 5 { fail "the unsaved color was gone after leaving the project" }

# An agent's change to the theme lands under it.
cli theme set Acme accent "#ff00ff" | ignore
steps wait:600 idle "see:@1 change" | ignore
if (purple agent) < 5 { fail "an agent's change to the theme took the unsaved color away" }
if (magenta $"(out)/agent.png") == 0 { fail "an agent's change to the theme isn't on the canvas" }

steps click:@button:Discard idle "see:!@button:Save" | ignore
if (purple discarded) > 0 { fail "Discard left the new color on the canvas" }

# Going back to the saved value by hand is no change.
pick secondary 7C3AED
steps "see:@1 change" | ignore
steps click:@Hex key:cmd+a type:F5F5F5 key:enter idle "see:!@button:Save" key:esc | ignore

pick primary 7C3AED
steps click:@button:Save idle "see:!@button:Save" | ignore
expect (cli theme show Acme) "--primary: #7c3aed" "Save didn't write the color"
if (purple saved) < 5 { fail "the canvas lost the color after saving" }

# Dark values are their own.
steps click:@radio:Dark idle | ignore
pick primary 00FF00
steps click:@button:Save idle click:@radio:Light idle | ignore
expect (cli theme show Acme) "--primary: #7c3aed" "a dark color replaced the light one"
expect (cli theme show Acme) "--primary: #00ff00" "Save didn't write the dark color"

# Sliders and guidelines.
steps "wheel:1300,600|-1500" idle "click:@Change radius" "click:@field:Radius" key:cmd+a type:20 key:enter idle "see:@1 change" | ignore
steps "click:@Guidelines for agents" key:cmd+a "type:Be brief." wait:200 "see:@2 changes" click:@button:Save idle | ignore
expect (cli theme show Acme) "--radius: 20px" "Save didn't write the radius"
expect (cli theme show Acme) "Be brief." "Save didn't write the guidelines"

# Save lets go of the field, so the next keys aren't typed into it.
expect-not (steps snapshot) "(typing)" "the guidelines still had the caret after Save"

# Another theme waits for an answer about the changes.
steps "wheel:1300,600|3000" idle | ignore
pick primary 112244
steps "click:@Choose theme" "click:@menuitem:New theme" click:@button:Cancel idle "see:@1 change" | ignore
steps "click:@Choose theme" "click:@menuitem:New theme" key:enter idle "see:@Theme name" | ignore
expect (cli theme show Acme) "--primary: #112244" "Save in the dialog didn't write the color"

# The new theme is the project's already, its name selected.
steps type:Brand key:enter idle "see:!@Theme name" | ignore
expect (cli theme) Brand "typing didn't name the new theme"
if (sql "SELECT count(*) FROM projects p JOIN themes t ON t.id = p.theme WHERE t.name = 'Brand'") != 1 {
    fail "the project doesn't use its new theme"
}
steps "click:@Choose theme" "click:@menuitem:Rename Brand" type:Acme key:enter idle | ignore
if (sql "SELECT count(*) FROM themes WHERE name = 'Acme'") != 1 { fail "two themes got the same name" }
