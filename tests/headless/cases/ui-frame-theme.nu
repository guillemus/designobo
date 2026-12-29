# A selected frame's Design tab keeps only the per-frame Light/Dark mode switch (no duplicate theme
# picker or tab-bar theme label), and the title row has no kind label beside the name.
use ../lib.nu *

start
let page = project Themed
let id = frame $page Card 600 400
cli theme new Acme | ignore
cli theme use Themed Acme | ignore
cli write $id '<div style="width:600px;height:400px;background:var(--primary)"></div>' | ignore
open-project Themed

# Nothing selected: the tab bar does not repeat the theme name.
steps deselect idle expect-not:Acme | ignore

# Frame selected: no "Frame" kind label, no duplicate theme name/picker, and Mode toggles light/dark.
steps frame:Card idle expect-not:Frame expect-not:Acme "see:!@Choose theme" expect:Mode | ignore

steps click:@radio:Dark idle | ignore
expect (sql $"SELECT html FROM frames WHERE id = ($id)") 'data-mode="dark"' "Dark didn't set the frame's mode"

steps click:@radio:Light idle | ignore
expect-not (sql $"SELECT html FROM frames WHERE id = ($id)") 'data-mode="dark"' "Light didn't clear the frame's mode"
