use ../lib.nu *

# Right click and "Copy reference" copy the page, a frame or a layer, with no keyboard.
start
let page = project Menu
let card = frame $page Card 400 300
cli write $card '<div data-name="Box" style="width:400px;height:300px;background:#c33"></div>'
let project_id = sql "SELECT id FROM projects WHERE name = ?" Menu
open-project Menu

def copy-at [point: string, shot: string] {
    steps $"rclick:($point)" wait:200 idle $"shot:(out)/($shot).png" "click:@Copy reference" wait:200 idle
}

let head = $"designobo project: ($project_id)\\npage: Page 1"

# The frame fills the middle of the canvas; 300,120 is bare background.
copy-at 840,450 frame
steps $"expect-clip:($head)\\nframe: Card\\nframe id: ($card)"

# A double click goes into the frame, and the menu then copies that layer.
steps dbl:840,450 wait:200 idle
copy-at 840,450 layer
steps $"expect-clip:($head)\\nframe: Card\\nframe id: ($card)\\nnode id: ($card)-1\\nlayer: Box\\ntype: box"

copy-at 300,120 page
steps $"expect-clip:($head)"

# The page list and the layer list have it too.
steps "rclick:@Page 1" wait:200 idle $"shot:(out)/page-list.png" "click:@Copy reference" wait:200 idle
steps $"expect-clip:($head)"
steps click:@Layers wait:200 "click:@Expand Card" wait:200 rclick:@layer:Box wait:200 idle "click:@Copy reference" wait:200 idle $"shot:(out)/layer-list.png"
steps $"expect-clip:($head)\\nframe: Card\\nframe id: ($card)\\nnode id: ($card)-1\\nlayer: Box\\ntype: box"
