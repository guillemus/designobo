use ../lib.nu *
use ../board_helpers.nu *

# What board flags about frames, and rows with a caption.

start --seeded
offline-fonts

def checks [ids: record] {
    let project = $ids.project
    let sign_in = $ids.sign_in
    let welcome = $ids.welcome
    let page = $ids.board
    let step1 = $ids.view1

    let cut = cli new-frame $page "Long list" -w 800 -h 300 -below $step1 | field
    "<div style=\"padding: 40px; height: 700px; flex-shrink: 0; background: #eef2ff\"><p>Long list</p></div>\n" | cli write $cut
    let crop = cli new-frame $page "Cropped list" -w 800 -h 300 -below $cut -styles 'overflow: hidden' | field
    "<div style=\"padding: 40px; height: 700px; flex-shrink: 0; background: #eef2ff\"><p>Cropped list</p></div>\n" | cli write $crop
    let said = cli board $page -o $"(out)/cut.png"
    expect $said $"cuts off its content 400 px past its bottom: fit ($cut)" "board flags a frame that cuts off its content"
    expect-not $said $"fit ($crop)" "but not one written overflow: hidden"
    cli fit $cut
    expect-not (cli board $page -o $"(out)/cut-fit.png") "cuts off" "and stops once it fits"

    let near1 = cli new-frame $page "Near A" -w 400 -h 400 -x 100000 -y 0 | field
    let near2 = cli new-frame $page "Near B" -w 400 -h 400 -x 100450 -y 0 | field
    expect (cli board $page -o $"(out)/close.png") "apart: leave 120 or more" "board flags items too close to each other"
    cli move $near2 -right-of $near1
    let shown = cli board $page -o $"(out)/apart.png"
    expect-not $shown "apart: leave" "and stops when move gives them room"
    expect $shown $"share: [Open in Designobo]\(https://designobo.com/open/projects/($project)?frames=" "board ends with the link to share"
    cli delete $"($near1),($near2)"

    let row2 = cli new-view $page $"($sign_in),($welcome)" -name "Left|Right" -caption "A caption as wide as the row" -x 100000 -y 0
    let left = $row2 | field 2 1
    let right = $row2 | field 2 2
    cli move $right -right-of $left
    let listing = cli ls $project
    let left_box = $listing | box $left
    let gap = ($listing | box $right).x - $left_box.x - $left_box.w
    if $gap != 240 {
        fail $"a row's wide caption doesn't push the next view away: gap ($gap)"
    }
    cli delete $"($left),($right)"
}

let ids = set-up
checks $ids
