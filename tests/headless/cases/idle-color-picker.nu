use ../lib.nu *

# An open color picker draws nothing while nobody touches it.
start
let page = project Fz
let id = frame $page Frame
cli write $id '<div data-name="Box" style="width:100px;height:100px;background:#fc0"></div>'
open-project Fz

def paints [what: string] {
    let said = steps wait:1500 frames:mark wait:2000 "expect-frames:0..20"
    if $said =~ 'FAIL|failed: [1-9]' { fail $"($what) keeps drawing: ($said | first-line)" }
}
def first-line []: string -> string { lines | get 0? | default "" }

steps frame:Frame idle click:@node:Box click:@node:Box idle | ignore
paints "the canvas"
steps "click:@Pick fill color" idle $"shot:(out)/inspector.png" | ignore
paints "the inspector's picker"

cli theme new Acme | ignore
steps key:esc home idle "click:@Themes" idle "rclick:@Acme" idle "click:@Edit theme" idle | ignore
paints "the theme sheet"
steps "click:@Change background" idle $"shot:(out)/theme.png" | ignore
paints "the picker over the theme sheet"
