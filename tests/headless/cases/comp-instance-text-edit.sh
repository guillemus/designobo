start
page=$(project Fz)
nav=$(frame "$page" NavRow 300 48)
host=$(frame "$page" Host 400 200)
cli write "$nav" '<div style="display:flex;padding:8px 12px;background:#f4f4f4;width:276px"><p data-prop="label" style="margin:0;font:14px Inter">Label</p></div>' >/dev/null
cli write "$host" '<div style="display:flex;padding:20px;background:#ddd"><NavRow label="One"/></div>' >/dev/null
open_project Fz
steps dbl:925,385 dbl:925,385 dbl:925,385 dbl:925,385 wait:300 key:enter wait:300 type:Hello wait:300 click:600,750 idle fit idle "shot:$out/edited.png" >/dev/null
html=$(cli html "$host" | tr '\n' ' ')
if ! grep -q '<NavRow[^>]* label="[^"]*Hello' <<<"$html"; then fail "the edit didn't set the instance's label: $(grep -m1 -o '<NavRow[^>]*>' <<<"$html")"; fi
expect_not "$(cli html "$nav")" Hello "an edit inside an instance changed its component"
steps home open:Fz fit idle "shot:$out/reopened.png" >/dev/null
crop=[1020x520+1730+670]
diff=$(magick compare -metric AE "$out/edited.png$crop" "$out/reopened.png$crop" null: 2>&1)
if [[ ${diff%% *} != 0 ]]; then fail "the canvas changed on reopen ($diff pixels): the edit was shown but not saved"; fi
