use ../lib.nu *

start
project Fuzz
let comps = cli pages new Fuzz Comps -describe "Comps." | id page
let users = cli pages new Fuzz Users -describe "Users." | id page
let chip = frame $comps Chip 200 60
cli write $chip '<div data-name="ChipBox" style="padding:12px;background:#fc0"><p style="margin:0;font:14px Inter,sans-serif">CHIP</p></div>'
let user = frame $users Use 600 300
cli write $user '<div style="padding:12px"><Chip/><Chip/></div>'
open-project Fuzz
steps page:Users fit page:Comps hover:@Comps "click:@Options Comps" wait:200 "click:@menuitem:Delete page" wait:300 "click:@button:Delete page" wait:300 idle
steps page:Users fit idle
let layers = steps layers
if (sql "SELECT count(*) FROM pages WHERE name = 'Comps'") != 0 { fail "the Comps page wasn't deleted" }
expect $layers CHIP "a frame placing a component from a deleted page stopped drawing it"
expect-not (cli html $user) "<Chip" "a frame still places a component from a deleted page"
