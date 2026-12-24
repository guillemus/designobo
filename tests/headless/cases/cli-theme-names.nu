use ../lib.nu *

# The theme commands refuse what doesn't exist and say plainly what's wrong.
start
project Fz | ignore
cli theme new Acme | ignore
if (cli-ok theme use 9999 Acme) { fail "theme use took a project that doesn't exist" }
if (cli-ok theme rename Acme Neutral) { fail "a theme took a preset's name, which theme new refuses" }
cli theme rename Neutral Acme | ignore

cli theme new Other | ignore
let said = cli theme set Other primary "a;b"
expect-not $said "%!" $"the error is garbled: ($said)"
