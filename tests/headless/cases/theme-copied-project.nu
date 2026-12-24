use ../lib.nu *

# A project duplicated from the dashboard keeps its theme, so its designs keep their colors.
start
let page = project Themed
let id = frame $page Card 400 300
cli theme new Acme | ignore
cli theme set Acme primary "#7c3aed" | ignore
cli theme use Themed Acme | ignore
cli write $id '<div style="width:400px;height:300px;background:var(--primary)"></div>' | ignore
def purple [name: string] {
    let file = $"(out)/($name).png"
    steps idle:10 $"shot:($file)" | ignore
    count-px $file [120 54 233] [128 62 241]
}
open-project Themed
let first = purple first
steps home idle "rclick:@Themed" wait:200 "click:@Duplicate project" idle | ignore
open-project "Themed copy"
let copied = purple copied
if $first < 10000 { fail $"the project's own frame isn't purple \(($first) pixels)" }
if $copied < $first * 0.9 { fail $"the copy lost the theme's color \(($first) purple pixels, then ($copied))" }
