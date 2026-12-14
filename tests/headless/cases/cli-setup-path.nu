use ../lib.nu *

# designobo setup adds ~/.local/bin to the PATH of the shell a terminal starts, once, and the skill
# runs the app by its full path.
let home = $"(out)/home"
mkdir $home
let gui_path = "/usr/bin:/bin:/usr/sbin:/sbin"
let added = "added ~/.local/bin to your PATH"
hide-env -i ZDOTDIR XDG_CONFIG_HOME XDG_DATA_HOME
with-env {HOME: $home} { start }

def setup [home: string, gui_path: string] {
    with-env {HOME: $home, SHELL: "/bin/zsh", PATH: $gui_path} { cli setup }
}

let profile = $"($home)/.zshrc"
'# tools go in ~/.local/bin' | save --force $profile
expect (setup $home $gui_path) $added "a comment naming .local/bin passed for a PATH line"
let text = open --raw $profile
expect $text "# tools go in ~/.local/bin\n# Added by Designobo\nexport PATH=\"$HOME/.local/bin:$PATH\"" "the line wasn't appended on its own"

let skill = open --raw $"($home)/.agents/skills/designobo/SKILL.md"
expect $skill $"Run `(app | path expand)` first" "the skill doesn't run the app by its full path"

expect-not (setup $home $gui_path) $added "setup added the line though the shell has ~/.local/bin"
if (open --raw $profile) != $text { fail "a second setup changed .zshrc" }

'sleep 60' | save --force $profile
expect (setup $home $gui_path) $added "a profile that hangs stopped setup"
