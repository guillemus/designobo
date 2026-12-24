use ../lib.nu *

# A font in double quotes, which a style attribute keeps as &quot;, and other styles set beside it.
start
let page = project Fz
let id = frame $page Card
cli write $id '<p style="color:#ff0000">x</p><div data-name="Box" style="height:100px;background:#fc0;font-family: &quot;Inter&quot;;width:100px"></div>' | ignore
let said = cli styles $id $"($id)-1" 'font-family: "Inter"; font-weight: 700'
expect-not $said rejected "a font in double quotes can't be set with another style"

open-project Fz
steps frame:Card idle click:@node:Box click:@node:Box idle "click:@Width" key:cmd+a type:150 key:enter idle | ignore
expect (cli html $id) "; width: 150px" "a width set in the inspector was lost after a font in double quotes"
