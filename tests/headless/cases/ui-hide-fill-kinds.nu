use ../lib.nu *

# The eye hides a gradient or an image fill as it does a solid one, and shows it again as declared.
start
let page = project Paint
let id = frame $page Card 400 300
let png = ^magick -size 1x1 "xc:#ff0000" png:- | encode base64
let gradient = "background: linear-gradient(90deg, #ff0000, #0000ff); background-size: 50% 50%"
let image = $"background: url\('data:image/png;base64,($png)'\) center / cover no-repeat"
cli write $id $'<div style="padding: 10px"><div data-name="Grad" style="width: 100px; height: 100px; ($gradient)"></div><div data-name="Pic" style="width: 100px; height: 100px; ($image)"></div></div>' | ignore
let written = cli html $id
open-project Paint

for layer in [[node kind gone]; ["2" Gradient "linear-gradient"] ["3" Image "url("]] {
    steps $"select:($id)-($layer.node)" idle "click:@Hide fill" idle | ignore
    expect-not (cli html $id) $layer.gone $"hiding a ($layer.kind | str downcase) fill left it"
    let said = steps snapshot
    expect $said "Show fill" $"a hidden ($layer.kind | str downcase) fill has no eye to show it again"
    steps "click:@Show fill" idle | ignore
    expect (steps snapshot) "Hide fill" $"showing a ($layer.kind | str downcase) fill again didn't"
}
if (cli html $id) != $written { fail $"hiding and showing fills didn't put back what was declared:\n(cli html $id)" }

steps key:cmd+z idle | ignore
expect-not (cli html $id) "url(" "undo didn't take back showing the image fill"
steps key:cmd+z idle | ignore
expect (cli html $id) "url(" "undo didn't take back hiding the image fill"
