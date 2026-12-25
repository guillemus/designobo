use ../lib.nu *

let letters = "abcdefghij" | split chars

fixture layered {
    $env.HEADLESS_CLI_TIMEOUT = 60
    let page = project Fuzz
    mut previous = []
    for layer in 0..7 {
        mut current = []
        for i in 0..9 {
            let name = $"Layer($letters | get $layer)($letters | get $i)"
            $current = $current | append $name

            let id = frame $page $name 100 40
            let inner = $previous | each { $"<($in)/>" } | str join
            cli write $id $'<div style="display:flex;padding:1px;background:#ccc"><p style="margin:0">x</p>($inner)</div>'
        }
        $previous = $current
    }
}
$env.HEADLESS_CLI_TIMEOUT = 5
start layered
steps open:Fuzz fit
if not (settles) { fail "the app never settled after opening" }
cli ls Fuzz
