start
page=$(project Fuzz)
a=$(frame "$page" A)
b=$(frame "$page" B)
c=$(frame "$page" C)
s1=$(cli new-section "$page" S1 "$a" | grep -o 'section [0-9]*' | cut -d' ' -f2)
s2=$(cli new-section "$page" S2 "$b" | grep -o 'section [0-9]*' | cut -d' ' -f2)
cli move "$s1" -in "$s2" >/dev/null
cli move "$s2" -in "$s1" >/dev/null
cli move "$c" -x 0 -y 0 >/dev/null
cli_timeout=5 cli board "$page" -o "$out/board.png" >/dev/null
open_project Fuzz
