use ../lib.nu *

# Deleting a component that has a lucide icon, while a screen places it.
start
let page = project Fz
let chip = frame $page Next 200 60
cli write $chip '<div><i data-lucide="arrow-right"></i></div><p>after</p>' | ignore
let host = frame $page Host
cli write $host '<Next/>' | ignore
open-project Fz
steps $"select:($chip)-0" wait:300 key:backspace wait:300 idle | ignore
expect (cli html $host) after "the screen lost the component's layers"
