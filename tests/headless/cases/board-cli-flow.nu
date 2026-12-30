use ../lib.nu *
use ../board_helpers.nu *

# Arrows, arrange, sections, notes, pointers, findings, fit and titles, on one page. Also checks
# what set-up's commands said.

start --seeded
offline-fonts

def flow [ids: record] {
    let project = $ids.project
    let board = $ids.board
    let sign_in = $ids.sign_in
    let check_email = $ids.check_email
    let wrong = $ids.wrong
    let page = $ids.board
    let step1 = $ids.view1
    let step2 = $ids.view2
    let step3 = $ids.view3

    expect (cli arrow $"($step1)-1" $step2) "arrows join whole frames" "an arrow can't start on a layer"
    expect (cli arrow $step1 $step2 -color green) "ink, red for a failure or yellow for waiting" "arrows are ink, red or yellow"
    cli arrow $step1 $step2 -label "Email me a code"
    cli arrow $step2 $wrong -label "Wrong code" -color red -dashed
    cli arrow $step2 $step3 -label "Right code"
    cli arrow $wrong $step2 -label "Try again"

    let before = cli ls $project | box $step1
    let flow_section = cli new-section $page "Sign in flow" $"($step1),($step2),($step3),($wrong)" -as keep | field
    cli arrange $page flow -root $step1
    let first = cli ls $project
    cli arrange $page flow -root $step1
    let second = cli ls $project
    if $second != $first { fail "a second arrange flow changes nothing" }

    let listing = cli ls $project
    let box1 = $listing | box $step1
    let box2 = $listing | box $step2
    let box3 = $listing | box $step3
    let wrong_box = $listing | box $wrong
    if $box2.y != $box1.y { fail "steps share a row" }
    if $box3.y != $box1.y { fail "a step's first ink arrow leads on, though a red one came first" }
    if not ($box2.x > $box1.x + 800) { fail "each step is right of the one before" }
    if $wrong_box.x != $box2.x { fail "a failure sits under the step it leaves" }
    if not ($wrong_box.y > $box2.y + $box2.h) { fail "below it" }
    if $box1.x != $before.x or $box1.y != $before.y { fail "the first step stays where it was" }
    expect (cli arrows $page) '"Try again" ink sides:left/left' "a way back up the column runs on the left"

    let up = cli new-view $board $sign_in -name "2b · Before" | field
    cli section $flow_section -add $up
    cli arrow $step2 $up -label "First time"
    cli arrange $page flow -root $step1 -above $up
    let listing = cli ls $project
    let up_box = $listing | box $up
    let box2 = $listing | box $step2
    if $up_box.x != $box2.x { fail "-above puts a branch in its step's column" }
    if not ($up_box.y + $up_box.h < $box2.y) { fail "over it" }

    let stats = cli note $page '# Results\n$ 41% | finish\n| Step | Drop |\n| Code | 20% |\n@ Start' -below $flow_section | field
    let tree = cli tree $stats
    expect $tree '"Stat"' "a $ line makes a stat"
    expect $tree '"Head"' "a table's first row is its head"
    expect $tree '"Row"' "and the rest are rows"
    expect $tree '"Marker"' "an @ line makes a marker pill"

    let pointer = cli point $"($step1)-1/($sign_in)-2" "The button says what happens next" | field
    let arrows = cli arrows $page
    expect $arrows $"-> ($step1)-1/($sign_in)-2" "point joins the note to the layer"
    expect $arrows "heads:dot" "ending in a dot"
    expect (cli ls $project) $"pointer ($pointer)" "the pointer is listed as one"

    let pointer2 = cli point $"($step2)-2" "The title says what to do"
    expect $pointer2 $"on ($step2)-1/($check_email)-2" "on a view, VIEW-N names layer N of the frame it shows"
    cli delete ($pointer2 | field)

    let findings = $"($step2)-1/($check_email)-2 | Pasting fills one box | Only the first box takes it | Spread a paste
    ($step1) | The limit is a surprise | Nothing says ten minutes | Say it
    "
    $findings | save --force $"(out)/findings.txt"
    cli new-findings $page $"(out)/findings.txt" -answer "Most people get in"
    cli new-findings $page $"(out)/findings.txt" -answer "Most people get in"
    let listing = cli ls $project
    if ($listing | lines | where { $in =~ '^ *disc ' } | length) != 2 {
        fail "new-findings again replaces the discs"
    }
    if ($listing | count '"Findings"') != 1 { fail "and its list" }
    expect ("999 | x | y | z\n" | cli new-findings $page -) "999" "a finding on a missing frame is refused"

    let tall = cli new-frame $page Settings -w 800 -h 3000 -below $stats | field
    "<div style=\"padding: 40px; height: 400px\"><p>Settings</p></div>\n" | cli write $tall
    expect (cli board $page -o $"(out)/empty.png") $"of empty space under its content: fit ($tall)" "board flags a frame far taller than its content"
    cli fit $tall
    if (cli ls $project | box $tall).h != 400 { fail "fit makes it as tall as its content" }
    expect-not (cli board $page -o $"(out)/fit.png") "empty space" "and board stops flagging it"

    "<div style=\"height: 2400px\"></div>\n" | cli write $step3
    cli fit $step3
    let listing = cli ls $project
    let flow_box = $listing | box $flow_section
    if not (($listing | box $tall).y >= $flow_box.y + $flow_box.h + 120) {
        fail "a section that grows pushes what's below it down"
    }

    let title = cli title $page 'The board\n= It works' | field
    let listing = cli ls $project
    let title_y = $listing | y-of $'^ *title ($title) '
    let highest = $listing | top
    if not ($title_y < $highest - 400 and $title_y > $highest - 1000) {
        fail "the title sits 400 above everything"
    }
    cli move $tall -x 0 -y -20000
    let title_y = cli ls $project | y-of $'^ *title ($title) '
    if not ($title_y < -20400 and $title_y > -21000) {
        fail "and follows when something moves above it"
    }
    expect (cli move $title -x 0 -y 0) "stays above everything" "the title isn't moved by hand"
    if (cli title $page 'The board, again' | field) != $title { fail "title again rewrites the one title" }

    cli delete $step1
    expect-not (cli arrows $page) "Email me a code" "deleting a frame deletes its arrows"
    expect-not (cli ls $project) $"pointer ($pointer)" "and its pointers"
}

let ids = set-up
verify-setup $ids
flow $ids
