use ../lib.nu *

start
project Themed | ignore
cli theme new Acme | ignore
cli theme use Themed Acme | ignore
open-project Themed
steps click:@tab:Theme idle "click:@Change primary" click:@Hex key:cmd+a type:7C3AED key:enter idle key:esc | ignore
cli theme set Acme primary "#112233" -dark "#abcdef" | ignore
steps wait:600 idle click:@button:Save idle | ignore
let saved = cli theme show Acme
expect $saved "--primary: #7c3aed" "Save keeps the draft's light color"
expect $saved "--primary: #abcdef" "Save keeps the CLI's dark color"

# The conflict must leave the entire draft pending.
steps "wheel:1300,600|-1500" idle "click:@Change radius" "click:@field:Radius" key:cmd+a type:20 key:enter idle | ignore
steps "click:@Guidelines for agents" key:cmd+a "type:Local text" wait:200 "see:@2 changes" | ignore
cli theme guidelines Acme "Remote text" | ignore
steps click:@button:Save idle "see:@2 changes" | ignore
let conflicted = cli theme show Acme
expect $conflicted "Remote text" "a conflict keeps the other writer's guidelines"
expect-not $conflicted "--radius: 20px" "a conflict saves none of the draft"
steps click:@button:Discard idle | ignore
