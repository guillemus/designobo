use ../lib.nu *

# Every instance in the seed designs, detached, draws exactly as it did.
start
$env.DESIGNOBO_FONTS = "offline"

def hosts [] {
    open (db) | query db `SELECT id, html FROM frames WHERE html LIKE '%of="%'`
}

def shoot [ids: list, dir: string] {
    mkdir $dir
    $ids | par-each --threads 8 { |id| cli screenshot ($id | into string) -o $"($dir)/($id).png" } | ignore
}

let before = hosts
let ids = $before.id
let placed = $before.html | each { parse -r 'of="(?<id>\d+)-0"' | get id } | flatten | uniq
shoot $ids $"(out)/before"

for id in $placed {
    let said = cli detach $id
    if not ($said | str starts-with "detached") { fail $"detach ($id): ($said | str substring 0..<200)" }
}

let left = hosts
if ($left | is-not-empty) { fail $"frames ($left.id | str join ', ') still place a component" }

shoot $ids $"(out)/after"
let compared = $ids | par-each --keep-order {|id|
    {id: $id, px: (differing-px $"(out)/before/($id).png" $"(out)/after/($id).png" "")}
}
for frame in ($compared | where px != "0") {
    fail $"frame ($frame.id) draws ($frame.px) px differently once detached"
}
