use ../lib.nu *

# Deleting a component in the app detaches it where it's placed; undo puts it all back.
start
let page = project Fz
let chip = frame $page Chip 200 60
cli write $chip '<p data-prop="label" style="margin:0;font:14px Inter">CHIP</p>'
let user = frame $page User 400 200
cli write $user '<div style="padding:12px"><Chip label="FIRST"/><Chip/></div>'
open-project Fz
steps $"select:($chip)-0" wait:200 key:delete wait:300 idle
expect-not (cli ls Fz) '"Chip"' "the component wasn't deleted"
let html = cli html $user
expect-not $html "<Chip" "a deleted component is still placed"
expect $html FIRST "the instance's text was lost"
expect (steps layers) FIRST "the frame that placed the component stopped drawing it"

steps key:cmd+z wait:300 idle
expect (cli ls Fz) Chip "undo didn't bring the component back"
expect (cli html $user) "<Chip" "undo didn't put the instances back"
