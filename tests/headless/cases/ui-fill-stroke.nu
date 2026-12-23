use ../lib.nu *

# Fill and stroke are added from their title and removed with the minus that takes the plus's place.
start
let page = project Paint
let card = frame $page Card 200 100
cli write $card '<div style="width: 200px; height: 100px"></div>'
open-project Paint
steps $"select:($card)-0" idle "click:@Add fill" idle | ignore
expect (cli html $card) "background: #ffffff" "the Fill title didn't add a fill"
steps "click:@Hide fill" idle "click:@Remove fill" idle | ignore
expect-not (cli html $card) "background" "the minus left the fill"
expect (steps snapshot) "Add fill" "a removed hidden fill still shows"

steps "click:@Add stroke" idle "click:@Pick stroke color" wait:200 click:600,820 idle | ignore
expect (steps status) $"selection: ($card)-0" "closing the picker deselected the frame"
cli styles $card $"($card)-0" "border-color: #ed1f1f" | ignore
steps wait:300 idle $"select:($card)-0" idle $"shot:(out)/stroke.png" | ignore
expect (cli html $card) "ed1f1f" "the stroke has no colour to remove"
steps "expect:ED1F1F" "click:@Remove stroke" idle | ignore
expect-not (cli html $card) "border" "removing the stroke left some of it"
steps "click:@Add stroke" idle | ignore
expect (cli html $card) "1px solid #000000" "the Stroke title didn't add a stroke"
expect-not (cli html $card) "ed1f1f" "a new stroke took the old one's colour"
