start
page=$(project Fuzz)
id=$(frame "$page" A 600 400)
cli write "$id" '<div data-name="Card" style="display:flex;flex-direction:column;gap:12px;padding:24px;background:#eef"><p data-name="T1" style="margin:0;font:600 20px Inter,sans-serif">Hello world</p><p data-name="T2" style="margin:0;font:14px Inter,sans-serif">Second line</p></div>' >/dev/null
open_project Fuzz
steps "drag:880,700,880,750" wait:100 idle >/dev/null
steps dbl:480,246 dbl:480,246 wait:100 >/dev/null
cli text "$id" "$id-3" "AGENT EDIT" >/dev/null
cli styles "$id" "$id-1" "background:#fcc" >/dev/null
steps key:cmd+z wait:100 idle >/dev/null
html=$(cli html "$id")
expect "$html" "AGENT EDIT" "undo while editing text overwrote the agent's text edit"
expect "$html" "#fcc" "undo while editing text overwrote the agent's style edit"
