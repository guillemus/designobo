use ../lib.nu *

# Exporting a selected layer draws only its box, at the export scale.
let home = $"(out)/home"
mkdir $home
$env.HOME = $home

start
let page = project Exp
let id = frame $page Frame 400 300
cli write $id '<div data-name="Card" style="display:flex;flex-direction:column;padding:40px 0 0 50px;width:400px;height:300px;background:#eef"><div data-name="Box" style="width:120px;height:80px;background:#f00"></div></div>'
open-project Exp
steps fit $"select:($id)-2" wait:200 click:@button:Export idle:10

let shots = glob $"($home)/Downloads/Designobo/**/*.png"
if ($shots | length) != 1 {
    fail $"exporting a layer wrote ($shots | length) files, not 1"
} else {
    let size = ^magick identify -format '%w %h' ($shots | first) | str trim
    expect $size "240 160" "the layer's export isn't its box at 2x"
}
