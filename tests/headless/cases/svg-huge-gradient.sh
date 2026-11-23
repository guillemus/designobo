start
page=$(project Fuzz)
id=$(frame "$page" Svg)
cli write "$id" '<svg width="100" height="100"><defs><linearGradient id="g" x2="1e15"><stop offset="0" stop-color="red"/><stop offset="1" stop-color="blue"/></linearGradient></defs><circle cx="50" cy="50" r="1e9" fill="url(#g)"/></svg>' >/dev/null
open_project Fuzz
steps "shot:$out/shot.png" >/dev/null
