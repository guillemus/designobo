start
page=$(project Fuzz)
frame "$page" A 600 400 >/dev/null
b=$(frame "$page" B 600 400)
cli write "$b" '<p data-name="OLD" style="margin:0;font:20px Inter,sans-serif">OLD B CONTENT</p>' >/dev/null
open_project Fuzz
steps "click:@layer:B" wait:100 key:delete wait:100 idle >/dev/null
steps down:300,100 wait:100 >/dev/null
new=$(frame "$page" AGENT2 600 400)
cli write "$new" '<p data-name="AG" style="margin:0;font:20px Inter,sans-serif">AGENT2 CONTENT</p>' >/dev/null
steps key:cmd+z up:300,100 wait:100 idle >/dev/null
expect "$(cli ls Fuzz)" "AGENT2" "undo removed the agent's new frame"
expect "$(cli html "$new")" "AGENT2 CONTENT" "undo overwrote the agent's new frame with the deleted one"
