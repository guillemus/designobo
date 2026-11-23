start
page=$(project Fz)
id=$(frame "$page" Frame)
cli write "$id" '<div data-name="Card" style="padding:24px;background:#eef;width:352px"><p data-name="Title" style="margin:0;font:20px Inter">Hello</p></div>' >/dev/null
cli text "$id" "$id-2" "$(printf 'Lorem ipsum %.0s' $(seq 1350))" >/dev/null
open_project Fz
steps dbl:576,209 dbl:576,209 dbl:576,209 wait:300 "type:$(printf 'x%.0s' $(seq 200))" wait:300 click:360,450 idle fit idle "shot:$out/edited.png" >/dev/null
expect "$(cli html "$id")" "$(printf 'x%.0s' $(seq 189))" "the typed text that fits in the text limit was not saved"
expect "$(steps state)" 'toast "A text holds at most 16 KB"' "typing past the text limit was not refused visibly"
steps home open:Fz fit idle "shot:$out/reopened.png" >/dev/null
crop=[1450x1450+800+240]
diff=$(magick compare -metric AE "$out/edited.png$crop" "$out/reopened.png$crop" null: 2>&1)
if [[ ${diff%% *} != 0 ]]; then fail "the canvas changed on reopen ($diff pixels): the typed text was shown but not saved"; fi
