start
page=$(project Fuzz)
a=$(frame "$page" A 600 400)
cli write "$a" '<div data-name="Card" style="padding:24px;background:#eef"><p data-name="T1" style="margin:0;font:600 20px Inter,sans-serif">Hello</p></div>' >/dev/null
open_project Fuzz
steps "click:@layer:A" wait:100 key:cmd+d wait:100 idle >/dev/null
dup=$(cli ls Fuzz | grep -o 'frame [0-9]*' | tail -1 | cut -d' ' -f2)
steps down:300,100 wait:100 >/dev/null
cli delete "$dup" >/dev/null
frame "$page" AGENTNEW 300 300 >/dev/null
steps key:cmd+z up:300,100 wait:100 idle >/dev/null
expect "$(cli ls Fuzz)" "AGENTNEW" "undo of the duplicate deleted the agent's new frame"
