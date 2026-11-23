start
page=$(project Fuzz)
host=$(frame "$page" Host 400 200)
fresh=$(frame "$page" Fresh 200 80)
cli write "$fresh" '<div style="background:#0a0;padding:10px"><p style="margin:0">I am Fresh</p></div>' >/dev/null
cli write "$host" '<div style="padding:20px;background:#ddd"><Fresh/></div>' >/dev/null
open_project Fuzz
cli delete "$fresh" >/dev/null
other=$(frame "$page" Other 200 80)
cli write "$other" '<div style="background:#f0f;padding:10px"><p style="margin:0">I am Other</p></div>' >/dev/null
steps idle >/dev/null
layers=$(steps layers | sed -n '/^[0-9]*-0 "Host"/,/^[0-9]*-0 "Other"/p')
expect_not "$layers" "I am Other" "an instance of a deleted component draws the unrelated frame that took its id"
expect_not "$layers" "I am Fresh" "an instance of a deleted component still draws its old layers"
