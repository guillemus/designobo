use ../lib.nu *

# Links agents write in notes, to frames and web pages.
start
let page = project Notes
let plan = frame $page "The <plan>"
let text = $"# About [docs]\(https://x.dev/a_\(b\)?c=1&d=2\)\nSee [[($plan)]], [it]\(designobo:::($plan)\) or [1]\(above\) & [[no]]\n- [mail]\(mailto:a@x.dev\)"
let note = cli note $page $text | id note
let html = cli html $note
let style = 'style="color: #4078e8; text-decoration: underline"'
expect $html ('About <a href="https://x.dev/a_(b)?c=1&amp;d=2" ' + $style + '>docs</a>') "a web link in a title"
expect $html $':($page):($plan)" ($style)>The &lt;plan&gt;</a>, ' "[[ID]] isn't a link by the frame's name"
expect $html $':($page):($plan)" ($style)>it</a> or [1]' "a link to a reference"
expect $html '[1](above) &amp; [[no]]' "brackets that are no link changed"
expect $html $'<a href="mailto:a@x.dev" ($style)>mail</a>' "a mail link"
expect (sql "SELECT name FROM frames WHERE id = ?" ($note | into int)) "About docs" "the note's name has its link's address"
if (sql "SELECT count(*) FROM frame_links WHERE target = ?" ($plan | into int)) != 1 { fail "the link isn't in frame_links" }

expect (cli note $page "See [[99999]]") "no frame 99999 to link to" "a link to a missing frame was accepted"
if (sql "SELECT count(*) FROM frames WHERE kind = 'note'") != 1 { fail "a refused note left a frame" }

# Links in a screen are part of the design: a click selects there.
cli write $plan '<div style="background: #fff; padding: 40px"><p style="font-size: 60px"><a href="https://x.dev">Go</a></p></div>' | ignore
open-project Notes
steps $"camon:($plan)-0,1" idle deselect click:590,375 idle | ignore
expect-not (steps status) "Opens" "a click on a link of a screen opened it"
expect (steps status) $"selection: ($plan)-" "a click on a link of a screen didn't select"
