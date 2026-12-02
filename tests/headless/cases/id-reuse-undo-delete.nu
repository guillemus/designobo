use ../lib.nu *

start
let page = project Fuzz
frame $page A 600 400
let b = frame $page B 600 400
cli write $b '<p data-name="OLD" style="margin:0;font:20px Inter,sans-serif">OLD B CONTENT</p>'
open-project Fuzz
steps click:@tab:Layers click:@layer:B wait:100 key:delete wait:100 idle
steps press:300,100 wait:100
let agent = frame $page AGENT2 600 400
cli write $agent '<p data-name="AG" style="margin:0;font:20px Inter,sans-serif">AGENT2 CONTENT</p>'
steps key:cmd+z release wait:100 idle
expect (cli ls Fuzz) AGENT2 "undo removed the agent's new frame"
expect (cli html $agent) "AGENT2 CONTENT" "undo overwrote the agent's new frame with the deleted one"
