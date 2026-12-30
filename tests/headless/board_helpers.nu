use ./lib.nu *

# The parts of tests/board.nu's set-up that flow, checks, round-four and alike share. Each case
# starts with `start --seeded` and calls set-up once; board-cli-flow also calls verify-setup to
# check what set-up's commands said.

export def field [n: int = 2, line: int = 1]: string -> string {
    lines
        | get -o ($line - 1)
        | default ""
        | str trim
        | split row -r '\s+'
        | get -o ($n - 1)
        | default ""
}

export def box [item: string]: string -> record {
    let found = lines
        | where { $in =~ ('^ *(frame|section|marker|title|note) ' + $item + ' ') }
        | get 0?
        | default ""
        | parse -r '(?<w>\d+)x(?<h>\d+) at (?<x>-?\d+),(?<y>-?\d+)'
    if ($found | is-empty) {
        return {x: null, y: null, w: null, h: null}
    }

    $found.0 | into int w h x y
}

export def y-of [pattern: string]: string -> int {
    lines
        | where { $in =~ $pattern }
        | get 0?
        | default ""
        | parse -r ' at -?\d+,(?<y>-?\d+)'
        | get y.0
        | into int
}

export def count [needle: string]: string -> int { lines | where { str contains $needle } | length }

export def arrow-of [page: string, needle: string] {
    cli arrows $page
        | lines
        | where { str contains $needle }
        | get 0?
        | default ""
        | field
}

export def screen [page: string, name: string, html: string] {
    let frame = cli new-frame $page $name -w 800 -h 600 | field
    $"($html)\n" | cli write $frame
    $frame
}

export def top []: string -> int {
    lines
        | where { $in =~ '^ *(frame|section|note|marker|pointer|disc) ' }
        | parse -r ' at -?\d+,(?<y>-?\d+)'
        | get y
        | into int
        | math min
}

# The stderr of a CLI command, for one expected to warn.
export def cli-err [...args: string] {
    let bin = app
    ^$bin ...(base-flags) --db (db) ...$args | complete | get stderr | str trim --right
}

# The screens, the page Board and its first views. Gives their ids and what the commands said.
export def set-up [] {
    let project = cli new-project Board | field | str trim -c ','
    let page = cli pages $project | field

    let sign_in = screen $page "1 · Sign in" '<div style="padding: 40px"><p>Sign in</p><div data-name="Send" style="width: 200px; height: 48px; background: #111"></div></div>'
    let check_email = screen $page "2 · Check email" '<div style="padding: 40px"><p data-name="Title">Check your email</p></div>'
    let welcome = screen $page "3 · Welcome" '<div style="padding: 40px"><p>Welcome</p></div>'
    let wrong_code = screen $page "2a · Wrong code" `<div style="padding: 40px"><p data-name="Title">That code didn't match</p></div>`

    let board = cli pages new $project Board -describe "The board." | field
    let spare = cli pages new $project Spare -describe "Spare."
    let row = cli new-view $board $"($sign_in),($check_email),($welcome)"
    let view1 = $row | field 2 1
    let view2 = $row | field 2 2
    let view3 = $row | field 2 3
    let pages = cli pages $project
    let html1 = cli html $view1

    let wrong = cli new-view $board $wrong_code -name "2a · Wrong code" -below $view2 | field
    let tree = cli tree $wrong
    let at_state = cli new-view $board $"($check_email)@wrong"
    let beside = cli new-view $board $sign_in -below $check_email

    let pair = cli new-view $board $"($check_email),($wrong_code)" -crop 0,0,400,200 -scale 2 -name "Before|After" -caption "The title changes" -below $wrong
    let ls = cli ls $project
    let bad_name = cli new-view $board $"($sign_in),($check_email)" -name "Only one"
    let deleted = cli delete ($pair | field)
    cli delete ($pair | field 2 2)
    let ls_board = cli ls Board
    let gap = cli arrange $board row $"($view1),($view2)" -gap 50

    {
        project: $project
        page: $page
        board: $board
        sign_in: $sign_in
        check_email: $check_email
        welcome: $welcome
        wrong_code: $wrong_code
        view1: $view1
        view2: $view2
        view3: $view3
        wrong: $wrong
        row: $row
        pair: $pair
        spare: $spare
        pages: $pages
        html1: $html1
        tree: $tree
        at_state: $at_state
        beside: $beside
        ls: $ls
        bad_name: $bad_name
        deleted: $deleted
        ls_board: $ls_board
        gap: $gap
    }
}

# Every assertion set-up made in tests/board.nu.
export def verify-setup [ids: record] {
    let project = $ids.project
    let board = $ids.board
    let sign_in = $ids.sign_in
    let check_email = $ids.check_email
    let view1 = $ids.view1
    let pair = $ids.pair

    let spare_want = $'page (($board | into int) + 1) "Spare"'
    if $ids.spare != $spare_want {
        fail $"pages new prints just the page: want ($spare_want), got ($ids.spare)"
    }
    if ($ids.row | lines | length) != 3 {
        fail $"new-view makes a view per frame: got ($ids.row | lines | length)"
    }
    expect $ids.pages $'page ($board) "Board" 3 frames' "on the board page, not the screens' page"
    expect $ids.html1 $'<N1SignIn id="($view1)-1" of="($sign_in)-0"' "a view places its frame, a digit name as an N tag"
    expect $ids.row '"1 · Sign in · view"' "and doesn't take its frame's name"
    expect $ids.tree "That code didn't match" "a view draws its frame's look"
    expect $ids.at_state 'is not a frame id' "FRAME@STATE is refused"
    expect $ids.beside $"no frame ($check_email) on page ($board)" "a view is placed beside frames on its own page"
    expect $pair '"Before", 800x400' "-crop and -scale size the views"
    expect $pair '"After", 800x400' "with the same crop for each"
    expect $ids.ls $"caption of ($pair | field)" "-caption goes under the row"
    expect $ids.bad_name "-name has 1 names for 2 views" "-name needs a name per view"
    expect $ids.deleted "and 1 notes on it" "delete says what it deleted"
    expect $ids.ls_board $'project ($project) "Board"' "ls takes a project's name"
    expect $ids.gap "spacing is automatic" "-gap is refused"
}
