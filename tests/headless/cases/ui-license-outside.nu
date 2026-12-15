use ../lib.nu *

# A license the CLI activates while the app shows a page reaches the app without a trip to the
# dashboard. The CLI needs the network to activate one, so the prefs are written here instead.
start
let page = project Lic
let a = frame $page A 400 300
open-project Lic
expect (steps status) "license Personal" "the app started with a license"
let now = date now | into int | $in // 1_000_000_000
for pref in [[name value]; [license_key KEY-1] [license_name Ada] [license_checked $now]] {
    ^sqlite3 (db) $"insert or replace into prefs \(key, value) values \('($pref.name)', '($pref.value)')" | ignore
}
cli rename $a $"($a)-0" "A2" | ignore
steps wait:500 idle | ignore
let in_editor = steps status | grep license
steps home wait:300 idle | ignore
let on_dashboard = steps status | grep license
expect $on_dashboard "license Active" "the dashboard didn't see the new license either"
expect $in_editor "license Active" $"the editor kept the old license: ($in_editor), then on the dashboard ($on_dashboard)"
