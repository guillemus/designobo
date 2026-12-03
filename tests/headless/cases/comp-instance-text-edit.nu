use ../lib.nu *

start
let page = project Fz
let nav = frame $page NavRow 300 48
let host = frame $page Host 400 200
cli write $nav '<div style="display:flex;padding:8px 12px;background:#f4f4f4;width:276px"><p data-prop="label" style="margin:0;font:14px Inter">Label</p></div>'
cli write $host '<div style="display:flex;padding:20px;background:#ddd"><NavRow label="One"/></div>'
open-project Fz
steps frame:Host idle dbl:@node:One dbl:@node:One dbl:@node:One wait:300 type:Hello wait:300 key:escape deselect idle fit idle $"shot:(out)/edited.png"
let html = cli html $host | str replace --all "\n" " "
if not ($html =~ '<NavRow[^>]* label="[^"]*Hello') {
    let tag = $html | parse -r '(?<tag><NavRow[^>]*>)' | get tag.0? | default ""
    fail $"the edit didn't set the instance's label: ($tag)"
}
expect-not (cli html $nav) Hello "an edit inside an instance changed its component"
steps home open:Fz fit idle $"shot:(out)/reopened.png"
let diff = differing-px $"(out)/edited.png" $"(out)/reopened.png" "[1020x520+1730+670]"
if $diff != "0" { fail $"the canvas changed on reopen \(($diff) pixels): the edit was shown but not saved" }
