use ../lib.nu *
use ../board_helpers.nu *

# Views, pointers and arrows on a page with a title.

start --seeded
offline-fonts

def round-four [ids: record] {
    let project = $ids.project
    let sign_in = $ids.sign_in
    let check_email = $ids.check_email
    let welcome = $ids.welcome
    let wrong_code = $ids.wrong_code

    let r4 = cli pages new $project R4 -describe "R4." | field
    cli title $r4 'Round four'
    let row = cli new-view $r4 $"($sign_in),($check_email),($welcome)" -name "A|B|C" -caption Three
    let view_a = $row | field 2 1
    let view_b = $row | field 2 2
    let view_c = $row | field 2 3
    let listing = cli ls $project
    let box_a = $listing | box $view_a
    let gap = ($listing | box $view_b).x - $box_a.x - $box_a.w
    if $gap != 240 { fail $"a title doesn't push views apart: gap ($gap)" }
    let caption = $listing
        | lines
        | where { $in =~ $'^ *note \d+ .*caption of ($view_a)' }
        | get 0?
        | default ""
        | field
    cli delete $"($view_a),($view_b),($view_c),($caption)"
    let r4_listing = cli ls $project | lines | skip until { str contains $"page ($r4) " }
    let r4_frames = $r4_listing | skip 1 | take until { str starts-with "page " }
    let r4_listing = $r4_listing | take 1 | append $r4_frames | str join "\n"
    expect-not $r4_listing $"frame ($view_b) " "delete takes ids an earlier one already took"
    expect (cli delete $"($sign_in),999999") "no frame 999999" "delete checks every id first"
    expect (cli ls $project) $"frame ($sign_in) " "and deletes nothing when one is missing"

    let row = cli new-view $r4 $"($check_email),($welcome)" -name "B|C"
    let view_b = $row | field 2 1
    let view_c = $row | field 2 2
    let wide_pointer = cli point $"($view_b)-2" "A pointer wide enough to reach the next view" | field
    let listing = cli ls $project
    let box_b = $listing | box $view_b
    let box_c = $listing | box $view_c
    let pointer_y = $listing | y-of $'^ *pointer ($wide_pointer) '
    if not ($pointer_y < $box_b.y + $box_b.h) { fail "a pointer stays beside its layer" }
    if not ($box_c.x > $box_b.x + $box_b.w + 720) { fail "and pushes the next view right" }
    cli delete-arrow (arrow-of $r4 $"($wide_pointer) ->")
    expect-not (cli ls $project) $"pointer ($wide_pointer) " "delete-arrow takes a pointer's note too"

    let wrong_view = cli new-view $r4 $wrong_code -name Bw | field
    cli arrow $view_b $wrong_view -label Wrong -color red -dashed
    cli arrow $wrong_view $view_b -label Back
    cli arrow $view_b $view_c -label Right
    cli arrange $r4 flow -root $view_b
    expect (cli arrows $r4) '"Back" ink sides:left/left' "arrange flow sends a way back up the left"
    cli edit-arrow (arrow-of $r4 '"Back"') -from-side right -to-side right
    cli edit-arrow (arrow-of $r4 '"Wrong"') -from-side right -to-side right
    expect (cli board $r4 -o $"(out)/r4.png") "runs alongside" "board flags arrows that run side by side"
    cli edit-arrow (arrow-of $r4 '"Right"') -from-side left -to-side right
    expect (cli board $r4 -o $"(out)/r4-own.png") "runs over its own frame" "board flags an arrow that runs over its own frame"
}

let ids = set-up
round-four $ids
