#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

out=build/test/board
rm -rf "$out" tmp/test-board.db*
mkdir -p "$out" tmp
export DESIGNOBO_DB=tmp/test-board.db DESIGNOBO_FONTS=offline
cli=${DESIGNOBO_BIN:-./build/designobo}
$cli seed >/dev/null

fails=0
check() {
	if [ "$1" = "$2" ]; then echo "ok   $3"; else
		printf 'FAIL %s\n  want: %s\n  got:  %s\n' "$3" "$2" "$1"
		fails=$((fails + 1))
	fi
}
has() { if grep -qF -- "$2" <<<"$1"; then echo "ok   $3"; else
	printf 'FAIL %s: no "%s" in\n%s\n' "$3" "$2" "$1"
	fails=$((fails + 1))
fi; }
lacks() { if grep -qF -- "$2" <<<"$1"; then
	printf 'FAIL %s: "%s" in\n%s\n' "$3" "$2" "$1"
	fails=$((fails + 1))
else echo "ok   $3"; fi; }
id() { awk '{print $2; exit}'; }
count() { grep -cF -- "$2" <<<"$1" || true; }
box() { $cli ls "$proj" | grep -E "^ *(frame|section|marker|title|note) $1 " | grep -oE '[0-9]+x[0-9]+ at -?[0-9]+,-?[0-9]+' | tr ',x' '  ' | awk '{print $4, $5, $1, $2}'; }

proj=$($cli new-project Board | awk '{print $2}' | tr -d ,)
page=$($cli pages "$proj" | id)

screen() {
	local f
	f=$($cli new-frame "$page" "$1" -w 800 -h 600 "${@:3}" | id)
	echo "$2" | $cli write "$f" >/dev/null
	echo "$f"
}
o1=$(screen "1 · Sign in" '<div style="padding: 40px"><p>Sign in</p><div data-name="Send" style="width: 200px; height: 48px; background: #111"></div></div>')
o2=$(screen "2 · Check email" '<div style="padding: 40px"><p data-name="Title">Check your email</p></div>')
o3=$(screen "3 · Welcome" '<div style="padding: 40px"><p>Welcome</p></div>')
o2a=$(screen "2a · Wrong code" '<div style="padding: 40px"><p data-name="Title">That code didn'"'"'t match</p></div>')

board=$($cli pages new "$proj" Board | id)
check "$($cli pages new "$proj" Spare)" "page $((board + 1)) \"Spare\"" "pages new prints just the page"
row=$($cli new-view "$board" "$o1,$o2,$o3")
check "$(wc -l <<<"$row" | tr -d ' ')" "3" "new-view makes a view per frame"
v1=$(sed -n 1p <<<"$row" | awk '{print $2}')
v2=$(sed -n 2p <<<"$row" | awk '{print $2}')
v3=$(sed -n 3p <<<"$row" | awk '{print $2}')
has "$($cli pages "$proj")" "page $board \"Board\" 3 frames" "on the board page, not the screens' page"
has "$($cli html "$v1")" "<N1SignIn id=\"$v1-1\" of=\"$o1-0\"" "a view places its frame, a digit name as an N tag"
has "$row" "\"1 · Sign in · view\"" "and doesn't take its frame's name"
wrong=$($cli new-view "$board" "$o2a" -name "2a · Wrong code" -below "$v2" | id)
has "$($cli tree "$wrong")" "That code didn't match" "a view draws its frame's look"
has "$($cli new-view "$board" "$o2@wrong" 2>&1 || true)" 'is not a frame id' "FRAME@STATE is refused"
has "$($cli new-view "$board" "$o1" -below "$o2" 2>&1 || true)" "no frame $o2 on page $board" "a view is placed beside frames on its own page"
pair=$($cli new-view "$board" "$o2,$o2a" -crop 0,0,400,200 -scale 2 -name "Before|After" -caption "The title changes" -below "$wrong")
has "$pair" '"Before", 800x400' "-crop and -scale size the views"
has "$pair" '"After", 800x400' "with the same crop for each"
has "$($cli ls "$proj")" "caption of $(id <<<"$pair")" "-caption goes under the row"
has "$($cli new-view "$board" "$o1,$o2" -name "Only one" 2>&1 || true)" "-name has 1 names for 2 views" "-name needs a name per view"
has "$($cli delete "$(id <<<"$pair")")" "and 1 notes on it" "delete says what it deleted"
$cli delete "$(sed -n 2p <<<"$pair" | awk '{print $2}')" >/dev/null
has "$($cli ls Board)" "project $proj \"Board\"" "ls takes a project's name"
has "$($cli arrange "$board" row "$v1,$v2" -gap 50 2>&1 || true)" "spacing is automatic" "-gap is refused"

page=$board
s1=$v1 s2=$v2 s3=$v3
has "$($cli arrow "$s1-1" "$s2" 2>&1 || true)" "arrows join whole frames" "an arrow can't start on a layer"
has "$($cli arrow "$s1" "$s2" -color green 2>&1 || true)" "ink, red for a failure or yellow for waiting" "arrows are ink, red or yellow"
$cli arrow "$s1" "$s2" -label "Email me a code" >/dev/null
$cli arrow "$s2" "$wrong" -label "Wrong code" -color red -dashed >/dev/null
$cli arrow "$s2" "$s3" -label "Right code" >/dev/null
$cli arrow "$wrong" "$s2" -label "Try again" >/dev/null
read -r x1_before y1_before _ _ <<<"$(box "$s1")"
flow=$($cli new-section "$page" "Sign in flow" "$s1,$s2,$s3,$wrong" -as keep | id)
$cli arrange "$page" flow -root "$s1" >/dev/null
first=$($cli ls "$proj")
$cli arrange "$page" flow -root "$s1" >/dev/null
again=$($cli ls "$proj")
check "$again" "$first" "a second arrange flow changes nothing"
read -r x1 y1 _ _ <<<"$(box "$s1")"
read -r x2 y2 w2 h2 <<<"$(box "$s2")"
read -r x3 y3 _ _ <<<"$(box "$s3")"
read -r xw yw _ _ <<<"$(box "$wrong")"
check "$y2" "$y1" "steps share a row"
check "$y3" "$y1" "a step's first ink arrow leads on, though a red one came first"
check "$((x2 > x1 + 800))" "1" "each step is right of the one before"
check "$xw" "$x2" "a failure sits under the step it leaves"
check "$((yw > y2 + h2))" "1" "below it"
check "$x1 $y1" "$x1_before $y1_before" "the first step stays where it was"
has "$($cli arrows "$page")" '"Try again" ink sides:left/left' "a way back up the column runs on the left"
has "$($cli board "$page" -o "$out/flow.png" 2>/dev/null)" "is a step with no caption: caption $s1" "board asks for a caption under each step"
up=$($cli new-view "$board" "$o1" -name "2b · Before" | id)
$cli section "$flow" -add "$up" >/dev/null
$cli arrow "$s2" "$up" -label "First time" >/dev/null
$cli arrange "$page" flow -root "$s1" -above "$up" >/dev/null
read -r xu yu _ hu <<<"$(box "$up")"
read -r _ y2 _ _ <<<"$(box "$s2")"
check "$xu" "$x2" "-above puts a branch in its step's column"
check "$((yu + hu < y2))" "1" "over it"

stats=$($cli note "$page" '# Results\n$ 41% | finish\n| Step | Drop |\n| Code | 20% |\n@ Start' -below "$flow" | id)
tree=$($cli tree "$stats")
has "$tree" '"Stat"' "a \$ line makes a stat"
has "$tree" '"Head"' "a table's first row is its head"
has "$tree" '"Row"' "and the rest are rows"
has "$tree" '"Marker"' "an @ line makes a marker pill"

ptr=$($cli point "$s1-1/$o1-2" "The button says what happens next" | id)
arrows=$($cli arrows "$page")
has "$arrows" "-> $s1-1/$o1-2" "point joins the note to the layer"
has "$arrows" "heads:dot" "ending in a dot"
has "$($cli ls "$proj")" "pointer $ptr" "the pointer is listed as one"
ptr2=$($cli point "$s2-2" "The title says what to do")
has "$ptr2" "on $s2-1/$o2-2" "on a view, VIEW-N names layer N of the frame it shows"
$cli delete "$(id <<<"$ptr2")" >/dev/null

printf '%s | Pasting fills one box | Only the first box takes it | Spread a paste\n%s | The limit is a surprise | Nothing says ten minutes | Say it\n' "$s2-1/$o2-2" "$s1" >"$out/findings.txt"
$cli new-findings "$page" "$out/findings.txt" -answer "Most people get in" >/dev/null
$cli new-findings "$page" "$out/findings.txt" -answer "Most people get in" >/dev/null
listing=$($cli ls "$proj")
check "$(grep -cE '^ *disc ' <<<"$listing")" "2" "new-findings again replaces the discs"
check "$(count "$listing" '"Findings"')" "1" "and its list"
has "$($cli new-findings "$page" - <<<"999 | x | y | z" 2>&1 || true)" "999" "a finding on a missing frame is refused"

tall=$($cli new-frame "$page" "Settings" -w 800 -h 3000 -below "$stats" | id)
echo '<div style="padding: 40px; height: 400px"><p>Settings</p></div>' | $cli write "$tall" >/dev/null
has "$($cli board "$page" -o "$out/empty.png" 2>/dev/null)" "of empty space under its content: fit $tall" "board flags a frame far taller than its content"
$cli fit "$tall" >/dev/null
read -r _ _ _ th <<<"$(box "$tall")"
check "$th" "400" "fit makes it as tall as its content"
lacks "$($cli board "$page" -o "$out/fit.png" 2>/dev/null)" "empty space" "and board stops flagging it"

cut=$($cli new-frame "$page" "Long list" -w 800 -h 300 -below "$tall" | id)
echo '<div style="padding: 40px; height: 700px; background: #eef2ff"><p>Long list</p></div>' | $cli write "$cut" >/dev/null
crop=$($cli new-frame "$page" "Cropped list" -w 800 -h 300 -below "$cut" -styles 'overflow: hidden' | id)
echo '<div style="padding: 40px; height: 700px; background: #eef2ff"><p>Cropped list</p></div>' | $cli write "$crop" >/dev/null
said=$($cli board "$page" -o "$out/cut.png" 2>/dev/null)
has "$said" "cuts off its content 400 px past its bottom: fit $cut" "board flags a frame that cuts off its content"
lacks "$said" "fit $crop" "but not one written overflow: hidden"
$cli fit "$cut" >/dev/null
lacks "$($cli board "$page" -o "$out/cut-fit.png" 2>/dev/null)" "cuts off" "and stops once it fits"

near1=$($cli new-frame "$page" "Near A" -w 400 -h 400 -x 100000 -y 0 | id)
near2=$($cli new-frame "$page" "Near B" -w 400 -h 400 -x 100450 -y 0 | id)
has "$($cli board "$page" -o "$out/close.png" 2>/dev/null)" "apart: leave 120 or more" "board flags items too close to each other"
$cli move "$near2" -right-of "$near1" >/dev/null
shown=$($cli board "$page" -o "$out/apart.png" 2>/dev/null)
lacks "$shown" "apart: leave" "and stops when move gives them room"
has "$shown" "share: [Open in Designobo](https://designobo.com/app/open?project=$proj&frames=" "board ends with the link to share"
$cli delete "$near1,$near2" >/dev/null
row2=$($cli new-view "$page" "$o1,$o3" -name "Left|Right" -caption "A caption as wide as the row" -x 100000 -y 0)
l=$(sed -n 1p <<<"$row2" | awk '{print $2}') r=$(sed -n 2p <<<"$row2" | awk '{print $2}')
$cli move "$r" -right-of "$l" >/dev/null
read -r lx _ lw _ <<<"$(box "$l")"
read -r rx _ _ _ <<<"$(box "$r")"
check "$((rx - lx - lw))" "240" "a row's wide caption doesn't push the next view away"
$cli delete "$l,$r" >/dev/null

echo '<div style="height: 2400px"></div>' | $cli write "$s3" >/dev/null
$cli fit "$s3" >/dev/null
read -r _ fy _ fh <<<"$(box "$flow")"
read -r _ ty _ _ <<<"$(box "$tall")"
check "$((ty >= fy + fh + 120))" "1" "a section that grows pushes what's below it down"

title=$($cli title "$page" 'The board\n= It works' | id)
top() { $cli ls "$proj" | grep -E "^ *(frame|section|note|marker|pointer|disc) " | grep -oE ' at -?[0-9]+,-?[0-9]+' | tr ',' ' ' | awk '{print $3}' | sort -n | head -1; }
ypos() { $cli ls "$proj" | grep -E "^ *title $1 " | grep -oE ' at -?[0-9]+,-?[0-9]+' | tr ',' ' ' | awk '{print $3}'; }
ty=$(ypos "$title")
check "$((ty < $(top) - 400 && ty > $(top) - 1000))" "1" "the title sits 400 above everything"
$cli move "$tall" -x 0 -y -20000 >/dev/null
ty=$(ypos "$title")
check "$((ty < -20400 && ty > -21000))" "1" "and follows when something moves above it"
has "$($cli move "$title" -x 0 -y 0 2>&1 || true)" "stays above everything" "the title isn't moved by hand"
check "$($cli title "$page" 'The board, again' | id)" "$title" "title again rewrites the one title"

$cli delete "$s1" >/dev/null
arrows=$($cli arrows "$page")
lacks "$arrows" "Email me a code" "deleting a frame deletes its arrows"
lacks "$($cli ls "$proj")" "pointer $ptr" "and its pointers"

r4=$($cli pages new "$proj" R4 | id)
$cli title "$r4" 'Round four' >/dev/null
row=$($cli new-view "$r4" "$o1,$o2,$o3" -name "A|B|C" -caption "Three")
a=$(sed -n 1p <<<"$row" | id)
b=$(sed -n 2p <<<"$row" | id)
c=$(sed -n 3p <<<"$row" | id)
read -r ax _ aw _ <<<"$(box "$a")"
read -r bx _ _ _ <<<"$(box "$b")"
check "$((bx - ax - aw))" "240" "a title doesn't push views apart"
cap=$($cli ls "$proj" | grep -E "^ *note [0-9]+ .*caption of $a" | awk '{print $2}')
$cli delete "$a,$b,$c,$cap" >/dev/null
lacks "$($cli ls "$proj" | sed -n "/page $r4 /,/^page /p")" "frame $b " "delete takes ids an earlier one already took"
has "$($cli delete "$o1,999999" 2>&1 || true)" "no frame 999999" "delete checks every id first"
has "$($cli ls "$proj")" "frame $o1 " "and deletes nothing when one is missing"
row=$($cli new-view "$r4" "$o2,$o3" -name "B|C")
b=$(sed -n 1p <<<"$row" | id)
c=$(sed -n 2p <<<"$row" | id)
p1=$($cli point "$b-2" "A pointer wide enough to reach the next view" | id)
read -r bx by bw bh <<<"$(box "$b")"
read -r cx _ _ _ <<<"$(box "$c")"
py=$($cli ls "$proj" | grep -E "^ *pointer $p1 " | grep -oE ' at -?[0-9]+,-?[0-9]+' | tr ',' ' ' | awk '{print $3}')
check "$((py < by + bh))" "1" "a pointer stays beside its layer"
check "$((cx > bx + bw + 720))" "1" "and pushes the next view right"
pa=$($cli arrows "$r4" | grep -F "$p1 ->" | awk '{print $2}')
$cli delete-arrow "$pa" >/dev/null
lacks "$($cli ls "$proj")" "pointer $p1 " "delete-arrow takes a pointer's note too"
w=$($cli new-view "$r4" "$o2a" -name "Bw" | id)
$cli arrow "$b" "$w" -label "Wrong" -color red -dashed >/dev/null
$cli arrow "$w" "$b" -label "Back" >/dev/null
$cli arrow "$b" "$c" -label "Right" >/dev/null
$cli arrange "$r4" flow -root "$b" >/dev/null
has "$($cli arrows "$r4")" '"Back" ink sides:left/left' "arrange flow sends a way back up the left"
$cli edit-arrow "$($cli arrows "$r4" | grep -F '"Back"' | awk '{print $2}')" -from-side right -to-side right >/dev/null
$cli edit-arrow "$($cli arrows "$r4" | grep -F '"Wrong"' | awk '{print $2}')" -from-side right -to-side right >/dev/null
has "$($cli board "$r4" -o "$out/r4.png")" "runs alongside" "board flags arrows that run side by side"
$cli edit-arrow "$($cli arrows "$r4" | grep -F '"Right"' | awk '{print $2}')" -from-side left -to-side right >/dev/null
has "$($cli board "$r4" -o "$out/r4-own.png")" "runs over its own frame" "board flags an arrow that runs over its own frame"

r6=$($cli pages new "$proj" "Look alike" | id)
same=$($cli new-view "$r6" "$o2,$o2" -name "Same A|Same B")
has "$($cli board "$r6" -o "$out/r6.png")" "look the same with the whole page on screen" "board flags frames that look the same"

r5=$($cli pages new "$proj" "Scales" | id)
$cli new-view "$r5" "$o1" >/dev/null
$cli new-view "$r5" "$o2" -scale 2 >/dev/null
has "$($cli board "$r5" -o "$out/r5.png")" "show their screens at 1×, 2×" "board flags views shown at different scales"

shot=$($cli new-frame "$page" "Shot" | id)
sqlite3 "$DESIGNOBO_DB" "update frames set html = '<div id=\"$shot-0\" data-name=\"Shot\" style=\"width: 400px; height: 300px; background-color: #ffffff; mix-blend-mode: multiply\"></div>' where id = $shot"
check "$($cli rename "$shot" "$shot-0" "Renamed shot" 2>&1 >/dev/null || true)" "" "rename goes through a warning the frame already had"
has "$($cli ls "$proj")" "\"Renamed shot\"" "and renames it"
has "$($cli write "$shot" '<div style="width: 10px; height: 10px; background-color: #fff; mix-blend-mode: multiply"></div>' 2>&1 || true)" "blend modes are not supported" "a new box with that warning is still refused"

if [ "$fails" -gt 0 ]; then
	echo "$fails failed"
	exit 1
fi
echo "all passed"
