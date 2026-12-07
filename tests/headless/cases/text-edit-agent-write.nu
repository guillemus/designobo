use ../lib.nu *

start
let page = project Fz
let card = frame $page Card 400 200
cli write $card '<div data-name="Card" style="padding:20px;background:#fc0"><p data-name="Label" style="margin:0;font:20px Inter">Original</p></div>'
open-project Fz
steps frame:Card idle dbl:@node:Label dbl:@node:Label dbl:@node:Label wait:300 key:cmd+a type:Mine wait:300
cli text $card $"($card)-2" "Agent"
steps key:escape idle
let html = cli html $card
expect $html "Mine" "the user's typing was lost when the agent changed the text meanwhile"
expect-not $html "Agent" "the agent's text won over the user's typing"
expect (steps status) "Kept yours" "the commit didn't say the agent's change was overwritten"
expect-not (steps status) "changed since" "the commit showed the internal error"
steps key:cmd+z idle
expect-not (steps status) "Changed meanwhile" "undo after the commit clashed"
expect (cli html $card) "Agent" "undo after the commit didn't go back to the agent's text"
