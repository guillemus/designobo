start
page=$(project Fuzz)
id=$(frame "$page" Emoji 400 100)
cli write "$id" '<p style="font:40px Inter;margin:0">😀 👍 ❤️</p>' >/dev/null
open_project Fuzz
steps cam:0.5,0.5,1 idle "shot:$out/x.png" >/dev/null
count=$(magenta "$out/x.png")
if [[ $count != 0 ]]; then fail "emoji drew $count magenta pixels"; fi
