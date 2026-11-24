use ../lib.nu *

start
let page = project Fz
let id = frame $page Frame
open-project Fz
steps $"select:($id)-0" idle click:@Name key:cmd+a key:backspace key:enter idle
expect-not (cli ls Fz | grep $"frame ($id)") '""' "clearing a frame's name should keep a non-empty name"
