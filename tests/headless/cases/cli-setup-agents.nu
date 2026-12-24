use ../lib.nu *

# setup names the agent it doesn't know, and refuses flags it doesn't have. On a home of its own.
let home = $"(out)/home"
mkdir $home
hide-env -i ZDOTDIR XDG_CONFIG_HOME XDG_DATA_HOME
with-env {HOME: $home} { start }
def --wrapped setup [...args: string] {
    with-env {HOME: $home, SHELL: "/bin/zsh", PATH: "/usr/bin:/bin:/usr/sbin:/sbin"} { cli setup ...$args }
}
expect (setup -agents "claude-code," nope) nope "setup didn't name the agent it doesn't know"
expect (setup -x 1) "-x" "setup took a flag it doesn't have"
