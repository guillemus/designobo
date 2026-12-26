use ../lib.nu *

# With a favourite, a card below the fold of a small window isn't built at all; the dashboard went on
# as if it were and crashed.
$env.HL_SIZE = "900x560"
start --seeded
let first = sql "SELECT id FROM projects ORDER BY id LIMIT 1"
let name = sql "SELECT name FROM projects WHERE id = ?" $first
open (db) | query db "INSERT INTO favorites (project, position) VALUES (?, 0)" -p [$first] | ignore
steps home idle | ignore
expect (steps status) $"favorites: ($name)" "the dashboard of a small window didn't show the favourite"
steps pan:0,-400 idle pan:0,400 idle | ignore
expect (steps status) "at dashboard" "scrolling the dashboard of a small window with a favourite crashed it"
