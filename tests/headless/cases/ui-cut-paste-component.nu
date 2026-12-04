use ../lib.nu *

# Cutting a placed component leaves it until a paste, which moves it and keeps its id.
start
let page = project Fz
let other = cli pages new Fz Other -describe "Other." | id page
let chip = frame $page Chip 200 60
cli write $chip '<p style="margin:0;font:14px Inter">CHIP</p>'
let user = frame $page User 400 200
cli write $user '<Chip/>'
open-project Fz
steps $"select:($chip)-0" wait:200 key:cmd+x wait:300 idle
expect (sql "select count(*) from frames where id = ?" $chip) 1 "cutting a placed component deleted it"
steps page:Other wait:300 key:cmd+v wait:300 idle
expect (sql "select page from frames where id = ?" $chip) $other "pasting didn't move the component"
expect (cli html $user) "<Chip" "moving a component broke the frame that places it"

# Pasted into another project, after asking: it moves, and the frame that placed it gets its layers.
let away = project Away
open-project Fz
steps page:Other wait:300 $"select:($chip)-0" wait:200 key:cmd+x wait:300 idle
open-project Away
steps key:cmd+v wait:300 key:enter wait:300 idle
expect (sql "select page from frames where id = ?" $chip) $away "the component didn't move to the other project"
let html = cli html $user
expect-not $html "<Chip" "a frame still places a component moved to another project"
expect $html "CHIP" "the frame lost what the moved component drew"

# Copied into another project without its component: the copy gets its layers instead.
let tag = frame $page Tag 200 60
cli write $tag `<p style="margin:0;font:14px Inter">TAG</p>`
let tagged = frame $page Tagged 400 200
cli write $tagged `<Tag/>`
open-project Fz
steps "page:Page 1" wait:300 $"select:($tagged)-0" wait:200 key:cmd+c wait:200 idle
open-project Away
steps key:cmd+v wait:300 idle
let pasted = sql "select html from frames where page = ? and name = 'Tagged'" $away
expect-not $pasted "<Tag" "a copy into another project places a component that isn't there"
expect $pasted "TAG" "the copy lost what the component drew"
expect (cli html $tagged) "<Tag" "copying changed the original"
