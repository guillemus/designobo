use ../lib.nu *

# The perf overlay refreshes on a timer; with it on, a settled big page must still go idle.
fixture idle-big-project {
    let page = project Big
    let ids = cli-batch (0..<400 | each {|i| [new-frame $page $"Card($i)" -w 200 -h 120] }) | each { id frame }
    cli-batch ($ids | enumerate | each {|card|
        [write $card.item $'<div style="padding:8px;background:#eef"><p style="margin:0">Card ($card.index)</p></div>']
    }) | ignore
    ^sqlite3 (db) "insert or replace into prefs (key, value) values ('perf', '1')"
}
start idle-big-project
open-project Big
if not (settles 10 --within 5sec) { fail "a big page with the perf overlay never settled" }

let drawn = frames-over 2sec
if $drawn > 5 { fail $"frames kept coming while idle: ($drawn) in 2 s" }
