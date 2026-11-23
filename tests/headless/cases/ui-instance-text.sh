start
page=$(project Fz)
btn=$(frame "$page" Btn 300 100)
host=$(frame "$page" Host)
cli write "$btn" '<div data-name="Btn" style="padding:20px;background:#fc0"><p data-name="Label" style="margin:0;font:20px Inter">Click me</p></div>' >/dev/null
cli write "$host" '<div data-name="Wrap" style="padding:20px"><Btn/></div>' >/dev/null
open_project Fz
steps dbl:970,340 dbl:970,340 dbl:970,340 dbl:970,340 wait:300 key:cmd+a type:Changed wait:300 click:600,750 idle fit idle "shot:$out/edited.png" >/dev/null
expect "$(steps state)" 'toast "This text is part of a component' "editing a text the instance can't change was not refused visibly"
expect_not "$(cli html "$host")$(cli html "$btn")" Changed "an edit inside an instance changed a design"
steps home open:Fz fit idle "shot:$out/reopened.png" >/dev/null
diff=$(magick compare -metric AE "$out/edited.png[1020x770+1730+545]" "$out/reopened.png[1020x770+1730+545]" null: 2>&1)
if [[ ${diff%% *} != 0 ]]; then fail "the canvas changed on reopen ($diff pixels): the edit was shown but not saved"; fi
