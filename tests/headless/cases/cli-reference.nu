use ../lib.nu *

# Commands take a copied reference, designobo:PROJECT:PAGE:FRAME, wherever they take an id.
start
let page = project Ref
let card = frame $page Card
let other = frame $page Other
cli write $card '<div data-name="Box" style="width:40px;height:30px"><p data-name="Label">Hi</p></div>'
let project_id = sql "SELECT id FROM projects WHERE name = ?" Ref
let on_page = $"designobo:($project_id):($page)"

expect (cli $"designobo:($project_id)") "frames  description" "a project's reference should list its pages"
expect (cli $on_page) $"frame ($card) " "a page's reference should list its frames"
expect (cli $"designobo::($page)") $"frame ($card) " "a reference without its project should work"
expect (cli $"($on_page):($card),($other)") "Other" "a reference to two frames should show both"
let layer = cli $"designobo:::($card)-1"
expect $layer "Label" "a layer's reference should show what's in it"
expect-not $layer "Card" "a layer's reference shouldn't show the whole frame"

expect (cli ls $on_page) $"frame ($card) "
expect (cli html $"($on_page):($card)-1") "Hi"
cli text $"($on_page):($card)-2" $"($on_page):($card)-2" "designobo:7"
expect (cli html $card) "designobo:7" "text that looks like a reference should be written as it is"
cli styles $"($on_page):($card)" $"($on_page):($card)-1" "width: 77px"
expect (cli html $card) "77px"

expect (cli new-frame $"($on_page):($card)" Third -below $"($on_page):($card)") "frame " "new-frame should take the page of a frame's reference"

# About the page, not its project.
cli describe $on_page "The cards."
if (sql "SELECT description FROM pages WHERE id = ?" $page) != "The cards." { fail "describe didn't describe the page" }
if (sql "SELECT description FROM projects WHERE id = ?" $project_id) != "" { fail "describe changed the project" }

expect (cli note $"designobo:($project_id)" hello) "names no page"
expect (cli delete $on_page) "names no frame"
expect (cli tree $"($on_page):999999") "999999"
expect (cli "designobo:nope") "unknown command"

# A layer's picture is cropped to it, at 2 px per point.
let pictured = frame $page Pictured
cli write $pictured '<div style="height:50px"></div><div style="width:120px;height:60px;background:#ff00ff"></div>'
let png = $"(out)/layer.png"
cli screenshot $"($on_page):($pictured)-2" -o $png
if (^magick identify -format '%wx%h' $png) != "240x120" { fail "a layer's picture isn't the layer's size" }
if (magenta $png) != (240 * 120) { fail "a layer's picture shows something else" }
expect (cli screenshot $"($pictured)-99") "has no layer"
expect (cli screenshot $"($pictured)-2" -crop 0,0,9,9) "-crop is in the frame's px"

expect (cli write $"($on_page):($pictured)-2" "<p>no</p>") $"-into ($pictured)-2" "write on a layer should say how to"
expect-not (cli html $pictured) "no</p>" "write on a layer wrote anyway"

# A reference that names the wrong project, as from another database, is refused.
let elsewhere = project Elsewhere
let elsewhere_id = sql "SELECT id FROM projects WHERE name = ?" Elsewhere
let wrong = $"designobo:($elsewhere_id):($elsewhere):($card)"
let refusal = $"frame ($card) is in project ($project_id), not ($elsewhere_id)"
expect (cli $wrong) $refusal
expect (cli tree $wrong) $refusal
expect (cli delete $wrong) $refusal
expect (cli ls $"designobo:($elsewhere_id):($page)") $"page ($page) is in project ($project_id), not ($elsewhere_id)"
expect (cli html $card) "designobo:7" "delete took a frame from another project"

# A frame that moved is on its new page, whatever page its reference says.
let second = cli pages new ($project_id | into string) Second -describe x | id page
cli move $card -page $second
let beside = cli new-frame $"($on_page):($card)" Beside -below $"($on_page):($card)" | id frame
if (sql "SELECT page FROM frames WHERE id = ?" $beside) != ($second | into int) { fail "new-frame used the page the frame moved from" }

cli delete $"($on_page):($card),($other)"
if (sql "SELECT count(*) FROM frames WHERE id IN (?, ?)" $card $other) != 0 { fail "delete left a frame" }
