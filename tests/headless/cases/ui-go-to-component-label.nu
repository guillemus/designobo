use ../lib.nu *

# An instance's Go to component button, beside Detach, shows its whole label.
start
let page = project Fz
let chip = frame $page Chip 200 60
cli write $chip '<p style="margin:0;font:14px Inter">CHIP</p>' | ignore
let user = frame $page User 400 200
cli write $user '<Chip/>' | ignore
open-project Fz
steps $"select:($user)-1" wait:300 idle see:@Detach "whole:@Go to component" "whole:@Detach" | ignore
