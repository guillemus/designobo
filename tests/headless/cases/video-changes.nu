use ../lib.nu *

# A video's still follows its file: exported again under the same name, the canvas, the CLI's
# pictures and undo all show the new one. A file that can't be read, or is gone, keeps the last.
const clip = path self ../../fixtures/video/colours.mp4
const blue_clip = path self ../../fixtures/video/blue.mp4
const red = [[200 0 0] [255 60 60]]
const blue = [[0 0 200] [60 60 255]]

def drawn [file: string, colour] { count-px $file $colour.0 $colour.1 }
def back [] { steps window:blur wait:100 window:focus wait:400 idle:5 | ignore }
def html-of [frame: string] { sql "SELECT html FROM frames WHERE id = ?" ($frame | into int) }

start
cp $clip $"(out)/clip.mp4"
let page = project Fuzz
let f = frame $page F 480 270
cd (out)
cli write $f '<video src="clip.mp4" style="width: 480px"></video>' | ignore
let html = html-of $f

open-project Fuzz
steps wait:300 $"shot:(out)/before.png" | ignore
if (drawn $"(out)/before.png" $red) < 5000 { fail "the still isn't drawn" }

# Exported again.
cp $blue_clip clip.mp4
back
steps $"shot:(out)/after.png" | ignore
if (drawn $"(out)/after.png" $blue) < 5000 { fail "the canvas kept the old still" }
if (drawn $"(out)/after.png" $red) > 500 { fail "the old still is still drawn" }
if (html-of $f) != $html { fail "the frame's html changed" }

# Half written: the still stays.
"junk" | save --force --raw clip.mp4
back
steps $"shot:(out)/broken.png" | ignore
if (drawn $"(out)/broken.png" $blue) < 5000 { fail "a broken file took the still away" }

# The CLI looks at the file too, and the app shows what it found.
cp $clip clip.mp4
cli screenshot $f -o $"(out)/cli.png" | ignore
if (drawn $"(out)/cli.png" $red) < 5000 { fail "a screenshot has the old still" }
steps wait:1500 idle:5 $"shot:(out)/told.png" | ignore
if (drawn $"(out)/told.png" $red) < 5000 { fail "the app didn't take the CLI's still" }

# Undo brings the frame back with the still of now, from before the file was gone.
steps $"select:($f)-0" key:delete wait:300 | ignore
if (sql "SELECT count(*) FROM videos") != 0 { fail "the still outlived its frame" }
rm $"(out)/clip.mp4"
steps key:cmd+z wait:500 idle:5 $"shot:(out)/undone.png" | ignore
if (drawn $"(out)/undone.png" $red) < 5000 { fail "undo lost the still" }
