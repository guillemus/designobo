use ../lib.nu *

# An image whose bytes were missing shows once they're there and any screen changes: on a small
# page, and on one so big that its screens are drawn as pictures. All made before the app starts,
# or it would load the images as they're written.
# An image of its own for each page, as the app keeps the ones it has loaded.
def picture [name: string, size: string] {
    let file = $"(out)/($name).png"
    ^magick -size $size xc:red $file
    $'<img src="($file)" width="400" height="300" style="display:block">'
}
fixture late {
    let small = project Small
    let big = project Big
    let small_shown = frame $small A
    cli write $small_shown (picture small 40x20) | ignore
    let copied = frame $big A
    cli write $copied (picture big 40x30) | ignore
    frame $small B | ignore
    frame $big B | ignore

    ^sqlite3 (db) $"
        WITH RECURSIVE counted \(n) AS \(SELECT 1 UNION ALL SELECT n + 1 FROM counted WHERE n < 520)
        INSERT INTO frames \(id, page, name, x, y, position, html, next_id, updated_at, rev, kind)
        SELECT 100000 + n, page, 'Copy ' || n, \(n % 26) * 500, 1000 + n / 26 * 400, 1000 + n,
            replace\(html, 'id=\"($copied)-', 'id=\"' || \(100000 + n) || '-'), next_id, 0, rev, kind
        FROM frames, counted WHERE id = ($copied);
        INSERT INTO frame_images SELECT 100000 + value, image
        FROM frame_images, generate_series\(1, 520) WHERE frame = ($copied);
        CREATE TABLE kept_images AS
        SELECT * FROM images WHERE sha IN \(SELECT image FROM frame_images WHERE frame IN \(($small_shown), ($copied)));"
    ^sqlite3 (db) "DELETE FROM images WHERE sha IN (SELECT sha FROM kept_images)"
}
start late
def other [project: string] {
    sql "SELECT f.id FROM frames f JOIN pages g ON g.id = f.page JOIN projects p ON p.id = g.project WHERE p.name = ? AND f.name = 'B'" $project
}
let small_other = other Small | into string
let big_other = other Big | into string

def reds [] {
    steps idle:10 $"shot:(out)/x.png" | ignore
    count-px $"(out)/x.png" [243 0 0] [255 12 12]
}

for page in [[name other least]; [Small $small_other 20000] [Big $big_other 100000]] {
    ^sqlite3 (db) "DELETE FROM images WHERE sha IN (SELECT sha FROM kept_images)"
    steps home idle | ignore
    open-project $page.name
    if (reds) != 0 { fail $"($page.name): the image was drawn without its bytes" }

    ^sqlite3 (db) "INSERT INTO images SELECT * FROM kept_images"
    cli write $page.other '<p style="margin:0">Changed</p>' | ignore
    steps wait:500 | ignore
    let drawn = reds
    if $drawn < $page.least { fail $"($page.name): the image stayed grey \(($drawn) red pixels)" }
}
^sqlite3 (db) "DROP TABLE kept_images"
