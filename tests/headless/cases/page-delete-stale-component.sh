start
project Fuzz >/dev/null
comps=$(cli pages new Fuzz Comps | grep -o 'page [0-9]*' | cut -d' ' -f2)
users=$(cli pages new Fuzz Users | grep -o 'page [0-9]*' | cut -d' ' -f2)
chip=$(frame "$comps" Chip 200 60)
cli write "$chip" '<div data-name="ChipBox" style="padding:12px;background:#fc0"><p style="margin:0;font:14px Inter,sans-serif">CHIP</p></div>' >/dev/null
use=$(frame "$users" Use 600 300)
cli write "$use" '<div style="padding:12px"><Chip/><Chip/></div>' >/dev/null
open_project Fuzz
steps "page:Users" fit "page:Comps" "hover:@Comps" "click:@Options Comps" wait:200 "click:@Delete page" wait:300 idle
steps "page:Users" fit idle
layers=$(steps layers)
if [[ $(sqlite3 "$db" "SELECT count(*) FROM pages WHERE name = 'Comps'") != 0 ]]; then fail "the Comps page wasn't deleted"; fi
expect_not "$layers" "CHIP" "frames still draw a component from a page that was deleted"
