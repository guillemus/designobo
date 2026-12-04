use ../lib.nu *

start
let page = project Fuzz
cli pages new Fuzz Other -describe "Other."
frame $page A 600 400
let b = frame $page B 600 400
cli write $b '<div data-name="Card" style="padding:24px;background:#eef"><p data-name="T1" style="margin:0;font:600 20px Inter,sans-serif">Hello</p></div>'
open-project Fuzz
steps "page:Page 1" fit click:@tab:Layers click:@layer:B wait:100 key:cmd+c wait:100
steps press:300,100 wait:100
cli pages delete $page -force
steps wait:600 key:cmd+v wait:500
let held = steps status
steps release wait:300 idle
let state = steps status
let pages = sql "SELECT count(*) FROM pages g JOIN projects p ON p.id = g.project WHERE p.name = 'Fuzz'"
for when in [[name said]; [held $held] [state $state]] {
    let said = $when.said
    expect-not $said "invalid node id" $"pasting after the page was deleted shows an internal error \(($when.name))"
    expect-not $said 'page "Page 1"' $"the app still shows the deleted page \(($when.name))"
    expect $said $"\(($pages) pages)" $"the app lists a different number of pages than the database has \(($pages), ($when.name))"
    for node in ($said | parse -r '(?m)^  (?<id>\d+)-0' | get id) {
        if (sql "SELECT count(*) FROM frames WHERE id = ?" ($node | into int)) == 0 {
            fail $"the app still selects frame ($node)-0, which the database doesn't have \(($when.name))"
        }
    }
}
