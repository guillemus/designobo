use ../lib.nu *

start
let page = project Fz
let id = frame $page Frame 800 600
cli write $id '<div data-name="Probe" style="width:200px;height:100px;background:#c33"></div>'
open-project Fz
steps click:@frame:Frame idle click:@layer:Probe idle
for field in [Width Height Gap Padding Radius] {
    for v in ["2000000" "1e39"] {
        let said = steps $"click:@($field)" key:cmd+a $"type:($v)" key:enter idle
        expect-not $said "error:" $"no ($field) field in the inspector"
        let html = cli html $id
        expect-not $html Inf $"($field) ($v) was stored as Inf"
        let sizes = $html | parse -r '(?<n>[0-9.]+)px' | get n
        if ($sizes | any { try { ($in | into float) > 1000000 } catch { false } }) {
            fail $"($field) ($v) was stored over 1000000px"
        }
    }
}
