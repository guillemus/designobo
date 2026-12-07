use ../lib.nu *

# designobo setup asks for a PATH line when the login shell doesn't put ~/.local/bin on the PATH.
let home = $"(out)/home"
mkdir $home
let gui_path = "/usr/bin:/bin:/usr/sbin:/sbin"
with-env {HOME: $home} { start }

let bare = with-env {HOME: $home, SHELL: "/bin/zsh", PATH: $gui_path} { cli setup }
expect $bare "to run designobo in a terminal, add this to ~/.zshrc" "setup didn't say where the PATH line goes"
expect $bare 'export PATH="$HOME/.local/bin:$PATH"' "setup didn't give the PATH line"

'path=($HOME/.local/"bin" $path)' | save --force $"($home)/.zshenv"
let profiled = with-env {HOME: $home, SHELL: "/bin/zsh", PATH: $gui_path} { cli setup }
expect-not $profiled "to run designobo in a terminal" "setup asked for a PATH line though the login shell has ~/.local/bin"
