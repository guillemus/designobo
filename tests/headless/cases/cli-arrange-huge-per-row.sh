start
page=$(project Fuzz)
a=$(frame "$page" A)
b=$(frame "$page" B)
cli arrange "$page" grid "$a,$b" -per-row 100000000000000 >/dev/null
cli arrange "$page" grid "$a,$b" -per-row 9223372036854775807 >/dev/null
open_project Fuzz
steps state >/dev/null
