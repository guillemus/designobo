use ../lib.nu *

# Pages left while their screens are still being laid out off the main thread: what was asked for
# one page must not land on another, and the last page must come out as if opened alone.
fixture --seeded threads-page-switches { bench-board }
start threads-page-switches
open-project Bench

for pause in [0 10 40 0 120 5] {
    steps visit:screens $"wait-real:($pause)" visit:big $"wait-real:($pause)" visit:board $"wait-real:($pause)" visit:start | ignore
}
steps visit:big wait-real:20 visit:screens fit idle:15 $"shot:(out)/switched.png" | ignore

steps quit | ignore
restart
open-project Bench
steps page:screens fit idle:15 $"shot:(out)/alone.png" | ignore
# Antialiasing moves a pixel or so between runs; a misplaced text moves thousands.
let differing = differing-px $"(out)/switched.png" $"(out)/alone.png" "" | into int
if $differing > 50 { fail $"a page opened after quick switches differs from the page alone in ($differing) px" }
