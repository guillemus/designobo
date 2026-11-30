use ../lib.nu *

let count = 2400

fixture slots {
    $env.HEADLESS_CLI_TIMEOUT = 120
    let page = project Fuzz
    let comp = frame $page Slotty 300 300
    let slots = 0..<$count | each { $'<div data-slot="s($in)" style="padding:1px"></div>' } | str join
    cli write $comp $'<div style="display:flex;flex-wrap:wrap">($slots)</div>'
    frame $page SlotHost 1000 1000
}
$env.HEADLESS_CLI_TIMEOUT = 5
start slots
let host = cli ls Fuzz | parse -r 'frame (?<id>\d+) "SlotHost"' | get id.0
let kids = 0..<$count | each { $'<p slot="s($in)" style="margin:0">k($in)</p>' } | str join
cli write $host $"<div><Slotty>($kids)</Slotty></div>"
open-project Fuzz
let took = steps idle:5 | took
if $took >= 4500 { fail $"the app never settled with the slot host \(($took) ms)" }
