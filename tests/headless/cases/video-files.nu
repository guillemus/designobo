use ../lib.nu *

# Dropped videos become frames, a moved file is found again, a lost one can be located, and what
# macOS can't play says so.
const clip = path self ../../fixtures/video/colours.mp4
const red = [[200 0 0] [255 60 60]]

def paths [] { open (db) | query db "SELECT DISTINCT path FROM frame_videos ORDER BY path" | get path }
def made [page: string] { sql "SELECT count(*) FROM frames WHERE page = ?" ($page | into int) }

start
cp $clip $"(out)/a & b.mp4"
"junk" | save --force --raw $"(out)/clip.webm"
let page = project Fuzz
cd (out)

let refused = cli add-image $page clip.webm
expect $refused "keep the original" "a webm isn't refused with what to do"
let f = frame $page F
expect (cli write $f '<video src="clip.webm"></video>') "keep the original"
expect (cli write $f '<video src="gone.mp4"></video>') "gone.mp4"
expect (cli write $f '<video src="https://x.test/a.mp4"></video>') "download it first"
expect (cli add-image $page "a & b.mp4" -w 160) "160x90" "add-image doesn't take a video"
cli delete $f | ignore

open-project Fuzz
steps $"dock:drop|(out)/a & b.mp4" wait:500 idle:5 fit idle:5 $"shot:(out)/dropped.png" | ignore
let added = made $page
if $added != 2 { fail $"a dropped video made ($added) frames in all, not 2" }
if (count-px $"(out)/dropped.png" $red.0 $red.1) < 5000 { fail "the dropped video's still isn't drawn" }
steps $"dock:drop|(out)/clip.webm" wait:300 $"shot:(out)/webm.png" | ignore
if (made $page) != 2 { fail "a webm was added" }

# Moved: its bookmark still finds it.
let last = sql "SELECT max(id) FROM frames" | into string
cli move $last -x 1000 -y 1000 | ignore
steps wait:700 fit wait:600 | ignore
mv $"(out)/a & b.mp4" $"(out)/moved.mp4"
steps window:blur wait:100 window:focus wait:200 $"video:($last)-1" wait:400 | ignore
expect (steps video-say) "playing" "a moved video wasn't found"

# Gone: the still stays, with a button to find it.
steps $"video:($last)-1" wait:100 | ignore
rm $"(out)/moved.mp4"
steps window:blur wait:100 window:focus wait:200 idle:5 $"shot:(out)/lost.png" | ignore
if (count-px $"(out)/lost.png" $red.0 $red.1) < 5000 { fail "a lost video lost its still" }
cp $clip $"(out)/found.mp4"
steps "click:@Locate…" wait:500 $"panel-pick:(out)/found.mp4" wait:1000 idle:5 | ignore
let now = paths
if $now != [$"(out)/found.mp4"] { fail $"locating it left ($now)" }
steps $"video:($last)-1" wait:300 | ignore
expect (steps video-say) "playing" "the located video doesn't play"

steps key:cmd+z wait:300 idle:5 | ignore
if $"(out)/found.mp4" in (paths) { fail "undo doesn't put the path back" }

cli delete $last | ignore
if (sql "SELECT count(*) FROM frame_videos WHERE frame = ?" ($last | into int)) != 0 { fail "the bookmark outlived its frame" }
