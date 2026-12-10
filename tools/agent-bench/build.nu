#!/usr/bin/env nu
use ../lib.nu [repo collections]

def main [ref: string, name?: string] {
    let variant = $name | default $ref
    let out = $"($repo)/build/agent-bench/($variant)"
    let template = $env.TMPDIR? | default /tmp | path join designobo-agent-bench-tree.XXXX
    let tree = ^mktemp -d $template | str trim

    let failure = try {
        build $ref $tree $out
        null
    } catch {|err|
        $err
    }
    ^git -C $repo worktree remove --force $tree | complete | ignore
    rm -rf $tree

    if $failure != null {
        print -e $failure.rendered
        exit 1
    }
    print $"($out)/designobo"
}

def build [ref: string, tree: string, out: string] {
    let is_dir = ($ref | path type) == dir
    let diff = if $is_dir {
        ^rsync -a --exclude build --exclude .git $"($ref)/" $"($tree)/"
        ^git -C $ref diff HEAD | complete | get stdout
    } else {
        ^git -C $repo worktree add --detach --force $tree $ref o> /dev/null
        ""
    }

    mkdir $"($tree)/build" $out
    ^ln -s $"($repo)/build/lib" $"($tree)/build/lib"

    # Commits before the libs/ rename keep dui in vendor/ and import it by relative path.
    let libs = if ($"($tree)/libs" | path exists) {
        "libs"
    } else {
        "vendor"
    }
    let dui = $"($tree)/($libs)/dui"
    if ($dui | path exists) and not ($"($dui)/libdui_darwin_arm64.a" | path exists) {
        ^ln -s $"($repo)/libs/dui/libdui_darwin_arm64.a" $"($dui)/libdui_darwin_arm64.a"
    }

    let import_flags = if $libs == "libs" {
        collections $tree
    } else {
        []
    }
    let flags = [
        ...$import_flags
        $"-out:($out)/designobo"
        -o:none
        "-extra-linker-flags:-L/opt/homebrew/opt/sdl3/lib -Wl,-rpath,/opt/homebrew/opt/sdl3/lib"
    ]
    ^odin build $"($tree)/src" ...$flags

    if $is_dir {
        $diff | save --force $"($out)/diff"
    } else {
        ^git -C $repo rev-parse $ref | save --force $"($out)/ref"
    }
}
