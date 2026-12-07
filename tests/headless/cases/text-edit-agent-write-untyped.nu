use ../lib.nu *

start
let page = project Fz
let card = frame $page Card 400 200
cli write $card '<div data-name="Card" style="padding:20px;background:#fc0"><p data-name="Label" style="margin:0;font:20px Inter">Original</p></div>'
open-project Fz
steps frame:Card idle dbl:@node:Label dbl:@node:Label dbl:@node:Label wait:300
cli text $card $"($card)-2" "Agent"
steps key:escape idle
expect (cli html $card) "Agent" "ending an edit that typed nothing wrote the text it started from over the agent's text"
expect-not (steps status) "Kept yours" "an edit that typed nothing said it kept the user's text"
