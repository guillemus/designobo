use ../lib.nu *

# An agent writes screens and the user types while the page's other screens are still being laid
# out off the main thread.
fixture --seeded threads-edits-while-loading { bench-board }
start threads-edits-while-loading
open-project Bench

let target = sql "SELECT f.id FROM frames f JOIN pages p ON p.id = f.page WHERE p.name = 'screens' AND f.name = 'Edit target'"
let others = open (db)
    | query db "SELECT f.id FROM frames f JOIN pages p ON p.id = f.page WHERE p.name = 'screens' AND f.name LIKE 'Screen %' ORDER BY f.id LIMIT 12"
    | get id

for round in 1..4 {
    let color = $"#0000f($round)"
    steps visit:start visit:screens | ignore
    $others | par-each --threads 3 {|id| cli styles ($id | into string) $"($id)-0" $"background:($color)" } | ignore
    steps visit:big wait-real:30 visit:screens | ignore
}
steps idle:15 | ignore
for id in $others {
    expect (cli html ($id | into string)) "#0000f4" $"the last rewrite of screen ($id) was lost"
}

steps visit:start visit:screens "frame:Edit target" "dbl:@Edit target" key:cmd+a "type:Typed while loading" key:escape idle:15 | ignore
expect (cli html ($target | into string)) "Typed while loading" "text typed while the page loaded was lost"
