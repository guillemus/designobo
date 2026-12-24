use ../lib.nu *

# A frame in a themed project whose style has letters that change length lowercased.
start
let page = project Themed
cli theme new Acme | ignore
cli theme use Themed Acme | ignore
let id = frame $page Card
let said = cli write $id '<p style="font-family: Inter, ȺȺȺȺ; color: #ff0000">x</p>'
expect $said "#ff0000" "the fixed color isn't warned about"
