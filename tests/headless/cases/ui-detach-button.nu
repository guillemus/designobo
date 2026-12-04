use ../lib.nu *

start
let page = project Fz
let chip = frame $page Chip 200 60
cli write $chip '<p data-prop="label" style="margin:0;font:14px Inter">CHIP</p>'
let user = frame $page User 400 200
cli write $user '<Chip label="MINE"/>'
open-project Fz
steps $"select:($user)-1" wait:300 click:@Detach wait:300 idle
let html = cli html $user
expect-not $html "<Chip" "the Detach button left the instance"
expect $html MINE "detaching lost the instance's text"
steps key:cmd+z wait:300 idle
expect (cli html $user) "<Chip" "undo didn't put the instance back"
