use ../lib.nu *

# Deleting a component leaves its layers where it was placed, with what each instance set.
start
let page = project Fuzz
let badge = frame $page Badge 200 40
cli write $badge '<p data-prop="label" style="margin:0">Default</p><div data-slot="extra"></div>'
let card = frame $page Card 300 100
cli write $card '<div style="padding:8px"><Badge label="In card"><b slot="extra">Extra</b></Badge></div>'
let screen = frame $page Screen 400 300
cli write $screen '<Card/><Badge label="On screen"/>'

let said = cli delete $"($badge),($card)"
expect $said "detached" "delete didn't say where it detached"
let html = cli html $screen
expect-not $html "<Badge" "a deleted component is still placed"
expect-not $html "<Card" "a deleted component is still placed"
expect $html "On screen" "the instance's text was lost"
expect $html "In card" "a nested instance's text was lost"
expect $html "Extra" "slot content was lost"
expect (cli doctor) "ok:" "doctor found a problem after deleting a component"

let other = frame $page Other 200 40
cli write $other '<Screen/>'
let detached = cli detach $"($other)-1"
expect $detached "detached" "detach didn't say what it detached"
expect-not (cli html $other) "<Screen" "detach left the instance"
