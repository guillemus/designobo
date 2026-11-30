def swap [element: string, from: string, to: string] {
    $element
        | str replace ('<' + $from + ' ') ('<' + $to + ' ')
        | str replace --regex ' of="[0-9]+-0"' ''
        | str replace --regex ' id="[0-9]+-[0-9]+"' ''
}

def main [frame: int, from: string, to: string] {
    let pattern = '(?<element><' + $from + ' [^>]*/>)'
    let elements = ^designobo html $frame | parse --regex $pattern | get element
    if ($elements | is-empty) {
        error make {msg: $'no <($from)> in frame ($frame)'}
    }

    for element in $elements {
        let id = $element | parse --regex ' id="(?<id>[0-9]+-[0-9]+)"' | get id.0
        let swapped = swap $element $from $to
        ^designobo write $frame $swapped -replace $id | ignore
    }
    print $'($frame): ($elements | length) <($from)> -> <($to)>'
}
