#!/usr/bin/env nu
use ../lib.nu repo

def main [arch: string = x86_64] {
    cd $repo
    let platform = match $arch {
        x86_64 => "linux/amd64"
        aarch64 => "linux/arm64"
        _ => {
            print -e "usage: tools/linux/build.nu [x86_64|aarch64]"
            exit 1
        }
    }
    ^src/render/spv.nu --check
    ^docker build --platform $platform -q -t $"designobo-linux:($arch)" tools/linux | ignore
    let out = $"build/linux/($arch)"
    mkdir $"($out)/.libcache"
    (^docker run --rm --platform $platform
        -v $"($repo):/src" -v $"($repo)/($out):/src/build" -v $"($repo)/($out)/.libcache:/src/lib/.cache"
        -v $"designobo-cargo-($arch):/root/.cargo/registry"
        $"designobo-linux:($arch)" tools/linux/inside.nu)
}
