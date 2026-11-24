#!/usr/bin/env nu
use lib.nu *

const repo = path self ..
cd $repo
let out = "build/test/board"
rm -rf $out
rm-db tmp/test-board.db
mkdir $out tmp
$env.DESIGNOBO_DB = "tmp/test-board.db"
$env.DESIGNOBO_FONTS = "offline"
cli seed

def box [item: string]: string -> record {
    let found = lines | where { $in =~ ('^ *(frame|section|marker|title|note) ' + $item + ' ') } | get 0?
    | default "" | parse -r '(?<w>\d+)x(?<h>\d+) at (?<x>-?\d+),(?<y>-?\d+)'
    if ($found | is-empty) { return {x: null, y: null, w: null, h: null} }
    $found.0 | into int w h x y
}

def y-of [pattern: string]: string -> int {
    lines | where { $in =~ $pattern } | get 0? | default "" | parse -r ' at -?\d+,(?<y>-?\d+)' | get y.0 | into int
}

def count [needle: string]: string -> int { lines | where { str contains $needle } | length }

def arrow-of [page: string, needle: string] { cli arrows $page | lines | where { str contains $needle } | get 0? | default "" | field }

def screen [page: string, name: string, html: string] {
    let f = cli new-frame $page $name -w 800 -h 600 | field
    $"($html)\n" | cli write $f
    $f
}

let proj = cli new-project Board | field | str trim -c ','
let page = cli pages $proj | field

let o1 = screen $page "1 · Sign in" '<div style="padding: 40px"><p>Sign in</p><div data-name="Send" style="width: 200px; height: 48px; background: #111"></div></div>'
let o2 = screen $page "2 · Check email" '<div style="padding: 40px"><p data-name="Title">Check your email</p></div>'
let o3 = screen $page "3 · Welcome" '<div style="padding: 40px"><p>Welcome</p></div>'
let o2a = screen $page "2a · Wrong code" `<div style="padding: 40px"><p data-name="Title">That code didn't match</p></div>`

let board = cli pages new $proj Board | field
check (cli pages new $proj Spare) $'page (($board | into int) + 1) "Spare"' "pages new prints just the page"
let row = cli new-view $board $"($o1),($o2),($o3)"
check ($row | lines | length) 3 "new-view makes a view per frame"
let v1 = $row | field 2 1
let v2 = $row | field 2 2
let v3 = $row | field 2 3
has (cli pages $proj) $'page ($board) "Board" 3 frames' "on the board page, not the screens' page"
has (cli html $v1) $'<N1SignIn id="($v1)-1" of="($o1)-0"' "a view places its frame, a digit name as an N tag"
has $row '"1 · Sign in · view"' "and doesn't take its frame's name"
let wrong = cli new-view $board $o2a -name "2a · Wrong code" -below $v2 | field
has (cli tree $wrong) "That code didn't match" "a view draws its frame's look"
has (cli-all new-view $board $"($o2)@wrong") 'is not a frame id' "FRAME@STATE is refused"
has (cli-all new-view $board $o1 -below $o2) $"no frame ($o2) on page ($board)" "a view is placed beside frames on its own page"
let pair = cli new-view $board $"($o2),($o2a)" -crop 0,0,400,200 -scale 2 -name "Before|After" -caption "The title changes" -below $wrong
has $pair '"Before", 800x400' "-crop and -scale size the views"
has $pair '"After", 800x400' "with the same crop for each"
has (cli ls $proj) $"caption of ($pair | field)" "-caption goes under the row"
has (cli-all new-view $board $"($o1),($o2)" -name "Only one") "-name has 1 names for 2 views" "-name needs a name per view"
has (cli delete ($pair | field)) "and 1 notes on it" "delete says what it deleted"
cli delete ($pair | field 2 2)
has (cli ls Board) $'project ($proj) "Board"' "ls takes a project's name"
has (cli-all arrange $board row $"($v1),($v2)" -gap 50) "spacing is automatic" "-gap is refused"

let page = $board
let s1 = $v1
let s2 = $v2
let s3 = $v3
has (cli-all arrow $"($s1)-1" $s2) "arrows join whole frames" "an arrow can't start on a layer"
has (cli-all arrow $s1 $s2 -color green) "ink, red for a failure or yellow for waiting" "arrows are ink, red or yellow"
cli arrow $s1 $s2 -label "Email me a code"
cli arrow $s2 $wrong -label "Wrong code" -color red -dashed
cli arrow $s2 $s3 -label "Right code"
cli arrow $wrong $s2 -label "Try again"
let before = cli ls $proj | box $s1
let flow = cli new-section $page "Sign in flow" $"($s1),($s2),($s3),($wrong)" -as keep | field
cli arrange $page flow -root $s1
let first = cli ls $proj
cli arrange $page flow -root $s1
check (cli ls $proj) $first "a second arrange flow changes nothing"
let listing = cli ls $proj
let b1 = $listing | box $s1
let b2 = $listing | box $s2
let b3 = $listing | box $s3
let bw = $listing | box $wrong
check $b2.y $b1.y "steps share a row"
check $b3.y $b1.y "a step's first ink arrow leads on, though a red one came first"
is ($b2.x > $b1.x + 800) "each step is right of the one before"
check $bw.x $b2.x "a failure sits under the step it leaves"
is ($bw.y > $b2.y + $b2.h) "below it"
check $"($b1.x) ($b1.y)" $"($before.x) ($before.y)" "the first step stays where it was"
has (cli arrows $page) '"Try again" ink sides:left/left' "a way back up the column runs on the left"
has (cli board $page -o $"($out)/flow.png") $"is a step with no caption: caption ($s1)" "board asks for a caption under each step"
let up = cli new-view $board $o1 -name "2b · Before" | field
cli section $flow -add $up
cli arrow $s2 $up -label "First time"
cli arrange $page flow -root $s1 -above $up
let listing = cli ls $proj
let bu = $listing | box $up
let b2 = $listing | box $s2
check $bu.x $b2.x "-above puts a branch in its step's column"
is ($bu.y + $bu.h < $b2.y) "over it"

let stats = cli note $page '# Results\n$ 41% | finish\n| Step | Drop |\n| Code | 20% |\n@ Start' -below $flow | field
let tree = cli tree $stats
has $tree '"Stat"' "a $ line makes a stat"
has $tree '"Head"' "a table's first row is its head"
has $tree '"Row"' "and the rest are rows"
has $tree '"Marker"' "an @ line makes a marker pill"

let ptr = cli point $"($s1)-1/($o1)-2" "The button says what happens next" | field
let arrows = cli arrows $page
has $arrows $"-> ($s1)-1/($o1)-2" "point joins the note to the layer"
has $arrows "heads:dot" "ending in a dot"
has (cli ls $proj) $"pointer ($ptr)" "the pointer is listed as one"
let ptr2 = cli point $"($s2)-2" "The title says what to do"
has $ptr2 $"on ($s2)-1/($o2)-2" "on a view, VIEW-N names layer N of the frame it shows"
cli delete ($ptr2 | field)

let findings = $"($s2)-1/($o2)-2 | Pasting fills one box | Only the first box takes it | Spread a paste
($s1) | The limit is a surprise | Nothing says ten minutes | Say it
"
$findings | save --force $"($out)/findings.txt"
cli new-findings $page $"($out)/findings.txt" -answer "Most people get in"
cli new-findings $page $"($out)/findings.txt" -answer "Most people get in"
let listing = cli ls $proj
check ($listing | lines | where { $in =~ '^ *disc ' } | length) 2 "new-findings again replaces the discs"
check ($listing | count '"Findings"') 1 "and its list"
has ("999 | x | y | z\n" | cli-all new-findings $page -) "999" "a finding on a missing frame is refused"

let tall = cli new-frame $page Settings -w 800 -h 3000 -below $stats | field
"<div style=\"padding: 40px; height: 400px\"><p>Settings</p></div>\n" | cli write $tall
has (cli board $page -o $"($out)/empty.png") $"of empty space under its content: fit ($tall)" "board flags a frame far taller than its content"
cli fit $tall
check (cli ls $proj | box $tall).h 400 "fit makes it as tall as its content"
lacks (cli board $page -o $"($out)/fit.png") "empty space" "and board stops flagging it"

let cut = cli new-frame $page "Long list" -w 800 -h 300 -below $tall | field
"<div style=\"padding: 40px; height: 700px; background: #eef2ff\"><p>Long list</p></div>\n" | cli write $cut
let crop = cli new-frame $page "Cropped list" -w 800 -h 300 -below $cut -styles 'overflow: hidden' | field
"<div style=\"padding: 40px; height: 700px; background: #eef2ff\"><p>Cropped list</p></div>\n" | cli write $crop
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
has $shown $"share: [Open in Designobo]\(https://designobo.com/app/open?project=($proj)&frames=" "board ends with the link to share"
cli delete $"($near1),($near2)"
let row2 = cli new-view $page $"($o1),($o3)" -name "Left|Right" -caption "A caption as wide as the row" -x 100000 -y 0
let l = $row2 | field 2 1
let r = $row2 | field 2 2
cli move $r -right-of $l
let listing = cli ls $proj
let bl = $listing | box $l
check (($listing | box $r).x - $bl.x - $bl.w) 240 "a row's wide caption doesn't push the next view away"
cli delete $"($l),($r)"

"<div style=\"height: 2400px\"></div>\n" | cli write $s3
cli fit $s3
let listing = cli ls $proj
let bf = $listing | box $flow
is (($listing | box $tall).y >= $bf.y + $bf.h + 120) "a section that grows pushes what's below it down"

let title = cli title $page 'The board\n= It works' | field
def top []: string -> int {
    lines | where { $in =~ '^ *(frame|section|note|marker|pointer|disc) ' } | parse -r ' at -?\d+,(?<y>-?\d+)' | get y | into int | math min
}
let listing = cli ls $proj
let ty = $listing | y-of $'^ *title ($title) '
let highest = $listing | top
is ($ty < $highest - 400 and $ty > $highest - 1000) "the title sits 400 above everything"
cli move $tall -x 0 -y -20000
let ty = cli ls $proj | y-of $'^ *title ($title) '
is ($ty < -20400 and $ty > -21000) "and follows when something moves above it"
has (cli-all move $title -x 0 -y 0) "stays above everything" "the title isn't moved by hand"
check (cli title $page 'The board, again' | field) $title "title again rewrites the one title"

cli delete $s1
lacks (cli arrows $page) "Email me a code" "deleting a frame deletes its arrows"
lacks (cli ls $proj) $"pointer ($ptr)" "and its pointers"

let r4 = cli pages new $proj R4 | field
cli title $r4 'Round four'
let row = cli new-view $r4 $"($o1),($o2),($o3)" -name "A|B|C" -caption Three
let a = $row | field 2 1
let b = $row | field 2 2
let c = $row | field 2 3
let listing = cli ls $proj
let ba = $listing | box $a
check (($listing | box $b).x - $ba.x - $ba.w) 240 "a title doesn't push views apart"
let cap = $listing | lines | where { $in =~ $'^ *note \d+ .*caption of ($a)' } | get 0? | default "" | field
cli delete $"($a),($b),($c),($cap)"
let r4ls = cli ls $proj | lines | skip until { str contains $"page ($r4) " }
let r4ls = $r4ls | take 1 | append ($r4ls | skip 1 | take until { str starts-with "page " }) | str join "\n"
lacks $r4ls $"frame ($b) " "delete takes ids an earlier one already took"
has (cli-all delete $"($o1),999999") "no frame 999999" "delete checks every id first"
has (cli ls $proj) $"frame ($o1) " "and deletes nothing when one is missing"
let row = cli new-view $r4 $"($o2),($o3)" -name "B|C"
let b = $row | field 2 1
let c = $row | field 2 2
let p1 = cli point $"($b)-2" "A pointer wide enough to reach the next view" | field
let listing = cli ls $proj
let bb = $listing | box $b
let bc = $listing | box $c
is (($listing | y-of $'^ *pointer ($p1) ') < $bb.y + $bb.h) "a pointer stays beside its layer"
is ($bc.x > $bb.x + $bb.w + 720) "and pushes the next view right"
cli delete-arrow (arrow-of $r4 $"($p1) ->")
lacks (cli ls $proj) $"pointer ($p1) " "delete-arrow takes a pointer's note too"
let w = cli new-view $r4 $o2a -name Bw | field
cli arrow $b $w -label Wrong -color red -dashed
cli arrow $w $b -label Back
cli arrow $b $c -label Right
cli arrange $r4 flow -root $b
has (cli arrows $r4) '"Back" ink sides:left/left' "arrange flow sends a way back up the left"
cli edit-arrow (arrow-of $r4 '"Back"') -from-side right -to-side right
cli edit-arrow (arrow-of $r4 '"Wrong"') -from-side right -to-side right
has (cli board $r4 -o $"($out)/r4.png") "runs alongside" "board flags arrows that run side by side"
cli edit-arrow (arrow-of $r4 '"Right"') -from-side left -to-side right
has (cli board $r4 -o $"($out)/r4-own.png") "runs over its own frame" "board flags an arrow that runs over its own frame"

let r6 = cli pages new $proj "Look alike" | field
cli new-view $r6 $"($o2),($o2)" -name "Same A|Same B"
has (cli board $r6 -o $"($out)/r6.png") "look the same with the whole page on screen" "board flags frames that look the same"

let r5 = cli pages new $proj Scales | field
cli new-view $r5 $o1
cli new-view $r5 $o2 -scale 2
has (cli board $r5 -o $"($out)/r5.png") "show their screens at 1×, 2×" "board flags views shown at different scales"

let shot = cli new-frame $page Shot | field
let html = $'<div id="($shot)-0" data-name="Shot" style="width: 400px; height: 300px; background-color: #ffffff; mix-blend-mode: multiply"></div>'
^sqlite3 $env.DESIGNOBO_DB $"update frames set html = '($html)' where id = ($shot)"
check (cli-err rename $shot $"($shot)-0" "Renamed shot") "" "rename goes through a warning the frame already had"
has (cli ls $proj) '"Renamed shot"' "and renames it"
has (cli-all write $shot '<div style="width: 10px; height: 10px; background-color: #fff; mix-blend-mode: multiply"></div>') "blend modes are not supported" "a new box with that warning is still refused"

if (fails) > 0 {
    print $"(fails) failed"
    exit 1
}
print "all passed"
