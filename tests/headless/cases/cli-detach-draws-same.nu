use ../lib.nu *

# Every instance in the seed designs, detached, draws exactly as it did.

# Only the CLI draws here, two commands at a time, so the app leaves the GPU to them.
$env.HL_GPU = "null"
start --seeded
$env.DESIGNOBO_FONTS = "offline"

def hosts [] {
    open (db) | query db `SELECT f.id, f.html, p.project FROM frames f JOIN pages p ON p.id = f.page WHERE f.html LIKE '%of="%'`
}

# Pictures of frames, each of the library it is in. Which frames a process drew before can move a
# pixel's color a little, so both times each draws the same ones in the same order.
def shoot [frames: list, dir: string] {
    mkdir $dir
    let parts = $frames | group-by project | values | each {|group|
        $group | chunks 12 | each {|part| {db: $part.0.db, ids: $part.id} }
    } | flatten
    $parts | par-each --threads 2 {|part|
        with-env {HL_DB: $part.db} {
            cli-batch ($part.ids | each {|id| [screenshot $id -o $"($dir)/($id).png"] })
        }
    } | ignore
}

# A project's components are only placed in it, so each can go in a library of its own, all at the
# same time. The one with the most stays in the app's.
let library = db
let before = hosts | insert db $library
let projects = $before | group-by project | items {|project, frames|
    let components = $frames.html | each { parse -r 'of="(?<id>\d+)-0"' | get id } | flatten | uniq
    {frames: $frames, components: $components}
} | sort-by --reverse { $in.components | length } | enumerate | each {|it|
    let copy = if $it.index == 0 { $library } else { $"(out)/project-($it.index).db" }
    $it.item | insert db $copy
}
shoot $before $"(out)/before"

for project in ($projects | skip 1) { ^sqlite3 (db) $"VACUUM INTO '($project.db)'" }
$projects | par-each {|project|
    with-env {HL_DB: $project.db} {
        let said = cli-batch ($project.components | each {|id| [detach $id] })
        for one in ($project.components | zip $said) {
            if not ($one.1 | str starts-with "detached") { fail $"detach ($one.0): ($one.1 | str substring 0..<200)" }
        }
        let left = hosts | where project == ($project.frames.0.project)
        if ($left | is-not-empty) { fail $"frames ($left.id | str join ', ') still place a component" }

        let doctor = cli doctor
        if not ($doctor | str starts-with "ok:") { fail $"doctor after detaching: ($doctor | str substring 0..<200)" }
    }
} | ignore

shoot ($projects | each {|project| $project.frames | update db $project.db } | flatten) $"(out)/after"
let compared = differing-pictures $"(out)/before" $"(out)/after"
if ($compared | length) != ($before | length) { fail $"drew ($compared | length) of ($before | length) frames" }
for frame in ($compared | where px != "0") {
    fail $"($frame.name) draws ($frame.px) px differently once detached"
}
for project in ($projects | skip 1) { rm -f $project.db $"($project.db)-wal" $"($project.db)-shm" }
