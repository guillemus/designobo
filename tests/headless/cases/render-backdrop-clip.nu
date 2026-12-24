use ../lib.nu *

# A blurred backdrop stays inside the rounded box that clips it.
start
let page = project Fz
let id = frame $page Glass 200 200
let photo = '<div style="position:absolute;left:0;top:0;width:200px;height:200px;background:#ff0000"></div>'
let clip = 'position:absolute;left:0;top:0;width:200px;height:200px;border-radius:100px;overflow:hidden'
cli write $id $"($photo)<div style=\"($clip)\"><div style=\"width:200px;height:200px;backdrop-filter:invert\(1)\"></div></div>" | ignore
let file = $"(out)/glass.png"
cli screenshot $id -o $file | ignore
let corner = ^magick $file -format "%[pixel:p{4,4}]" info:
let middle = ^magick $file -format "%[pixel:p{200,200}]" info:
if $middle == $corner and $middle == "srgba(255,0,0,1)" { abort "the backdrop filter isn't drawn" }
expect-not $corner $middle $"the backdrop shows past the rounded corner: ($corner) there, ($middle) in the middle"
