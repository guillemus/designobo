#!/usr/bin/env nu
# The board commands on a fresh database. After the set-up the parts run at once, each on a copy of
# the set-up's database.
use lib.nu *
use ../tools/lib.nu [checkout-lock take-locks]

const repo = path self ..
const script = path self
const out = "build/test/board"

def box [item: string]: string -> record {
    let found = lines
        | where { $in =~ ('^ *(frame|section|marker|title|note) ' + $item + ' ') }
        | get 0?
        | default ""
        | parse -r '(?<w>\d+)x(?<h>\d+) at (?<x>-?\d+),(?<y>-?\d+)'
    if ($found | is-empty) {
        return {x: null, y: null, w: null, h: null}
    }

    $found.0 | into int w h x y
}

def y-of [pattern: string]: string -> int {
    lines
        | where { $in =~ $pattern }
        | get 0?
        | default ""
        | parse -r ' at -?\d+,(?<y>-?\d+)'
        | get y.0
        | into int
}

def count [needle: string]: string -> int { lines | where { str contains $needle } | length }

def arrow-of [page: string, needle: string] {
    cli arrows $page
        | lines
        | where { str contains $needle }
        | get 0?
        | default ""
        | field
}

def screen [page: string, name: string, html: string] {
    let frame = cli new-frame $page $name -w 800 -h 600 | field
    $"($html)\n" | cli write $frame
    $frame
}

def top []: string -> int {
    lines
        | where { $in =~ '^ *(frame|section|note|marker|pointer|disc) ' }
        | parse -r ' at -?\d+,(?<y>-?\d+)'
        | get y
        | into int
        | math min
}

# The screens, the page Board and its first views. Gives their ids.
def --env set-up [] {
    let project = cli new-project Board | field | str trim -c ','
    let page = cli pages $project | field

    let sign_in = screen $page "1 · Sign in" '<div style="padding: 40px"><p>Sign in</p><div data-name="Send" style="width: 200px; height: 48px; background: #111"></div></div>'
    let check_email = screen $page "2 · Check email" '<div style="padding: 40px"><p data-name="Title">Check your email</p></div>'
    let welcome = screen $page "3 · Welcome" '<div style="padding: 40px"><p>Welcome</p></div>'
    let wrong_code = screen $page "2a · Wrong code" `<div style="padding: 40px"><p data-name="Title">That code didn't match</p></div>`

    let board = cli pages new $project Board -describe "The board." | field
    check (cli pages new $project Spare -describe "Spare.") $'page (($board | into int) + 1) "Spare"' "pages new prints just the page"
    let row = cli new-view $board $"($sign_in),($check_email),($welcome)"
    check ($row | lines | length) 3 "new-view makes a view per frame"
    let view1 = $row | field 2 1
    let view2 = $row | field 2 2
    let view3 = $row | field 2 3
    has (cli pages $project) $'page ($board) "Board" 3 frames' "on the board page, not the screens' page"
    has (cli html $view1) $'<N1SignIn id="($view1)-1" of="($sign_in)-0"' "a view places its frame, a digit name as an N tag"
    has $row '"1 · Sign in · view"' "and doesn't take its frame's name"

    let wrong = cli new-view $board $wrong_code -name "2a · Wrong code" -below $view2 | field
    has (cli tree $wrong) "That code didn't match" "a view draws its frame's look"
    has (cli-all new-view $board $"($check_email)@wrong") 'is not a frame id' "FRAME@STATE is refused"
    has (cli-all new-view $board $sign_in -below $check_email) $"no frame ($check_email) on page ($board)" "a view is placed beside frames on its own page"

    let pair = cli new-view $board $"($check_email),($wrong_code)" -crop 0,0,400,200 -scale 2 -name "Before|After" -caption "The title changes" -below $wrong
    has $pair '"Before", 800x400' "-crop and -scale size the views"
    has $pair '"After", 800x400' "with the same crop for each"
    has (cli ls $project) $"caption of ($pair | field)" "-caption goes under the row"
    has (cli-all new-view $board $"($sign_in),($check_email)" -name "Only one") "-name has 1 names for 2 views" "-name needs a name per view"
    has (cli delete ($pair | field)) "and 1 notes on it" "delete says what it deleted"
    cli delete ($pair | field 2 2)
    has (cli ls Board) $'project ($project) "Board"' "ls takes a project's name"
    has (cli-all arrange $board row $"($view1),($view2)" -gap 50) "spacing is automatic" "-gap is refused"

    {
        project: $project
        board: $board
        sign_in: $sign_in
        check_email: $check_email
        welcome: $welcome
        wrong_code: $wrong_code
        view1: $view1
        view2: $view2
        view3: $view3
        wrong: $wrong
    }
}

# Arrows, arrange, sections, notes, pointers, findings, fit and titles, on one page.
def --env flow [ids: record] {
    let project = $ids.project
    let board = $ids.board
    let sign_in = $ids.sign_in
    let check_email = $ids.check_email
    let wrong = $ids.wrong
    let page = $ids.board
    let step1 = $ids.view1
    let step2 = $ids.view2
    let step3 = $ids.view3

    has (cli-all arrow $"($step1)-1" $step2) "arrows join whole frames" "an arrow can't start on a layer"
    has (cli-all arrow $step1 $step2 -color green) "ink, red for a failure or yellow for waiting" "arrows are ink, red or yellow"
    cli arrow $step1 $step2 -label "Email me a code"
    cli arrow $step2 $wrong -label "Wrong code" -color red -dashed
    cli arrow $step2 $step3 -label "Right code"
    cli arrow $wrong $step2 -label "Try again"

    let before = cli ls $project | box $step1
    let flow = cli new-section $page "Sign in flow" $"($step1),($step2),($step3),($wrong)" -as keep | field
    cli arrange $page flow -root $step1
    let first = cli ls $project
    cli arrange $page flow -root $step1
    check (cli ls $project) $first "a second arrange flow changes nothing"

    let listing = cli ls $project
    let box1 = $listing | box $step1
    let box2 = $listing | box $step2
    let box3 = $listing | box $step3
    let wrong_box = $listing | box $wrong
    check $box2.y $box1.y "steps share a row"
    check $box3.y $box1.y "a step's first ink arrow leads on, though a red one came first"
    is ($box2.x > $box1.x + 800) "each step is right of the one before"
    check $wrong_box.x $box2.x "a failure sits under the step it leaves"
    is ($wrong_box.y > $box2.y + $box2.h) "below it"
    check $"($box1.x) ($box1.y)" $"($before.x) ($before.y)" "the first step stays where it was"
    has (cli arrows $page) '"Try again" ink sides:left/left' "a way back up the column runs on the left"

    let up = cli new-view $board $sign_in -name "2b · Before" | field
    cli section $flow -add $up
    cli arrow $step2 $up -label "First time"
    cli arrange $page flow -root $step1 -above $up
    let listing = cli ls $project
    let up_box = $listing | box $up
    let box2 = $listing | box $step2
    check $up_box.x $box2.x "-above puts a branch in its step's column"
    is ($up_box.y + $up_box.h < $box2.y) "over it"

    let stats = cli note $page '# Results\n$ 41% | finish\n| Step | Drop |\n| Code | 20% |\n@ Start' -below $flow | field
    let tree = cli tree $stats
    has $tree '"Stat"' "a $ line makes a stat"
    has $tree '"Head"' "a table's first row is its head"
    has $tree '"Row"' "and the rest are rows"
    has $tree '"Marker"' "an @ line makes a marker pill"

    let pointer = cli point $"($step1)-1/($sign_in)-2" "The button says what happens next" | field
    let arrows = cli arrows $page
    has $arrows $"-> ($step1)-1/($sign_in)-2" "point joins the note to the layer"
    has $arrows "heads:dot" "ending in a dot"
    has (cli ls $project) $"pointer ($pointer)" "the pointer is listed as one"

    let pointer2 = cli point $"($step2)-2" "The title says what to do"
    has $pointer2 $"on ($step2)-1/($check_email)-2" "on a view, VIEW-N names layer N of the frame it shows"
    cli delete ($pointer2 | field)

    let findings = $"($step2)-1/($check_email)-2 | Pasting fills one box | Only the first box takes it | Spread a paste
    ($step1) | The limit is a surprise | Nothing says ten minutes | Say it
    "
    $findings | save --force $"($out)/findings.txt"
    cli new-findings $page $"($out)/findings.txt" -answer "Most people get in"
    cli new-findings $page $"($out)/findings.txt" -answer "Most people get in"
    let listing = cli ls $project
    check ($listing | lines | where { $in =~ '^ *disc ' } | length) 2 "new-findings again replaces the discs"
    check ($listing | count '"Findings"') 1 "and its list"
    has ("999 | x | y | z\n" | cli-all new-findings $page -) "999" "a finding on a missing frame is refused"

    let tall = cli new-frame $page Settings -w 800 -h 3000 -below $stats | field
    "<div style=\"padding: 40px; height: 400px\"><p>Settings</p></div>\n" | cli write $tall
    has (cli board $page -o $"($out)/empty.png") $"of empty space under its content: fit ($tall)" "board flags a frame far taller than its content"
    cli fit $tall
    check (cli ls $project | box $tall).h 400 "fit makes it as tall as its content"
    lacks (cli board $page -o $"($out)/fit.png") "empty space" "and board stops flagging it"

    "<div style=\"height: 2400px\"></div>\n" | cli write $step3
    cli fit $step3
    let listing = cli ls $project
    let flow_box = $listing | box $flow
    is (($listing | box $tall).y >= $flow_box.y + $flow_box.h + 120) "a section that grows pushes what's below it down"

    let title = cli title $page 'The board\n= It works' | field
    let listing = cli ls $project
    let title_y = $listing | y-of $'^ *title ($title) '
    let highest = $listing | top
    is ($title_y < $highest - 400 and $title_y > $highest - 1000) "the title sits 400 above everything"
    cli move $tall -x 0 -y -20000
    let title_y = cli ls $project | y-of $'^ *title ($title) '
    is ($title_y < -20400 and $title_y > -21000) "and follows when something moves above it"
    has (cli-all move $title -x 0 -y 0) "stays above everything" "the title isn't moved by hand"
    check (cli title $page 'The board, again' | field) $title "title again rewrites the one title"

    cli delete $step1
    lacks (cli arrows $page) "Email me a code" "deleting a frame deletes its arrows"
    lacks (cli ls $project) $"pointer ($pointer)" "and its pointers"
}

# What board flags about frames, and rows with a caption.
def --env checks [ids: record] {
    let project = $ids.project
    let sign_in = $ids.sign_in
    let welcome = $ids.welcome
    let page = $ids.board
    let step1 = $ids.view1

    let cut = cli new-frame $page "Long list" -w 800 -h 300 -below $step1 | field
    "<div style=\"padding: 40px; height: 700px; flex-shrink: 0; background: #eef2ff\"><p>Long list</p></div>\n" | cli write $cut
    let crop = cli new-frame $page "Cropped list" -w 800 -h 300 -below $cut -styles 'overflow: hidden' | field
    "<div style=\"padding: 40px; height: 700px; flex-shrink: 0; background: #eef2ff\"><p>Cropped list</p></div>\n" | cli write $crop
    let said = cli board $page -o $"($out)/cut.png"
    has $said $"cuts off its content 400 px past its bottom: fit ($cut)" "board flags a frame that cuts off its content"
    lacks $said $"fit ($crop)" "but not one written overflow: hidden"
    cli fit $cut
    lacks (cli board $page -o $"($out)/cut-fit.png") "cuts off" "and stops once it fits"

    let near1 = cli new-frame $page "Near A" -w 400 -h 400 -x 100000 -y 0 | field
    let near2 = cli new-frame $page "Near B" -w 400 -h 400 -x 100450 -y 0 | field
    has (cli board $page -o $"($out)/close.png") "apart: leave 120 or more" "board flags items too close to each other"
    cli move $near2 -right-of $near1
    let shown = cli board $page -o $"($out)/apart.png"
    lacks $shown "apart: leave" "and stops when move gives them room"
    has $shown $"share: [Open in Designobo]\(https://designobo.com/open/projects/($project)?frames=" "board ends with the link to share"
    cli delete $"($near1),($near2)"

    let row2 = cli new-view $page $"($sign_in),($welcome)" -name "Left|Right" -caption "A caption as wide as the row" -x 100000 -y 0
    let left = $row2 | field 2 1
    let right = $row2 | field 2 2
    cli move $right -right-of $left
    let listing = cli ls $project
    let left_box = $listing | box $left
    check (($listing | box $right).x - $left_box.x - $left_box.w) 240 "a row's wide caption doesn't push the next view away"
    cli delete $"($left),($right)"
}

# Views, pointers and arrows on a page with a title.
def --env round-four [ids: record] {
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
    check (($listing | box $view_b).x - $box_a.x - $box_a.w) 240 "a title doesn't push views apart"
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
    lacks $r4_listing $"frame ($view_b) " "delete takes ids an earlier one already took"
    has (cli-all delete $"($sign_in),999999") "no frame 999999" "delete checks every id first"
    has (cli ls $project) $"frame ($sign_in) " "and deletes nothing when one is missing"

    let row = cli new-view $r4 $"($check_email),($welcome)" -name "B|C"
    let view_b = $row | field 2 1
    let view_c = $row | field 2 2
    let wide_pointer = cli point $"($view_b)-2" "A pointer wide enough to reach the next view" | field
    let listing = cli ls $project
    let box_b = $listing | box $view_b
    let box_c = $listing | box $view_c
    is (($listing | y-of $'^ *pointer ($wide_pointer) ') < $box_b.y + $box_b.h) "a pointer stays beside its layer"
    is ($box_c.x > $box_b.x + $box_b.w + 720) "and pushes the next view right"
    cli delete-arrow (arrow-of $r4 $"($wide_pointer) ->")
    lacks (cli ls $project) $"pointer ($wide_pointer) " "delete-arrow takes a pointer's note too"

    let wrong_view = cli new-view $r4 $wrong_code -name Bw | field
    cli arrow $view_b $wrong_view -label Wrong -color red -dashed
    cli arrow $wrong_view $view_b -label Back
    cli arrow $view_b $view_c -label Right
    cli arrange $r4 flow -root $view_b
    has (cli arrows $r4) '"Back" ink sides:left/left' "arrange flow sends a way back up the left"
    cli edit-arrow (arrow-of $r4 '"Back"') -from-side right -to-side right
    cli edit-arrow (arrow-of $r4 '"Wrong"') -from-side right -to-side right
    has (cli board $r4 -o $"($out)/r4.png") "runs alongside" "board flags arrows that run side by side"
    cli edit-arrow (arrow-of $r4 '"Right"') -from-side left -to-side right
    has (cli board $r4 -o $"($out)/r4-own.png") "runs over its own frame" "board flags an arrow that runs over its own frame"
}

# What board says of screens that look alike, or are shown at different sizes.
def --env alike [ids: record] {
    let project = $ids.project
    let sign_in = $ids.sign_in
    let check_email = $ids.check_email
    let page = $ids.board

    let r6 = cli pages new $project "Look alike" -describe "Look alike." | field
    cli new-view $r6 $"($check_email),($check_email)" -name "Same A|Same B"
    has (cli board $r6 -o $"($out)/r6.png") "show exactly the same thing" "board flags frames that show the same thing"

    let r7 = cli pages new $project "Small change" -describe "Small change." | field
    let unticked = screen $page "Unticked" '<div style="padding: 40px"><p>Remember me</p><div style="width: 6px; height: 6px; background: #ffffff"></div></div>'
    let ticked = screen $page "Ticked" '<div style="padding: 40px"><p>Remember me</p><div style="width: 6px; height: 6px; background: #111111"></div></div>'
    let steps = cli new-view $r7 $"($unticked),($ticked)" -name "1 · Unticked|2 · Ticked"
    cli arrow ($steps | field 2 1) ($steps | field 2 2) -label Tick
    has (cli board $r7 -o $"($out)/r7.png") "no issues" "whole screens with a small change between them are fine"

    let r5 = cli pages new $project Scales -describe "Scales." | field
    cli new-view $r5 $sign_in
    cli new-view $r5 $check_email -scale 2
    has (cli board $r5 -o $"($out)/r5.png") "show their screens at 1×, 2×" "board flags views shown at different scales"

    let shot = cli new-frame $page Shot | field
    let html = $'<div id="($shot)-0" data-name="Shot" style="width: 400px; height: 300px; background-color: #ffffff; foo-bar: 1"></div>'
    ^sqlite3 $env.DESIGNOBO_DB $"update frames set html = '($html)' where id = ($shot)"
    check (cli-err rename $shot $"($shot)-0" "Renamed shot") "" "rename goes through a warning the frame already had"
    has (cli ls $project) '"Renamed shot"' "and renames it"
    has (cli-all write $shot '<div style="width: 10px; height: 10px; background-color: #fff; foo-bar: 1"></div>') "property is not supported" "a new box with that warning is still refused"
}

const parts = [flow checks round-four alike]

def --env "main part" [name: string] {
    let ids = open $"($out)/ids.nuon"
    match $name {
        flow => { flow $ids }
        checks => { checks $ids }
        round-four => { round-four $ids }
        alike => { alike $ids }
        _ => { error make {msg: $"no part ($name)"} }
    }
    exit (fails)
}

def main [] {
    take-locks [(checkout-lock board)] $script
    cd $repo
    rm -rf $out
    mkdir $out tmp
    $env.DESIGNOBO_FONTS = "offline"
    load-env (test-env 200)

    let db = "tmp/test-board.db"
    rm-db $db
    $env.DESIGNOBO_DB = $db
    cli seed
    let ids = set-up
    $ids | save $"($out)/ids.nuon"

    let results = $parts | par-each --keep-order {|part|
        let copy = $"tmp/test-board-($part).db"
        rm-db $copy
        ^cp -c $db $copy
        with-env {DESIGNOBO_DB: $copy} { ^$nu.current-exe --no-config-file $script part $part o+e>| complete }
    }
    for result in $results { print --no-newline $result.stdout }

    # A part that broke off exits with an error too, a negative one when a signal ended it.
    let failed = (fails) + ($results | get exit_code | math abs | math sum)
    if $failed > 0 {
        print $"($failed) failed"
        exit 1
    }
    print "all passed"
}
