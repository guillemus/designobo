use ../lib.nu *

start
let page = project Fuzz
let a = frame $page A 600 400
cli write $a '<div data-name="Card" style="padding:24px;background:#eef"><p data-name="T1" style="margin:0;font:600 20px Inter,sans-serif">Hello</p></div>'
open-project Fuzz
steps click:@tab:Layers click:@layer:A wait:100 key:cmd+d wait:100 idle
let dup = cli ls Fuzz | parse -r 'frame (?<id>\d+)' | get id | last
steps press:300,100 wait:100
cli delete $dup
frame $page AGENTNEW 300 300
steps key:cmd+z release wait:100 idle
expect (cli ls Fuzz) AGENTNEW "undo of the duplicate deleted the agent's new frame"
