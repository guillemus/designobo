start
page=$(project Fz)
id=$(frame "$page" Frame)
cli write "$id" '<div data-name="Card" style="padding:24px;background:#eef;width:352px"><p data-name="Title" style="margin:0;font:20px Inter">Hello</p></div>' >/dev/null
cli text "$id" "$id-2" "$(printf 'Lorem ipsum %.0s' $(seq 400))" >/dev/null
open_project Fz
steps camon:1,0.5 idle dbl:850,400 dbl:850,400 dbl:850,400 wait:300 type:zq wait:300 "shot:$out/editing.png" >/dev/null
expect "$(steps state)" "editing text of" "double-clicking the text didn't start editing it"
steps click:850,650 wait:300 idle >/dev/null
expect_not "$(steps state)" "editing text of" "a click on text the frame hides didn't end editing"
expect "$(cli html "$id")" zq "the typed text wasn't saved when editing ended"
