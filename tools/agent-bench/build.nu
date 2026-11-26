#!/usr/bin/env nu
use ../lib.nu repo

def main [ref: string, name?: string] {
    let out = $"($repo)/build/agent-bench/($name | default $ref)"
    let tree = ^mktemp -d ($env.TMPDIR? | default /tmp | path join designobo-agent-bench-tree.XXXX) | str trim
    let failed = try { build $ref $tree $out; null } catch {|e| $e }
    ^git -C $repo worktree remove --force $tree | complete | ignore
    rm -rf $tree
    if $failed != null {
        print -e $failed.rendered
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
    if ($"($tree)/vendor/doui" | path exists) and not ($"($tree)/vendor/doui/libdoui.a" | path exists) {
        ^ln -s $"($repo)/vendor/doui/libdoui.a" $"($tree)/vendor/doui/libdoui.a"
    }
    ^odin build $"($tree)/src" $"-out:($out)/designobo" -o:none "-extra-linker-flags:-L/opt/homebrew/opt/sdl3/lib -Wl,-rpath,/opt/homebrew/opt/sdl3/lib"
    if $is_dir {
        $diff | save --force $"($out)/diff"
    } else {
        ^git -C $repo rev-parse $ref | save --force $"($out)/ref"
    }
}
