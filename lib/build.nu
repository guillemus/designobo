#!/usr/bin/env nu
# Builds the C/C++/Rust libraries the renderer links, as native static libraries in build/lib/:
# HarfBuzz (shaping), FreeType (font loading, outlines, rasteriser), SheenBidi (UAX #9 bidi,
# script runs), libunibreak (UAX #14 line and UAX #29 grapheme breaks) and resvg (svgr/, svg
# nodes). Sources are pinned release tarballs, downloaded once into lib/.cache and checked
# against their SHA-256; resvg needs the Rust toolchain svgr/rust-toolchain.toml pins. Returns at
# once while its inputs are unchanged. Finished libraries are kept by input hash in
# /tmp/designobo/libs (LIBS_CACHE to change it), so every checkout shares them.

const here = path self .

const sources = [
    [name url sha256];
    [harfbuzz-15.1.0 https://github.com/harfbuzz/harfbuzz/releases/download/15.1.0/harfbuzz-15.1.0.tar.xz 0fc7c565443a5f4be7da65ac5ee5bd737d9b158dc908708b7689a0a5796b0c8d]
    [freetype-2.15.0 https://download.savannah.gnu.org/releases/freetype/freetype-2.15.0.tar.xz 93cd47eb719c325107f2d3cf087d06299e944c3b48a40b55537302304dea1dd5]
    [SheenBidi-3.0.0 https://github.com/Tehreer/SheenBidi/archive/refs/tags/v3.0.0.tar.gz 86c56014034739ba39a24c23eb00323b0bf6f737354f665786015fca842af786]
    [libunibreak-8.0 https://github.com/adah1972/libunibreak/releases/download/libunibreak_8_0/libunibreak-8.0.tar.gz 9c4fad6e517338a098373acc9f35579ae2c325e6446666fb9ac2666ba15ceba4]
]
const libs = [harfbuzz freetype sheenbidi unibreak svgr]

# HarfBuzz as its amalgamation, single threaded; FreeType draws the outlines, so no hb draw/paint.
const hb = [
    -DHB_NO_MT -DHB_NO_SETLOCALE -DHB_NO_GETENV -DHB_NO_OPEN -DHB_NO_MMAP -DHB_NO_ATEXIT
    -DHB_DISABLE_DEPRECATED -DHB_NO_BUFFER_MESSAGE -DHB_NO_BUFFER_SERIALIZE -DHB_NO_BUFFER_VERIFY
    -DHB_NO_DRAW -DHB_NO_PAINT -DHB_NO_COLOR -DHB_NO_FACE_COLLECT_UNICODES -DHB_NO_LAYOUT_COLLECT_GLYPHS
    -DHB_NO_LAYOUT_UNUSED -DHB_NO_MATH -DHB_NO_META -DHB_NO_NAME -DHB_NO_OT_FONT_GLYPH_NAMES -DHB_NO_STYLE
    -DHB_NO_VERTICAL -DHB_NO_SUBSET_DEPEND
]
# FreeType: TrueType, CFF/CFF2 and variations, unhinted (config/ft_options.h), memory streams only.
const ft = [
    base/ftsystem base/ftinit base/ftdebug base/ftbase base/ftbitmap base/ftmm truetype/truetype cff/cff
    psaux/psaux psnames/psnames sfnt/sfnt smooth/smooth
]
const ub = [
    unibreakbase unibreakdef linebreak linebreakdata linebreakdef eastasianwidthdef emojidef graphemebreak
    wordbreak
]

def has-all [dir: string] { $libs | all {|l| $"($dir)/lib($l).a" | path exists } }

def main [] {
    cd $here
    if (which cargo | is-empty) {
        print -e "cargo not found (install rustup: https://rustup.rs)"
        exit 1
    }
    let out = "../build/lib" | path expand
    let inputs = [build.nu] | append (ls config | get name | sort) | append (glob svgr/** --no-dir --exclude [svgr/target/**] | sort)
    let cc = ^cc --version | lines | first
    let stamp = $inputs | each { open --raw $in | into binary } | bytes collect | bytes add --end ($"($cc)\n" | into binary) | hash sha256
    let shared = $env.LIBS_CACHE? | default /tmp/designobo/libs | path join $stamp
    let cached = has-all $shared

    let publish = {||
        if $cached { return }
        mkdir $shared
        for l in $libs {
            cp $"($out)/lib($l).a" $"($shared)/lib($l).a.($nu.pid)"
            mv -f $"($shared)/lib($l).a.($nu.pid)" $"($shared)/lib($l).a"
        }
    }

    let made = try { open --raw $"($out)/stamp" | str trim } catch { "" }
    if (has-all $out) and $made == $stamp {
        do $publish
        return
    }
    if $cached {
        mkdir $out
        for l in $libs { cp $"($shared)/lib($l).a" $"($out)/lib($l).a" }
        $"($stamp)\n" | save --force $"($out)/stamp"
        return
    }

    mkdir .cache/src
    for s in $sources {
        if ($".cache/src/($s.name)" | path exists) { continue }
        let file = $".cache/($s.url | path basename)"
        if not ($file | path exists) or (open --raw $file | hash sha256) != $s.sha256 {
            print $"fetching ($s.url)"
            ^curl -fsSL --retry 3 -o $"($file).part" $s.url
            mv -f $"($file).part" $file
        }
        let got = open --raw $file | hash sha256
        if $got != $s.sha256 {
            print -e $"($file): sha256 ($got), want ($s.sha256)"
            exit 1
        }
        ^tar -xf $file -C .cache/src
    }
    let src = ".cache/src" | path expand

    let obj = ".cache/obj" | path expand
    rm -rf $obj
    mkdir $obj $out
    let cflags = [-c -O2 -DNDEBUG -w] | append (if $nu.os-info.name == macos { [-Wno-everything -mmacosx-version-min=13.0] } else { [] })
    let ft_src = $"($src)/freetype-2.15.0"
    let sb = $"($src)/SheenBidi-3.0.0"
    let units = [
        [hb_harfbuzz ([-x c++ -std=c++17 -fno-exceptions -fno-rtti] | append $hb | append $"($src)/harfbuzz-15.1.0/src/harfbuzz.cc")]
        [sb_sheenbidi [-DSB_CONFIG_UNITY $"-I($sb)/Headers" $"-I($sb)/Source" $"($sb)/Source/SheenBidi.c"]]
    ]
    | append ($ft | each {|f|
        [$"ft_($f | path basename)" [-DFT2_BUILD_LIBRARY "-DFT_CONFIG_OPTIONS_H=<ft_options.h>" "-DFT_CONFIG_MODULES_H=<ft_modules.h>" $"-I("config" | path expand)" $"-I($ft_src)/include" $"($ft_src)/src/($f).c"]]
    })
    | append ($ub | each {|f| [$"ub_($f)" [$"($src)/libunibreak-8.0/src/($f).c"]] })
    let svgr = ".cache/svgr" | path expand
    let jobs = $units | each {|u| {|| ^cc ...$cflags ...$u.1 -o $"($obj)/($u.0).o" } }
    | append {||
        cd svgr
        with-env {MACOSX_DEPLOYMENT_TARGET: "13.0", CARGO_TARGET_DIR: $svgr} { ^cargo build --quiet --release --locked }
    }
    $jobs | par-each {|job| do $job } | ignore

    let objs = ls $obj | get name | sort
    for lib in [[harfbuzz hb_] [freetype ft_] [sheenbidi sb_] [unibreak ub_]] {
        rm -f $"($out)/lib($lib.0).a"
        ^ar rcs $"($out)/lib($lib.0).a" ...($objs | where { $in | path basename | str starts-with $lib.1 })
    }
    cp $"($svgr)/release/libsvgr.a" $"($out)/libsvgr.a"

    $"($stamp)\n" | save --force $"($out)/stamp"
    do $publish
    ^/bin/ls -l ...($libs | each { $"($out)/lib($in).a" })
}
