use ../lib.nu *

const clip = path self ../../fixtures/video/colours.mp4
start
let page = project Clips
cp $clip $"(out)/old.mp4"
cd (out)
for name in [First Second] {
    let id = frame $page $name 480 270
    cli write $id '<video src="old.mp4" style="width: 480px"></video>' | ignore
}
open-project Clips
steps fit idle | ignore
rm old.mp4
steps window:blur wait:100 window:focus wait:300 idle | ignore
cp $clip new.mp4
steps $"pick-file:(out)/new.mp4" "click:@Locate…" idle:5 | ignore
if (sql "SELECT count(*) FROM frame_videos WHERE path = ?" $"(out)/new.mp4") != 2 { fail "relink missed a frame" }
steps key:cmd+z wait:300 idle:5 | ignore
if (sql "SELECT count(*) FROM frame_videos WHERE path = ?" $"(out)/old.mp4") != 2 { fail "one undo should restore both frames" }

# The later frame still references old.mp4 but its extra root makes it unreadable.
steps quit | ignore
let second = sql "SELECT id FROM frames WHERE name = 'Second'"
let original = sql "SELECT html FROM frames WHERE id = ?" $second
open (db) | query db "UPDATE frames SET html = html || '<div></div>' WHERE id = ?" -p [$second]
let before = open (db) | query db "SELECT id, html FROM frames ORDER BY id"
restart
open-project Clips
steps fit idle | ignore
let failed = steps $"pick-file:(out)/new.mp4" "click:@Locate…" wait:200 status
expect $failed "can't read Second" "the unreadable frame explains why relinking stopped"
if (open (db) | query db "SELECT id, html FROM frames ORDER BY id") != $before { fail "a failed relink changed frame HTML" }
if (sql "SELECT count(*) FROM frame_videos WHERE path = ?" $"(out)/old.mp4") != 2 { fail "a failed relink changed a video reference" }
open (db) | query db "UPDATE frames SET html = ? WHERE id = ?" -p [$original $second]
