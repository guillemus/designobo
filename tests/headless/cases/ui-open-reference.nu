use ../lib.nu *

# A reference opens as a link: its project, its page, and its frame selected.
start
let page = project Linked
let project_id = sql "SELECT id FROM projects WHERE name = ?" Linked
let second = cli pages new ($project_id | into string) Second -describe x | id page
let card = frame $second Card
cli write $card '<div data-name="Box" style="width:40px;height:30px"></div>'
let elsewhere = project Elsewhere
let elsewhere_id = sql "SELECT id FROM projects WHERE name = ?" Elsewhere

def copied [reference: string] {
    steps $"link:($reference)" wait:400 idle key:cmd+c wait:200 idle
}

# ⌘C then copies what the link selected, on the page it opened.
copied $"designobo:($project_id):($second):($card)"
steps $"expect-clip:designobo:($project_id):($second):($card)"

copied $"designobo:($project_id):($page)"
steps $"expect-clip:designobo:($project_id):($page)"

# The frame's page wins over an old one, and a layer opens its frame.
copied $"designobo:($project_id):($page):($card)-1"
steps $"expect-clip:designobo:($project_id):($second):($card)"

# The wrong project opens nothing.
copied $"designobo:($elsewhere_id):($elsewhere):($card)"
steps $"expect-clip:designobo:($project_id):($second):($card)"

copied $"designobo://projects/($project_id)?frames=($card)"
steps $"expect-clip:designobo:($project_id):($second):($card)"
