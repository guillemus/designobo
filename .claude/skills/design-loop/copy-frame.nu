def style-of [tag: string] {
    $tag | parse --regex 'style="(?<style>[^"]*)"' | get style.0? | default ''
}

def size-of [root: string, side: string] {
    let pattern = '(?:data-|; |")' + $side + '(?:="|: )(?<size>[0-9.]+)'
    $root | parse --regex $pattern | get size.0? | default '100'
}

def --wrapped main [frame: int, page: int, name: string, ...place: string] {
    let html = ^designobo html $frame | str trim
    let root_end = $html | str index-of '>'
    let root = $html | str substring 0..<$root_end
    let style = $root | parse --regex 'style="(?<style>[^"]*)"' | get style.0
    let width = size-of $root width
    let height = size-of $root height
    mut inner = $html
        | str substring ($root_end + 1)..<($html | str length)
        | str replace --regex '</div>\s*$' ''

    let made = ^designobo new-frame $page $name -w $width -h $height ...$place
    let id = $made | parse --regex 'frame (?<id>[0-9]+)' | get id.0
    ^designobo styles $id root $style

    for _ in 1..20 {
        let result = $inner | ^designobo write $id - | complete
        if $result.exit_code == 0 {
            print $id
            return
        }

        let missing = $result.stderr
            | parse --regex 'of="(?<of>[0-9]+-0)" is not a frame'
            | get of.0?
            | default ''
        if $missing == '' { error make {msg: $result.stderr} }

        let tag_pattern = '<[A-Z]\w* of="' + $missing + '"[^>]*/>'
        let tag = $inner | parse --regex ('(?<tag>' + $tag_pattern + ')') | get tag.0
        let stand_in = '<div data-name="Missing component" style="' + (style-of $tag) + '; background: #fff0f0"></div>'
        $inner = $inner | str replace --regex $tag_pattern $stand_in
    }
    error make {msg: "too many missing components"}
}
