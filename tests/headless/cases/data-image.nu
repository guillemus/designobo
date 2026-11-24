use ../lib.nu *

start
let page = project Fuzz
let id = frame $page Img 400 300
let png = ^magick -size 1x1 "xc:#ff0000" png:- | encode base64
if (cli-ok write $id $'<img src="data:image/png;base64,($png)" width="200" height="200" style="display:block">') {
    open-project Fuzz
    steps idle:10 $"shot:(out)/x.png"
    let red = count-px $"(out)/x.png" 'r>0.95 && g<0.05 && b<0.05'
    if $red < 10000 { fail $"the data: image wasn't drawn \(($red) red pixels)" }
}
