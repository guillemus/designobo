use ../lib.nu *

# Every instance in the seed designs, detached, draws exactly as it did.

# Only the CLI draws here, so the app leaves the GPU alone.
$env.HL_GPU = "null"
start --seeded
$env.DESIGNOBO_FONTS = "offline"

def hosts [] {
    open (db) | query db `SELECT f.id, f.html, p.project FROM frames f JOIN pages p ON p.id = f.page WHERE f.html LIKE '%of="%'`
}

# Pictures of a project's frames, in one process. Which frames a process drew before can move a
# pixel's color a little, so both times it draws the same ones in the same order.
def shoot [db: string, ids: list, dir: string] {
    with-env {HL_DB: $db} { cli-batch ($ids | each {|id| [screenshot $id -o $"($dir)/($id).png"] }) } | ignore
}

# A project's components are only placed in it, so each can go in a library of its own, all at the
# same time. The one with the most stays in the app's.
let library = db
let untouched = $"(out)/before.db"
^sqlite3 $library $"VACUUM INTO '($untouched)'"
let before = hosts
let projects = $before | group-by project | items {|project, frames|
    let components = $frames.html | each { parse -r 'of="(?<id>\d+)-0"' | get id } | flatten | uniq
    {project: ($project | into int), frames: $frames.id, components: $components}
} | sort-by --reverse { $in.components | length } | enumerate | each {|it|
    let copy = if $it.index == 0 { $library } else { $"(out)/project-($it.index).db" }
    if $it.index > 0 { ^cp -c $untouched $copy }
    $it.item | insert db $copy
}
mkdir $"(out)/before" $"(out)/after"

def detach-all [project: record] {
    with-env {HL_DB: $project.db} {
        let said = cli-batch ($project.components | each {|id| [detach $id] })
        for one in ($project.components | zip $said) {
            if not ($one.1 | str starts-with "detached") { fail $"detach ($one.0): ($one.1 | str substring 0..<200)" }
        }
        let left = hosts | where project == $project.project
        if ($left | is-not-empty) { fail $"frames ($left.id | str join ', ') still place a component" }

        let doctor = cli doctor
        if not ($doctor | str starts-with "ok:") { fail $"doctor after detaching: ($doctor | str substring 0..<200)" }
    }
}

let work = $projects | each {|project| [{before: true, project: $project} {before: false, project: $project}] } | flatten
$work | par-each --threads (cli-jobs) {|it|
    if $it.before {
        shoot $untouched $it.project.frames $"(out)/before"
    } else {
        detach-all $it.project
        shoot $it.project.db $it.project.frames $"(out)/after"
    }
} | ignore

let compared = differing-pictures $"(out)/before" $"(out)/after"
if ($compared | length) != ($before | length) { fail $"drew ($compared | length) of ($before | length) frames" }
for frame in ($compared | where px != "0") {
    fail $"($frame.name) draws ($frame.px) px differently once detached"
}
rm -f ...(glob $"(out)/*.db*")
