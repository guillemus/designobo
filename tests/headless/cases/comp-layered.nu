use ../lib.nu *

let letters = "abcdefghij" | split chars

fixture layered {
    $env.HEADLESS_CLI_TIMEOUT = 60
    let page = project Fuzz
    mut prev = []
    for l in 0..7 {
        mut cur = []
        for k in 0..9 {
            let name = $"Layer($letters | get $l)($letters | get $k)"
            $cur = $cur | append $name
            let id = frame $page $name 100 40
            let inner = $prev | each { $"<($in)/>" } | str join
            cli write $id $'<div style="display:flex;padding:1px;background:#ccc"><p style="margin:0">x</p>($inner)</div>'
        }
        $prev = $cur
    }
}
$env.HEADLESS_CLI_TIMEOUT = 5
start layered
let took = steps open:Fuzz fit idle:5 | took
if $took >= 4500 { fail $"the app never settled after opening \(($took) ms)" }
cli ls Fuzz
