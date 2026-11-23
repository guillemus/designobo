start
page=$(project Fuzz)
id=$(frame "$page" Short)
open_project Fuzz
cli rename "$id" "$id-0" "$(head -c 1000000 /dev/zero | tr '\0' A)" >/dev/null
took=$(steps wait:500 idle:5 | sed -n 's/^done in \([0-9]*\) ms.*/\1/p')
if ((took >= 4500)); then fail "the app never settled after the rename (${took} ms)"; fi
