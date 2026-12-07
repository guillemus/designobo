use ../lib.nu *

# A command whose output goes to a pipe that closes at once still saves what it wrote. The pipe
# returns before the command has finished, so the check waits for the row to land.
start
let page = project Fuzz
let id = frame $page A 600 400

def --wrapped piped [...args: string] {
    let bin = app
    with-env {DESIGNOBO_DB: (db)} {
        hide-env -i DESIGNOBO_CONTROL
        ^$bin ...$args | ^true
    }
}

def landed [test: closure, what: string] {
    for _ in 1..300 {
        if (do $test) { return }

        sleep 20ms
    }
    fail $what
}

piped write $id '<p>Piped write</p>'
landed { (sql "select count(*) from frames where id = ? and html like ?" ($id | into int) "%Piped write%") == 1 } "a write was lost when its output pipe closed early"

piped new-frame $page Piped -w 100 -h 100
landed { (sql "select count(*) from frames where name = ?" Piped) == 1 } "a new frame was lost when its output pipe closed early"
open-project Fuzz
steps status
