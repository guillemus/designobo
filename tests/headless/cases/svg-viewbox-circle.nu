use ../lib.nu *

start
let page = project Fuzz
let id = frame $page Svg
cli write $id '<svg width="24" height="24" viewBox="0 0 1e-9 1e-9"><circle r="1" fill="red"/></svg>'
open-project Fuzz
steps $"shot:(out)/shot.png"
