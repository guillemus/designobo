use ../lib.nu *
use ../board_helpers.nu *

# What board says of screens that look alike, or are shown at different sizes.

start --seeded
offline-fonts

def alike [ids: record] {
    let project = $ids.project
    let sign_in = $ids.sign_in
    let check_email = $ids.check_email
    let page = $ids.board

    let r6 = cli pages new $project "Look alike" -describe "Look alike." | field
    cli new-view $r6 $"($check_email),($check_email)" -name "Same A|Same B"
    expect (cli board $r6 -o $"(out)/r6.png") "show exactly the same thing" "board flags frames that show the same thing"

    let r7 = cli pages new $project "Small change" -describe "Small change." | field
    let unticked = screen $page "Unticked" '<div style="padding: 40px"><p>Remember me</p><div style="width: 6px; height: 6px; background: #ffffff"></div></div>'
    let ticked = screen $page "Ticked" '<div style="padding: 40px"><p>Remember me</p><div style="width: 6px; height: 6px; background: #111111"></div></div>'
    let steps = cli new-view $r7 $"($unticked),($ticked)" -name "1 · Unticked|2 · Ticked"
    cli arrow ($steps | field 2 1) ($steps | field 2 2) -label Tick
    expect (cli board $r7 -o $"(out)/r7.png") "no issues" "whole screens with a small change between them are fine"

    let r5 = cli pages new $project Scales -describe "Scales." | field
    cli new-view $r5 $sign_in
    cli new-view $r5 $check_email -scale 2
    expect (cli board $r5 -o $"(out)/r5.png") "show their screens at 1×, 2×" "board flags views shown at different scales"

    let shot = cli new-frame $page Shot | field
    let html = $'<div id="($shot)-0" data-name="Shot" style="width: 400px; height: 300px; background-color: #ffffff; foo-bar: 1"></div>'
    ^sqlite3 (db) $"update frames set html = '($html)' where id = ($shot)"
    let err = cli-err rename $shot $"($shot)-0" "Renamed shot"
    if $err != "" { fail $"rename goes through a warning the frame already had: ($err)" }
    expect (cli ls $project) '"Renamed shot"' "and renames it"
    expect ('<div style="width: 10px; height: 10px; background-color: #fff; foo-bar: 1"></div>' | cli write $shot) "property is not supported" "a new box with that warning is still refused"
}

let ids = set-up
alike $ids
