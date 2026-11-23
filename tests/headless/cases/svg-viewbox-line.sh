start
page=$(project Fuzz)
id=$(frame "$page" Svg)
cli write "$id" '<svg width="24" height="24" viewBox="0 0 1e-9 1e-9"><line x1="0" y1="0" x2="1" y2="1" stroke="red" stroke-width="1"/></svg>' >/dev/null
open_project Fuzz
steps "shot:$out/shot.png" >/dev/null
