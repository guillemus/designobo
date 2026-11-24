use ../lib.nu *

start
let page = project Fuzz
let chip = frame $page Chip 200 60
let host = frame $page Host 400 200
cli write $chip '<div style="padding:12px;background:#fc0"><p style="margin:0;font:14px Inter,sans-serif">CHIP</p></div>'
cli write $host '<div style="padding:12px"><Chip/><div><Chip></Chip></div></div>'
cli rename $chip $"($chip)-0" "Fancy chip"
let html = cli html $host
expect $html "<FancyChip" "renaming a component with the CLI didn't rename its instances"
expect-not $html "<Chip" "renaming a component with the CLI left instances under the old name"
expect-not (cli tree $host) missing "instances of a component renamed with the CLI went missing"
open-project Fuzz
steps $"select:($chip)-0" idle click:@Name key:cmd+a "type:Shiny chip" key:enter idle
let html = cli html $host
expect $html "<ShinyChip" "renaming a component in the app didn't rename its instances"
expect-not $html "<FancyChip" "renaming a component in the app left instances under the old name"
expect (steps layers | between '^\d+-0 "Host"') CHIP "instances of a component renamed in the app stopped drawing it"
steps key:cmd+z idle
expect (cli html $host) "<FancyChip" "undoing the rename didn't put the instances' old name back"
