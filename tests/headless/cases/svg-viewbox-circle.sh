start
page=$(project Fuzz)
id=$(frame "$page" Svg)
cli write "$id" '<svg width="24" height="24" viewBox="0 0 1e-9 1e-9"><circle r="1" fill="red"/></svg>' >/dev/null
open_project Fuzz
steps "shot:$out/shot.png" >/dev/null
