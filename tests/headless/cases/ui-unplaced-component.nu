use ../lib.nu *

# A frame stops being a component once the last frame placing it deletes the instance.
start
let page = project Comp
let chip = frame $page Chip 200 60
cli write $chip '<p style="margin:0;font:14px Inter">CHIP</p>'
let host = frame $page Host 400 200
cli write $host '<Chip/>'
open-project Comp
let icon = {|shot| count-px $shot [180 140 240] [210 175 255] --crop 40x40+2316+228 }
let before = $"(out)/placed.png"
steps click:@Layers wait:300 $"select:($host)-1" wait:300 idle $"select:($chip)-0" wait:300 idle $"shot:($before)" | ignore
if (do $icon $before) < 50 {
    fail "the inspector didn't show the placed frame as a component"
}
steps $"select:($host)-1" wait:300 idle key:backspace wait:300 idle | ignore
expect-not (cli html $host) "<Chip" "deleting the instance left it in the host"
let after = $"(out)/unplaced.png"
steps $"select:($chip)-0" wait:300 idle $"shot:($after)" | ignore
if (do $icon $after) >= 50 {
    fail "the inspector still shows the frame as a component after its only instance was deleted"
}
