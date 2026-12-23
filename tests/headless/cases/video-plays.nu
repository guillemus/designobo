use ../lib.nu *

# A <video> keeps its file where it is and plays in its still's place: red for a second, lime for
# one, then blue. One plays at a time, it stops off screen, and nothing redraws once it's paused.
const clip = path self ../../fixtures/video/colours.mp4
const red = [[200 0 0] [255 60 60]]
const lime = [[0 200 0] [90 255 90]]
const blue = [[0 0 200] [60 60 255]]

def drawn [file: string, colour] { count-px $file $colour.0 $colour.1 }
def said [] { steps video-say }
def frames [] { steps status | parse -r '(?<n>\d+) frames' | get n.0? | default "0" | into int }
def position [] { said | parse -r 'at (?<at>[\d.]+) of' | get at.0? | default "-1" | into float }

start
cp $clip $"(out)/one.mp4"
cp $clip $"(out)/two.mp4"
let page = project Fuzz
let a = frame $page A 480 270
cd (out)
cli write $a '<video data-name="One" src="one.mp4" style="width: 480px"></video>' | ignore
let b = frame $page B 480 270
cli write $b $'<video data-name="Two" src="(out)/two.mp4" style="width: 480px"></video>' | ignore

let html = cli html $a
expect $html $'src="(out)/one.mp4"' "the video's path isn't absolute"
expect-not $html "poster" "the still is in the html"
expect $html "aspect-ratio: 320 / 180" "the video doesn't keep its shape"
let stored = sql "SELECT length(still) FROM videos JOIN frame_videos USING (path) WHERE frame = ?" $a
if $stored == 0 or $stored > 20000 { fail $"more than a still was stored: ($stored) bytes" }

open-project Fuzz
steps "click:@Play video" wait:300 $"shot:(out)/start.png"
expect (said) "playing" "a click on the button didn't play the video"
expect-not (steps status) $"selection: ($a)" "the button selected the frame"
steps wait:1100 $"shot:(out)/playing.png" | ignore
if (drawn $"(out)/playing.png" $lime) < 5000 { fail "the playing frame isn't on the canvas" }

# Its bar shows under the pointer, which is still on it.
let playing = said | parse -r '(?<node>\S+) playing' | get node.0? | default ""
# Pause first: a click waits for the app to settle, and the clip is short.
steps "click:@Pause" wait:200 idle:5 | ignore
expect (said) "paused" "the bar's button didn't pause"
steps "click:@Mute" wait:100 | ignore
expect (said) "muted" "the sound didn't go off"

let before = frames
sleep 1sec
let after = frames
if $after - $before > 5 { fail $"a paused video kept redrawing: ($after - $before) frames in 1 s" }

# The scrubber seeks while paused, and gives the keys back to the canvas.
steps "click:@Position" wait:600 idle:5 $"shot:(out)/sought.png" | ignore
let sought = position
if $sought < 2.5 or $sought > 3.5 { fail $"the middle of the scrubber went to ($sought)" }
if (drawn $"(out)/sought.png" $blue) < 5000 { fail "the frame sought isn't on the canvas" }

# The rest of the video still drags its frame, and the wheel pans the canvas also over a button.
let place = sql "SELECT x FROM frames WHERE id = ?" ($a | into int)
steps deselect "drag:@frame:A>@frame:A^+60" wait:200 idle:5 | ignore
if (sql "SELECT x FROM frames WHERE id = ?" ($a | into int)) == $place { fail "a frame with a video can't be dragged" }
steps key:cmd+z wait:200 idle:5 | ignore
def camera [] { steps status | parse -r 'camera (?<at>\S+)' | get at.0? | default "" }
let from = camera
steps "wheel:@Play video|-40" wait:200 idle:5 | ignore
if (camera) == $from { fail "the wheel over a video's button doesn't pan" }
steps fit wait:600 | ignore

# Pictures of the design keep the still.
cli screenshot $a -o $"(out)/picture.png" | ignore
if (drawn $"(out)/picture.png" $red) < 50000 { fail "a screenshot doesn't draw the still" }

# The other video takes its place.
let other = if $playing == $"($a)-1" { $"($b)-1" } else { $"($a)-1" }
steps $"video:($other)" wait:300 | ignore
expect (said) $"($other) playing" "a second video didn't take over"

# It stops when it leaves the screen, at its end, and with its frame.
steps "cam:9000,9000,1" wait:200 | ignore
expect (said) "paused" "a video off screen kept playing"
steps fit wait:600 $"video:($other)" wait:200 | ignore
expect (said) "playing" "a paused video didn't go on"
steps $"select:($other)" wait:50 key:delete wait:200 idle:5 | ignore
expect (said) "no video" "the video outlived its layer"
steps home idle | ignore
if not (alive) { fail "the app is gone" }
