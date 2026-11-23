start
page=$(project Fuzz)
id=$(frame "$page" Svg)
cli write "$id" '<svg width="100" height="100"><ellipse rx="1e12" ry="5" cx="50" cy="50" fill="red"/></svg>' >/dev/null
open_project Fuzz
steps "shot:$out/shot.png" >/dev/null
