use ../lib.nu *

# Installing when the login shell's PATH lacks ~/.local/bin keeps the panel open and gives the line.
let home = $"(out)/home"
mkdir $home
with-env {HOME: $home, SHELL: "/bin/zsh", PATH: "/usr/bin:/bin:/usr/sbin:/sbin"} { start }

let page = project Fuzz
steps open:Fuzz fit idle snapshot
let said = steps click:@e4 idle snapshot click:@Install idle snapshot
expect $said "Copy line" "the panel offered no copy button after install"
expect $said "Terminals can't find designobo yet" "the panel didn't say the command isn't on the PATH"
steps shot:(out)/setup.png
