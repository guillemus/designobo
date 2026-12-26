use ../lib.nu *

# Renaming a component retags the frames that place it, read under the name their tags still say: a
# lowercase tag, or a name another component has, lost the instance or gave it to that other one.
start
let page = project Fuzz
let badge = frame $page Badge 200 60
let alpha = frame $page Alpha 200 60
let beta = frame $page Beta 200 60
let host = frame $page Host 400 300
cli write $badge '<div style="padding:4px;background:#fc0"><p style="margin:0">BADGE</p></div>' | ignore
cli write $alpha '<div style="padding:4px;background:#f00"><p style="margin:0">ALPHA</p></div>' | ignore
cli write $beta '<div style="padding:4px;background:#00f"><p style="margin:0">BETA</p></div>' | ignore
cli write $host '<div style="padding:12px"><badge/><Alpha/><Beta/></div>' | ignore
expect (cli html $host) $'<badge of="($badge)-0"' "a lowercase tag didn't place the component"

cli rename $badge $"($badge)-0" Pill | ignore
let html = cli html $host
expect $html $'<Pill of="($badge)-0"' "renaming a component placed by a lowercase tag didn't retag it"
expect-not (cli tree $host) missing "renaming a component placed by a lowercase tag lost its instance"

cli rename $alpha $"($alpha)-0" Beta | ignore
cli rename $alpha $"($alpha)-0" Alpha | ignore
let html = cli html $host
expect $html $'<Alpha of="($alpha)-0"' "renaming a component to another's name and back gave its instances to the other"
expect $html $'<Beta of="($beta)-0"' "renaming a component to another's name and back took that one's instances"

# In the app, on a page of their own.
let chip = frame $page Chip 200 60
let gamma = frame $page Gamma 200 60
let delta = frame $page Delta 200 60
cli write $chip '<div style="padding:4px;background:#0f0"><p style="margin:0">CHIP</p></div>' | ignore
cli write $gamma '<div style="padding:4px;background:#f0f"><p style="margin:0">GAMMA</p></div>' | ignore
cli write $delta '<div style="padding:4px;background:#0ff"><p style="margin:0">DELTA</p></div>' | ignore
let project_id = sql "SELECT project FROM pages WHERE id = ?" ($page | into int)
let other_page = cli pages new ($project_id | into string) Other -describe "The frames placing them." | id page
let other_host = frame $other_page "Other host" 400 300
cli write $other_host '<div style="padding:12px"><chip/><Gamma/><Delta/></div>' | ignore

open-project Fuzz
# An undo or redo puts back the frame placing them as it was stored, read again only when needed.
let rename = {|id: string, name: string| steps $"select:($id)-0" idle click:@Name key:cmd+a $"type:($name)" key:enter idle | ignore }
do $rename $chip Token
steps key:cmd+z idle | ignore
do $rename $chip Token
do $rename $gamma Delta
steps key:cmd+z idle key:cmd+shift+z idle | ignore
do $rename $gamma Gamma
let html = cli html $other_host
expect $html $'<Gamma of="($gamma)-0"' "renaming in the app to another's name and back gave its instances to the other"
expect $html $'<Delta of="($delta)-0"' "renaming in the app to another's name and back took that one's instances"
expect $html $'<Token of="($chip)-0"' "renaming in the app a component placed by a lowercase tag didn't retag it"
