cli_timeout=5
start
page=$(project Fuzz)
id=$(frame "$page" F1 600 400)
python3 -c "print('<p>' * 170000)" >"$out/ps.html"
cli write "$id" - <"$out/ps.html" >/dev/null
open_project Fuzz
