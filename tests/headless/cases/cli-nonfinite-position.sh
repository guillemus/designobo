step_timeout=5
start
page=$(project Fuzz)
a=$(frame "$page" A)
cli new-frame "$page" Inf -x inf -y 0 >/dev/null
cli new-frame "$page" Nan -x nan -y 0 >/dev/null
cli move "$a" -x -inf -y 0 >/dev/null
cli move "$a" -x nan -y 0 >/dev/null
open_project Fuzz
steps fit >/dev/null
camera=$(steps state | grep '^camera')
expect_not "$camera" Inf "the camera is infinite after fit: $camera"
expect_not "$camera" NaN "the camera is NaN after fit: $camera"
