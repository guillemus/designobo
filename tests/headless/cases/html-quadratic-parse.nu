use ../lib.nu *

$env.HEADLESS_CLI_TIMEOUT = 5
start
let page = project Fuzz
let id = frame $page F1 600 400
"<p>" | repeat 170000 | cli write $id -
open-project Fuzz
