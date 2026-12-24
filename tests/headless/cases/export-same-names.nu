use ../lib.nu *

# Each exported frame gets a file of its own, whatever the frames are called.
let home = $"(out)/home"
mkdir $home
$env.HOME = $home

start
let page = project Exp
let ids = [Card Card "Card 2"] | each {|name| frame $page $name 100 100 }
open-project Exp
steps fit $"select:($ids | each { $'($in)-0' } | str join ',')" wait:200 click:@button:Export idle:10 | ignore
let files = glob $"($home)/Downloads/Designobo/**/*.png"
if ($files | length) != 3 { fail $"3 frames were exported to ($files | length) files: ($files | path basename | str join ', ')" }
