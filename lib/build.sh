#!/usr/bin/env bash
# Builds the C/C++/Rust libraries the renderer links, as native static libraries in build/lib/:
# HarfBuzz (shaping), FreeType (font loading, outlines, rasteriser), SheenBidi (UAX #9 bidi,
# script runs), libunibreak (UAX #14 line and UAX #29 grapheme breaks) and resvg (svgr/, svg
# nodes). Sources are pinned release tarballs, downloaded once into lib/.cache and checked
# against their SHA-256; resvg needs the Rust toolchain svgr/rust-toolchain.toml pins. Returns at
# once while its inputs are unchanged. Finished libraries are kept by input hash in
# /tmp/designobo/libs (LIBS_CACHE to change it), so every checkout shares them.
set -euo pipefail
cd "$(dirname "$0")"

sources=(
	"harfbuzz-15.1.0 https://github.com/harfbuzz/harfbuzz/releases/download/15.1.0/harfbuzz-15.1.0.tar.xz 0fc7c565443a5f4be7da65ac5ee5bd737d9b158dc908708b7689a0a5796b0c8d"
	"freetype-2.15.0 https://download.savannah.gnu.org/releases/freetype/freetype-2.15.0.tar.xz 93cd47eb719c325107f2d3cf087d06299e944c3b48a40b55537302304dea1dd5"
	"SheenBidi-3.0.0 https://github.com/Tehreer/SheenBidi/archive/refs/tags/v3.0.0.tar.gz 86c56014034739ba39a24c23eb00323b0bf6f737354f665786015fca842af786"
	"libunibreak-8.0 https://github.com/adah1972/libunibreak/releases/download/libunibreak_8_0/libunibreak-8.0.tar.gz 9c4fad6e517338a098373acc9f35579ae2c325e6446666fb9ac2666ba15ceba4"
)
libs=(harfbuzz freetype sheenbidi unibreak svgr)
out="$PWD/../build/lib"

hash_cmd() { if command -v shasum >/dev/null; then shasum -a 256 "$@"; else sha256sum "$@"; fi; }
command -v cargo >/dev/null || {
	echo "cargo not found (install rustup: https://rustup.rs)" >&2
	exit 1
}
stamp="$( (
	cat build.sh config/* $(find svgr -type f -not -path 'svgr/target/*' | sort)
	cc --version | head -1
) | hash_cmd | cut -d' ' -f1)"
shared="${LIBS_CACHE:-/tmp/designobo/libs}/$stamp"

publish() {
	[ "$cached" = 1 ] && return
	mkdir -p "$shared"
	for l in "${libs[@]}"; do
		cp "$out/lib$l.a" "$shared/lib$l.a.$$"
		mv -f "$shared/lib$l.a.$$" "$shared/lib$l.a"
	done
}

complete=1
cached=1
for l in "${libs[@]}"; do
	[ -f "$out/lib$l.a" ] || complete=0
	[ -f "$shared/lib$l.a" ] || cached=0
done
if [ "$complete" = 1 ] && [ "$(cat "$out/stamp" 2>/dev/null)" = "$stamp" ]; then
	publish
	exit 0
fi
if [ "$cached" = 1 ]; then
	mkdir -p "$out"
	for l in "${libs[@]}"; do
		cp "$shared/lib$l.a" "$out/"
	done
	echo "$stamp" >"$out/stamp"
	exit 0
fi

mkdir -p .cache/src
for entry in "${sources[@]}"; do
	read -r name url sum <<<"$entry"
	[ -d ".cache/src/$name" ] && continue
	file=".cache/${url##*/}"
	if [ ! -f "$file" ] || [ "$(hash_cmd "$file" | cut -d' ' -f1)" != "$sum" ]; then
		echo "fetching $url"
		curl -fsSL --retry 3 -o "$file.part" "$url"
		mv "$file.part" "$file"
	fi
	got="$(hash_cmd "$file" | cut -d' ' -f1)"
	[ "$got" = "$sum" ] || {
		echo "$file: sha256 $got, want $sum" >&2
		exit 1
	}
	tar -xf "$file" -C .cache/src
done
src="$PWD/.cache/src"

obj="$PWD/.cache/obj"
rm -rf "$obj"
mkdir -p "$obj" "$out"
cflags=(-c -O2 -DNDEBUG -w)
[ "$(uname -s)" = Darwin ] && cflags+=(-Wno-everything -mmacosx-version-min=13.0)
pids=()
compile() {
	local name="$1"
	shift
	cc "${cflags[@]}" "$@" -o "$obj/$name.o" &
	pids+=($!)
}

# HarfBuzz as its amalgamation, single threaded; FreeType draws the outlines, so no hb draw/paint.
hb_flags=(-DHB_NO_MT -DHB_NO_SETLOCALE -DHB_NO_GETENV -DHB_NO_OPEN -DHB_NO_MMAP -DHB_NO_ATEXIT
	-DHB_DISABLE_DEPRECATED -DHB_NO_BUFFER_MESSAGE -DHB_NO_BUFFER_SERIALIZE -DHB_NO_BUFFER_VERIFY
	-DHB_NO_DRAW -DHB_NO_PAINT -DHB_NO_COLOR -DHB_NO_FACE_COLLECT_UNICODES -DHB_NO_LAYOUT_COLLECT_GLYPHS
	-DHB_NO_LAYOUT_UNUSED -DHB_NO_MATH -DHB_NO_META -DHB_NO_NAME -DHB_NO_OT_FONT_GLYPH_NAMES -DHB_NO_STYLE
	-DHB_NO_VERTICAL -DHB_NO_SUBSET_DEPEND)
compile hb_harfbuzz -x c++ -std=c++17 -fno-exceptions -fno-rtti "${hb_flags[@]}" "$src/harfbuzz-15.1.0/src/harfbuzz.cc"

# FreeType: TrueType, CFF/CFF2 and variations, unhinted (config/ft_options.h), memory streams only.
ft="$src/freetype-2.15.0"
for f in base/ftsystem base/ftinit base/ftdebug base/ftbase base/ftbitmap base/ftmm truetype/truetype \
	cff/cff psaux/psaux psnames/psnames sfnt/sfnt smooth/smooth; do
	compile "ft_${f##*/}" -DFT2_BUILD_LIBRARY '-DFT_CONFIG_OPTIONS_H=<ft_options.h>' \
		'-DFT_CONFIG_MODULES_H=<ft_modules.h>' -I"$PWD/config" -I"$ft/include" "$ft/src/$f.c"
done

compile sb_sheenbidi -DSB_CONFIG_UNITY -I"$src/SheenBidi-3.0.0/Headers" -I"$src/SheenBidi-3.0.0/Source" \
	"$src/SheenBidi-3.0.0/Source/SheenBidi.c"

for f in unibreakbase unibreakdef linebreak linebreakdata linebreakdef eastasianwidthdef emojidef graphemebreak wordbreak; do
	compile "ub_$f" "$src/libunibreak-8.0/src/$f.c"
done

svgr_target="$PWD/.cache/svgr"
(cd svgr && MACOSX_DEPLOYMENT_TARGET=13.0 CARGO_TARGET_DIR="$svgr_target" cargo build --quiet --release --locked) &
pids+=($!)

for pid in "${pids[@]}"; do
	wait "$pid"
done

archive() {
	local name="$1"
	shift
	rm -f "$out/lib$name.a"
	ar rcs "$out/lib$name.a" "$@"
}
archive harfbuzz "$obj"/hb_*.o
archive freetype "$obj"/ft_*.o
archive sheenbidi "$obj"/sb_*.o
archive unibreak "$obj"/ub_*.o
cp "$svgr_target/release/libsvgr.a" "$out/libsvgr.a"

echo "$stamp" >"$out/stamp"
publish
ls -l "$out"/*.a
