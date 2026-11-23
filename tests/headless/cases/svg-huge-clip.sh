start
page=$(project Fuzz)
id=$(frame "$page" Svg)
cli write "$id" '<svg width="100" height="100"><clipPath id="c"><circle cx="50" cy="50" r="1e30"/></clipPath><rect width="100" height="100" fill="blue" clip-path="url(#c)"/></svg>' >/dev/null
open_project Fuzz
steps "shot:$out/shot.png" >/dev/null
