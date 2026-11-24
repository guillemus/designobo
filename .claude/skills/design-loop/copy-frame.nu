def --wrapped main [frame: int, page: int, name: string, ...place: string] {
    let html = (^designobo html $frame | str trim)
    let open = ($html | str index-of '>')
    let root = ($html | str substring 0..<$open)
    let style = ($root | parse --regex 'style="(?<s>[^"]*)"' | get s.0)
    let w = ($root | parse --regex '(?:data-|; |")width(?:="|: )(?<v>[0-9.]+)' | get v.0? | default '100')
    let h = ($root | parse --regex '(?:data-|; |")height(?:="|: )(?<v>[0-9.]+)' | get v.0? | default '100')
    mut inner = ($html | str substring ($open + 1)..<($html | str length) | str replace --regex '</div>\s*$' '')
    let made = (^designobo new-frame $page $name -w $w -h $h ...$place)
    let id = ($made | parse --regex 'frame (?<id>[0-9]+)' | get id.0)
    ^designobo styles $id root $style
    for _ in 1..20 {
        let r = ($inner | ^designobo write $id - | complete)
        if $r.exit_code == 0 {
            print $id
            return
        }
        let missing = ($r.stderr | parse --regex 'of="(?<of>[0-9]+-0)" is not a frame' | get of.0? | default '')
        if $missing == '' { error make {msg: $r.stderr} }
        let tag = ('<[A-Z]\w* of="' + $missing + '"[^>]*/>')
        let s = ($inner | parse --regex ('(?<el>' + $tag + ')') | get el.0 | parse --regex 'style="(?<s>[^"]*)"' | get s.0? | default '')
        $inner = ($inner | str replace --regex $tag ('<div data-name="Missing component" style="' + $s + '; background: #fff0f0"></div>'))
    }
    error make {msg: "too many missing components"}
}
