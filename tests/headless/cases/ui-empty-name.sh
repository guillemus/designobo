start
page=$(project Fz)
id=$(frame "$page" Frame)
open_project Fz
steps "select:$id-0" idle click:@Name key:cmd+a key:backspace key:enter idle >/dev/null
expect_not "$(cli ls Fz | grep "frame $id")" '""' "clearing a frame's name should keep a non-empty name"
