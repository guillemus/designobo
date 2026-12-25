use ../lib.nu *

start
cli theme new Acme | ignore
steps home idle "click:@Themes" idle "rclick:@Acme" idle "click:@Edit theme" idle "see:@Change background" | ignore
steps "click:@Change background" click:@Hex key:cmd+a type:7C3AED key:enter idle key:esc | ignore
cli theme set Acme background "#112233" -dark "#ffcc88" | ignore
cli theme set Acme primary "#123abc" -dark "#abcdef" | ignore
cli theme guidelines Acme "Remote text" | ignore
cli theme rename Acme Renamed | ignore
steps wait:600 click:@button:Save idle | ignore
let saved = cli theme show Renamed
expect $saved "--primary: #123abc" "the sheet keeps an untouched variable and name"
expect $saved "Remote text" "the sheet keeps untouched guidelines"
expect $saved "--background: #7c3aed" "the sheet saves the local light edit"
expect $saved "--background: #ffcc88" "the sheet keeps the concurrent dark edit"
