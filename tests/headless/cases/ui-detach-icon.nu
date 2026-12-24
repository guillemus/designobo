use ../lib.nu *

# Detaching a component that has a lucide icon, from the inspector.
start
let page = project Fz
let chip = frame $page Next 200 60
cli write $chip '<div style="display:flex;gap:8px"><p style="margin:0">Next</p><i data-lucide="arrow-right"></i></div><p>after</p>' | ignore
let host = frame $page Host
cli write $host '<Next/>' | ignore
open-project Fz
steps $"select:($host)-1" wait:300 click:@Detach wait:300 idle | ignore
let html = cli html $host
expect-not $html "<Next" "the Detach button left the instance"
expect $html 'arrow-right' "detaching lost the icon"
