def main [frame: int, from: string, to: string] {
    let els = (^designobo html $frame | parse --regex ('(?<el><' + $from + ' [^>]*/>)') | get el)
    if ($els | is-empty) { error make {msg: $'no <($from)> in frame ($frame)'} }
    for el in $els {
        let id = ($el | parse --regex ' id="(?<id>[0-9]+-[0-9]+)"' | get id.0)
        let new = ($el | str replace ('<' + $from + ' ') ('<' + $to + ' ') | str replace --regex ' of="[0-9]+-0"' '' | str replace --regex ' id="[0-9]+-[0-9]+"' '')
        ^designobo write $frame $new -replace $id | ignore
    }
    print $'($frame): ($els | length) <($from)> -> <($to)>'
}
