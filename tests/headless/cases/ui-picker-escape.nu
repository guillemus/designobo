use ../lib.nu *

# Escape closes the color picker, in the Design tab and the Theme tab, and leaves the canvas's
# selection alone; the canvas, which reads keys first, changed the selection instead.
start
let page = project Fz
let id = frame $page Frame
cli theme new Acme | ignore
cli theme use Fz Acme | ignore
cli write $id '<div data-name="Box" style="width:100px;height:100px;background:#fc0"></div>' | ignore
open-project Fz
steps frame:Frame idle click:@node:Box click:@node:Box idle "click:@Pick fill color" idle see:@Hex | ignore
let said = steps key:escape idle snapshot
expect $said $"selection: ($id)-1\n" "Escape in the Design tab's color picker changed the selection"
expect-not $said "Hex" "Escape didn't close the Design tab's color picker"

steps "click:@Pick fill color" idle "click:@Pick a color from the canvas" idle | ignore
let said = steps key:escape idle snapshot
expect $said "Hex" "Escape while picking from the canvas closed the picker instead of only stopping"
expect $said $"selection: ($id)-1\n" "Escape while picking from the canvas changed the selection"
let said = steps key:escape idle snapshot
expect-not $said "Hex" "a second Escape didn't close the picker"

steps click:@tab:Theme idle "click:@Change primary" idle see:@Hex | ignore
let said = steps key:escape idle snapshot
expect $said $"selection: ($id)-1\n" "Escape in the Theme tab's color picker changed the selection"
expect-not $said "Hex" "Escape didn't close the Theme tab's color picker"

steps "wheel:1300,600|-1500" idle "click:@Change radius" idle see:@field:Radius | ignore
let said = steps key:escape idle snapshot
expect $said $"selection: ($id)-1\n" "Escape in the theme's corners popover changed the selection"
expect-not $said 'field "Radius"' "Escape didn't close the theme's corners popover"

let said = steps key:escape idle status
expect $said $"selection: ($id)-0\n" "Escape with nothing open no longer went up to the parent layer"
