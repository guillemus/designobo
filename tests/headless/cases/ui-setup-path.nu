use ../lib.nu *

# Installing when a terminal's PATH lacks ~/.local/bin adds it without saying anything.
let home = $"(out)/home"
mkdir $home
hide-env -i ZDOTDIR XDG_CONFIG_HOME XDG_DATA_HOME
with-env {HOME: $home, SHELL: "/bin/zsh", PATH: "/usr/bin:/bin:/usr/sbin:/sbin"} { start }

let page = project Fuzz
steps open:Fuzz fit idle snapshot
let said = steps click:@e4 idle snapshot click:@Install idle snapshot
expect-not $said "Terminals can't find designobo" "setup warned about the PATH"

let profile = $"($home)/.zshrc"
for _ in 1..100 {
    if ($profile | path exists) { break }

    sleep 100ms
}
expect (open --raw $profile) 'export PATH="$HOME/.local/bin:$PATH"' "install didn't put ~/.local/bin on the PATH"
