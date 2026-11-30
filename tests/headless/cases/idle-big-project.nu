use ../lib.nu *

# The perf overlay refreshes on a timer; with it on, a settled big page must still go idle.
fixture idle-big-project {
    let page = project Big
    for i in 0..<400 {
        let id = frame $page $"Card($i)" 200 120
        cli write $id $'<div style="padding:8px;background:#eef"><p style="margin:0">Card ($i)</p></div>'
    }
    ^sqlite3 (db) "insert or replace into prefs (key, value) values ('perf', '1')"
}
start idle-big-project
open-project Big
let took = steps idle:10 | took
if $took >= 5000 { fail $"a big page with the perf overlay never settled \(($took) ms)" }

let frames = {||
    steps status
        | parse -r '(?<n>\d+) frames'
        | get n.0?
        | default "0"
        | into int
}
let before = do $frames
sleep 2sec
let after = do $frames
if $after - $before > 5 { fail $"frames kept coming while idle: ($after - $before) in 2 s" }
