use ../lib.nu *

# The inspector shows a frame other frames place as a component (purple icon) on any sidebar tab,
# not only once the Layers tab has been opened.
start
let page = project Comp
let chip = frame $page Chip 200 60
cli write $chip '<p style="margin:0;font:14px Inter">CHIP</p>'
let host = frame $page Host 400 200
cli write $host '<Chip/>'
open-project Comp
let shot = $"(out)/pages-tab.png"
steps $"select:($host)-1" wait:300 idle $"select:($chip)-0" wait:300 idle $"shot:($shot)" | ignore
if (count-px $shot [180 140 240] [210 175 255] --crop 40x40+2316+228) < 50 {
    fail "the inspector called a component a frame on the Pages tab"
}
