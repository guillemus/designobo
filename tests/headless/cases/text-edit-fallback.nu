use ../lib.nu *

start --online
let page = project Fz
let id = frame $page Headline 600 200
cli write $id '<p data-name="Title" style="margin:0;font:48px Inter">Headline</p>'
open-project Fz
steps frame:Headline idle dbl:@node:Title dbl:@node:Title wait:300 key:cmd+a type:"你" $"shot:(out)/early.png" wait:3000 idle $"shot:(out)/late.png"
let crop = "32x66+866+812"
let early_ink = count-px $"(out)/early.png" [0 0 0] [12 12 12] --crop $crop
let diff = differing-px $"(out)/early.png" $"(out)/late.png" $"[($crop)]"
if $early_ink > 0 and $diff != "0" { fail $"the typed 你 drew as tofu while its font was loading \(($early_ink) dark pixels)" }
