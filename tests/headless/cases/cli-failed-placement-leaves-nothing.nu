use ../lib.nu *

start
let page = project Fuzz
let a = frame $page A
cli new-section $page S $a

def unchanged [what: string, action: closure] {
    let before = sql "select count(*) from frames"
    do $action
    if (sql "select count(*) from frames") != $before {
        fail $"failed ($what) left a frame or note behind"
    }
}

unchanged "new-frame G1" { cli new-frame $page G1 -right-of 99999 }
unchanged "new-frame G2" { cli new-frame $page G2 -below 99999 }
unchanged "new-frame G3" { cli new-frame $page G3 -in 99999 }
unchanged "note" { cli note $page hi -right-of 99999 }
unchanged "new-findings" { $"($a) | breaks | detail | fix\n" | cli new-findings $page - -right-of 99999 }
open-project Fuzz
