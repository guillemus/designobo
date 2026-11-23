start
page=$(project Fuzz)
id=$(frame "$page" Big 600 400)
python3 -c "print('<div data-name=\"' + 'n' * 500000 + '\">x</div>')" >"$out/big.html"
cli write "$id" - <"$out/big.html" >/dev/null
cli rename "$id" "$id-0" "$(head -c 30000 /dev/zero | tr '\0' x)" >/dev/null
cli tree "$id" >/dev/null || fail "the frame can't be read after the rename"
open_project Fuzz
