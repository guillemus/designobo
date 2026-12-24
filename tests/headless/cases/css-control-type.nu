use ../lib.nu *

# A component's checkbox stays one however often the frame it is placed in is edited: its type was
# kept in memory that is gone by the next frame.
start
let page = project Fz
let field = frame $page Agree 100 60
let host = frame $page Host
cli write $field '<input data-name="Check" type="checkbox" checked style="width:60px;height:60px">'
cli write $host '<div data-name="Wrap" style="padding:20px"><Agree/></div><div data-name="Bar" style="width:100px;height:40px;background:#fc0"></div>'
open-project Fz
steps frame:Host idle click:@node:Bar click:@node:Bar idle | ignore
for width in [120 140 160 100] {
    steps click:@Width key:cmd+a $"type:($width)" key:enter idle $"shot:(out)/width-($width).png" | ignore
}
steps deselect idle $"shot:(out)/edited.png" home open:Fz idle frame:Host idle $"shot:(out)/reopened.png" | ignore
let diff = differing-px $"(out)/edited.png" $"(out)/reopened.png" "[100x90+1310+705]"
if $diff != "0" { fail $"the checkbox drew otherwise after a few edits \(($diff) pixels)" }
