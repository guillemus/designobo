start
page=$(project Fuzz)
a=$(frame "$page" A)
b=$(frame "$page" B)
arrow=$(cli arrow "$a" "$b" | grep -o 'arrow [0-9]*' | head -1 | cut -d' ' -f2)
cli edit-arrow "$arrow" -to 9001 >/dev/null && fail "edit-arrow -to 9001 (no such frame) was accepted"
cli edit-arrow "$arrow" -to "$a" >/dev/null && fail "edit-arrow -to its own from frame was accepted"
cli edit-arrow "$arrow" -from 0 -to -1 >/dev/null && fail "edit-arrow -from 0 -to -1 was accepted"
open_project Fuzz
